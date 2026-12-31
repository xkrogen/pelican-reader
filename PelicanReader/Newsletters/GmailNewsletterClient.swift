import Foundation

struct GmailNewsletterClient {
    typealias Executor = (URLRequest) async throws -> (Data, URLResponse)

    enum Failure: LocalizedError, Equatable {
        case invalidResponse
        case httpStatus(Int)
        case labelNotFound
        case repeatedPageToken
        case invalidMessageID
        case invalidHistoryDays

        var errorDescription: String? {
            switch self {
            case .invalidResponse, .repeatedPageToken, .invalidMessageID:
                "Gmail returned an unexpected response. Try again."
            case .httpStatus(401):
                "Reconnect Gmail in Settings."
            case .httpStatus(403):
                "Gmail denied access. Check that the Gmail API is enabled and that this account has granted access."
            case .httpStatus(404):
                "This newsletter is no longer available in Gmail."
            case .httpStatus(429):
                "Gmail is temporarily limiting requests. Try again later."
            case .httpStatus(let status):
                "Gmail could not complete the request (HTTP \(status)). Try again."
            case .labelNotFound:
                "Gmail could not find that label. Check the exact label name in Settings."
            case .invalidHistoryDays:
                "Choose a history period greater than zero."
            }
        }
    }

    private struct Labels: Decodable {
        struct Label: Decodable { let id: String; let name: String }
        let labels: [Label]?
    }

    private struct Page: Decodable {
        struct Reference: Decodable { let id: String }
        let messages: [Reference]?
        let nextPageToken: String?
    }

    private static let root = URL(string: "https://gmail.googleapis.com/gmail/v1/users/me")!
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration, delegate: PreventRedirects(), delegateQueue: nil)
    }()

    private let execute: Executor
    private let downloadImage: NewsletterOfflineImages.Download

    init(downloadImage: @escaping NewsletterOfflineImages.Download = { url in
        guard UserDefaults.standard.object(forKey: "saveNewsletterImages") as? Bool != false else { return nil }
        return await NewsletterImageRequest.download(url)
    },
         execute: @escaping Executor = { try await session.data(for: $0) }) {
        self.execute = execute
        self.downloadImage = downloadImage
    }

    struct SyncResult: Equatable {
        var imported = 0
        var unavailable = 0
    }

    /// Commit each message before proceeding to the next one. Invalid MIME and deleted messages
    /// are isolated to their message. A transport or persistence failure stops the poll.
    @MainActor
    func sync(
        accessToken: String,
        accountID: String,
        labelName: String,
        now: Date = Date(),
        historyDays: Int? = 7,
        checkActive: @MainActor () throws -> Void = {},
        shouldImport: (String) -> Bool,
        save: (ImportedNewsletter) throws -> Void
    ) async throws -> SyncResult {
        guard historyDays.map({ $0 > 0 }) ?? true else { throw Failure.invalidHistoryDays }
        let labels: Labels = try await get(Self.root.appendingPathComponent("labels"), token: accessToken)
        guard let label = labels.labels?.first(where: { $0.name == labelName }), !label.id.isEmpty else {
            throw Failure.labelNotFound
        }

        var pageToken: String?
        var seenTokens = Set<String>()
        var seenIDs = Set<String>()
        var result = SyncResult()
        repeat {
            try checkActive()
            var components = URLComponents(url: Self.root.appendingPathComponent("messages"), resolvingAgainstBaseURL: false)!
            components.queryItems = [URLQueryItem(name: "labelIds", value: label.id)]
            if let historyDays {
                let cutoff = now.timeIntervalSince1970 - Double(historyDays) * 86_400
                // Dates before the Unix epoch encompass Gmail's full available history.
                if cutoff > 0 {
                    components.queryItems?.append(URLQueryItem(name: "q", value: "after:\(Int(cutoff))"))
                }
            }
            if let pageToken { components.queryItems?.append(URLQueryItem(name: "pageToken", value: pageToken)) }
            // Gmail treats plus as a space in query parameters.
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            let page: Page = try await get(components.url!, token: accessToken)
            for reference in page.messages ?? [] where seenIDs.insert(reference.id).inserted {
                try checkActive()
                try Task.checkCancellation()
                let identity = GmailNewsletterID(accountID: accountID, messageID: reference.id)
                guard shouldImport(identity.sourceID) else { continue }
                let newsletter: ImportedNewsletter
                do {
                    newsletter = try await message(identity, accessToken: accessToken, checkActive: checkActive)
                } catch Failure.httpStatus(404), Failure.invalidMessageID, is NewsletterImportError, is DecodingError {
                    result.unavailable += 1
                    continue
                }
                try checkActive()
                try Task.checkCancellation()
                try save(newsletter)
                result.imported += 1
            }
            pageToken = page.nextPageToken
            if let pageToken, !seenTokens.insert(pageToken).inserted { throw Failure.repeatedPageToken }
        } while pageToken != nil
        return result
    }

    // Older saved entries lack the From domain. Recover only that header, never
    // the body, attachments or labels, and do not expand the import window.
    func senderDomain(_ identity: GmailNewsletterID, accessToken: String) async throws -> String? {
        struct Envelope: Decodable {
            struct Payload: Decodable { let headers: [GmailMessage.Part.Header]? }
            let id: String
            let payload: Payload
        }
        let url = Self.root.appendingPathComponent("messages")
            .appendingPathComponent(try Self.pathComponent(identity.messageID))
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "format", value: "metadata"),
            URLQueryItem(name: "metadataHeaders", value: "From"),
            URLQueryItem(name: "fields", value: "id,payload(headers)")
        ]
        let envelope: Envelope = try await get(components.url!, token: accessToken)
        guard envelope.id == identity.messageID else { throw Failure.invalidMessageID }
        return NewsletterContent.senderDomain(headers: envelope.payload.headers)
    }

    func message(
        _ identity: GmailNewsletterID, accessToken: String, checkActive: @MainActor () throws -> Void = {}
    ) async throws -> ImportedNewsletter {
        try await checkActive()
        let url = Self.root.appendingPathComponent("messages")
            .appendingPathComponent(try Self.pathComponent(identity.messageID))
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "format", value: "full")]
        let message: GmailMessage = try await get(components.url!, token: accessToken)
        guard message.id == identity.messageID else { throw Failure.invalidMessageID }
        let content = try NewsletterContent(message)
        var attachments: [String: String] = [:]
        var remainingBytes = NewsletterContent.maxEncodedBytes
        for id in content.attachmentIDs {
            try await checkActive()
            do {
                let attachmentURL = url.appendingPathComponent("attachments")
                    .appendingPathComponent(try Self.pathComponent(id))
                let body: GmailMessage.Part.Body = try await get(attachmentURL, token: accessToken)
                if let data = body.data, data.utf8.count <= remainingBytes {
                    remainingBytes -= data.utf8.count
                    attachments[id] = data
                }
            } catch Failure.httpStatus(404), Failure.invalidMessageID, NewsletterImportError.tooLarge, is DecodingError {
                // An unavailable MIME part can still have a readable alternative.
                continue
            }
        }
        return try await content.makeOfflineNewsletter(accountID: identity.accountID, attachments: attachments,
                                                       download: downloadImage, checkActive: checkActive)
    }

    private static func pathComponent(_ id: String) throws -> String {
        // Opaque Gmail IDs are URL-safe. A dot segment or escaped separator must never change the endpoint.
        guard !id.isEmpty, id.utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }) else { throw Failure.invalidMessageID }
        return id
    }

    private func get<T: Decodable>(_ url: URL, token: String) async throws -> T {
        try Task.checkCancellation()
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await execute(request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw Failure.httpStatus(http.statusCode) }
        guard data.count <= 5_000_000 else { throw NewsletterImportError.tooLarge }
        return try JSONDecoder().decode(T.self, from: data)
    }
}

private final class PreventRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
