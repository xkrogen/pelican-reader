import Foundation

struct FeedEntry: Sendable {
    let id: String
    let url: URL
    let title: String
    let date: Date?
}

struct FeedResult: Sendable {
    let title: String
    let entries: [FeedEntry]
    let truncated: Bool
    let continuation: FeedClient.Cursor?
    let needsHistory: Bool

    init(
        title: String, entries: [FeedEntry], truncated: Bool = false,
        continuation: FeedClient.Cursor? = nil, needsHistory: Bool = false
    ) {
        self.title = title
        self.entries = entries
        self.truncated = truncated
        self.continuation = continuation
        self.needsHistory = needsHistory
    }
}

struct FeedClient {
    typealias Executor = (URLRequest, Bool) async throws -> (Data, HTTPURLResponse)

    enum Failure: LocalizedError, Equatable {
        case invalidURL
        case invalidResponse
        case httpStatus(Int)
        case tooLarge
        case unsupportedFeed

        var errorDescription: String? {
            switch self {
            case .invalidURL: "Enter a valid HTTP or HTTPS feed URL."
            case .invalidResponse: "The feed server returned an invalid response."
            case .httpStatus(let status): "The feed server returned HTTP \(status)."
            case .tooLarge: "The feed response exceeds the download limit."
            case .unsupportedFeed: "This address did not return a supported RSS, Atom, or JSON Feed."
            }
        }
    }

    private static let maximumPageBytes = 2 * 1024 * 1024
    private static let pagesPerBatch = 8

    enum Scope { case recent, history }

    struct Cursor: Sendable {
        fileprivate let initial: URL
        fileprivate let next: URL
        fileprivate let title: String?
        fileprivate let visitedPages: Set<URL>
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        return URLSession(configuration: configuration)
    }()

    private let execute: Executor

    init() {
        execute = { try await Self.download($0, sameOrigin: $1) }
    }

    init(execute: @escaping Executor) {
        self.execute = execute
    }

    /// Recent refreshes read one batch. History imports follow the returned cursor until exhausted.
    /// With a date cutoff, undated entries are eligible on the feed's first page.
    func fetch(
        _ url: URL, since: Date?, scope: Scope, continuing cursor: Cursor? = nil
    ) async throws -> FeedResult {
        guard let initial = Self.webURL(url.absoluteString), cursor == nil || cursor?.initial == initial else {
            throw Failure.invalidURL
        }
        var pageURL = cursor?.next ?? initial
        var title = cursor?.title
        var truncated = false
        var continuation: Cursor?
        var needsHistory = false
        var entries: [FeedEntry] = []
        var visitedPages = cursor?.visitedPages ?? []
        var ids = Set<String>()
        var urls = Set<URL>()

        for pageIndex in 0..<Self.pagesPerBatch {
            try Task.checkCancellation()
            let firstPage = cursor == nil && pageIndex == 0
            guard visitedPages.insert(pageURL).inserted else { break }

            var request = URLRequest(url: pageURL)
            request.setValue(
                "application/rss+xml, application/atom+xml, application/feed+json, application/xml, text/xml, application/json",
                forHTTPHeaderField: "Accept"
            )
            let (data, response) = try await execute(request, !firstPage)
            try Task.checkCancellation()
            guard (200..<300).contains(response.statusCode) else { throw Failure.httpStatus(response.statusCode) }
            guard data.count <= Self.maximumPageBytes else { throw Failure.tooLarge }
            guard let effectiveURL = Self.webURL(response.url?.absoluteString),
                  firstPage || Self.sameOrigin(pageURL, effectiveURL) else { throw Failure.invalidResponse }
            if effectiveURL != pageURL, !visitedPages.insert(effectiveURL).inserted { break }

            let page = try FeedParser.parse(data, relativeTo: effectiveURL)
            if let name = page.title, title == nil { title = name }
            for entry in page.entries {
                if let since {
                    if let date = entry.date {
                        guard date >= since else { continue }
                    } else if !firstPage {
                        continue
                    }
                }
                guard !ids.contains(entry.id), !urls.contains(entry.url) else { continue }
                ids.insert(entry.id)
                urls.insert(entry.url)
                entries.append(entry)
            }

            guard let next = page.next, !visitedPages.contains(next) else { break }
            guard Self.sameOrigin(effectiveURL, next) else {
                truncated = true
                break
            }
            if pageIndex == Self.pagesPerBatch - 1 {
                switch scope {
                case .recent: needsHistory = true
                case .history: continuation = Cursor(initial: initial, next: next, title: title, visitedPages: visitedPages)
                }
            }
            pageURL = next
        }

        return FeedResult(
            title: title ?? initial.host ?? initial.absoluteString, entries: entries,
            truncated: truncated, continuation: continuation, needsHistory: needsHistory
        )
    }

    static func webURL(_ value: String?, relativeTo base: URL? = nil) -> URL? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty,
              let url = URL(string: value, relativeTo: base)?.absoluteURL,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: true),
              let scheme = parts.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = parts.host?.lowercased(), !host.isEmpty, parts.user == nil, parts.password == nil else {
            return nil
        }
        parts.scheme = scheme
        parts.host = host
        if parts.port == (scheme == "https" ? 443 : 80) { parts.port = nil }
        if parts.percentEncodedPath.isEmpty { parts.percentEncodedPath = "/" }
        parts.fragment = nil
        return parts.url
    }

    private static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.scheme == rhs.scheme && lhs.host == rhs.host && lhs.port == rhs.port
    }

    private static func download(_ request: URLRequest, sameOrigin: Bool) async throws -> (Data, HTTPURLResponse) {
        guard let requestURL = request.url else { throw Failure.invalidURL }
        let (bytes, response) = try await session.bytes(
            for: request, delegate: RedirectPolicy(origin: requestURL, requiresSameOrigin: sameOrigin)
        )
        var complete = false
        defer { if !complete { bytes.task.cancel() } }
        guard let response = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        guard (200..<300).contains(response.statusCode) else { throw Failure.httpStatus(response.statusCode) }
        guard response.expectedContentLength <= Int64(maximumPageBytes) else { throw Failure.tooLarge }
        var data = Data()
        for try await byte in bytes {
            guard data.count < maximumPageBytes else { throw Failure.tooLarge }
            data.append(byte)
        }
        try Task.checkCancellation()
        complete = true
        return (data, response)
    }

    private final class RedirectPolicy: NSObject, URLSessionTaskDelegate {
        let origin: URL
        let requiresSameOrigin: Bool

        init(origin: URL, requiresSameOrigin: Bool) {
            self.origin = origin
            self.requiresSameOrigin = requiresSameOrigin
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) {
            guard let url = FeedClient.webURL(request.url?.absoluteString),
                  response.url?.scheme != "https" || url.scheme == "https",
                  !requiresSameOrigin || FeedClient.sameOrigin(origin, url) else {
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }
    }
}
