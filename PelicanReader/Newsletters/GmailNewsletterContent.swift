import CoreFoundation
import Foundation

struct ImportedNewsletter {
    let sourceID: String
    let snapshot: PageSnapshot
}

struct GmailNewsletterID: Equatable {
    let accountID: String
    let messageID: String

    init(accountID: String, messageID: String) {
        self.accountID = accountID
        self.messageID = messageID
    }

    init?(sourceID: String) {
        guard sourceID.hasPrefix("gmail:") else { return nil }
        let value = sourceID.dropFirst("gmail:".count)
        guard let separator = value.firstIndex(of: ":"), let length = Int(value[..<separator]), length > 0 else {
            return nil
        }
        let bytes = value[value.index(after: separator)...].utf8
        guard length < bytes.count else { return nil }
        let accountEnd = bytes.index(bytes.startIndex, offsetBy: length)
        guard bytes[accountEnd] == 58, let account = String(bytes: bytes[..<accountEnd], encoding: .utf8),
              let message = String(bytes: bytes[bytes.index(after: accountEnd)...], encoding: .utf8),
              !message.isEmpty else { return nil }
        self.init(accountID: account, messageID: message)
    }

    var sourceID: String { "gmail:\(accountID.utf8.count):\(accountID):\(messageID)" }
}

// The subset of Gmail's messages.get(format=full) response used for reading a newsletter.
struct GmailMessage: Decodable {
    struct Part: Decodable {
        struct Header: Decodable { let name: String; let value: String }
        struct Body: Decodable {
            let data: String?
            let attachmentId: String?
            let size: Int?
        }
        let mimeType: String
        let filename: String?
        let headers: [Header]?
        let body: Body?
        let parts: [Part]?

        func header(_ name: String) -> String? {
            headers?.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
        }
    }
    let id: String
    let internalDate: String?
    let payload: Part
}

enum NewsletterImportError: LocalizedError {
    case invalidMessage, tooLarge, invalidBody, missingBody

    var errorDescription: String? {
        switch self {
        case .invalidMessage, .invalidBody: "Gmail returned a newsletter that Pelican Reader could not decode."
        case .tooLarge: "This newsletter exceeds the offline import size limit."
        case .missingBody: "This newsletter has no supported reading content."
        }
    }
}

struct NewsletterContent {
    private typealias Part = GmailMessage.Part
    private static let maxBytes = 2_000_000
    static let maxEncodedBytes = 2 * maxBytes
    private static let maxHTMLWithInlineImages = 4_000_000
    private static let maxParts = 100
    private static let maxDepth = 10

    private let message: GmailMessage
    private let parts: [Part]

    init(_ message: GmailMessage) throws {
        guard !message.id.isEmpty else { throw NewsletterImportError.invalidMessage }
        self.message = message
        var count = 0
        var parts: [Part] = []

        func visit(_ part: Part, depth: Int) throws {
            count += 1
            guard depth <= Self.maxDepth, count <= Self.maxParts else { throw NewsletterImportError.tooLarge }
            if part.header("Content-Disposition")?.lowercased().hasPrefix("attachment") == true { return }
            if part.mimeType.lowercased().hasPrefix("multipart/") {
                for child in part.parts ?? [] { try visit(child, depth: depth + 1) }
            } else if Self.isText(part) || Self.imageID(part) != nil {
                parts.append(part)
            }
        }
        try visit(message.payload, depth: 0)
        self.parts = parts.filter(Self.isText) + parts.filter { !Self.isText($0) }
    }

    var attachmentIDs: [String] {
        var seen = Set<String>()
        return parts.compactMap { part in
            guard let body = part.body, body.data == nil, let id = body.attachmentId,
                  (body.size ?? 0) <= Self.maxBytes, seen.insert(id).inserted else { return nil }
            return id
        }
    }

    func makeNewsletter(accountID: String, attachments: [String: String] = [:]) throws -> ImportedNewsletter {
        guard !accountID.isEmpty else { throw NewsletterImportError.invalidMessage }
        var totalBytes = 0
        var html: String?
        var plain: String?
        var images: [String: String] = [:]
        var bodyFailure = NewsletterImportError.missingBody

        for part in parts {
            let body = part.body
            let encoded = body?.data ?? body?.attachmentId.flatMap { attachments[$0] }
            let isText = Self.isText(part)
            // Prefer a readable body when one alternative or an optional inline image is broken.
            if (body?.size ?? 0) > Self.maxBytes || (encoded?.utf8.count ?? 0) > Self.maxEncodedBytes {
                if isText { bodyFailure = .tooLarge }
                continue
            }
            guard let encoded, !encoded.isEmpty else { continue }
            guard let data = Self.decodeBase64URL(encoded) else {
                if isText { bodyFailure = .invalidBody }
                continue
            }
            let mime = part.mimeType.lowercased()
            guard data.count <= Self.maxBytes - totalBytes else {
                if isText { bodyFailure = .tooLarge }
                continue
            }
            if isText {
                guard let value = String(data: data, encoding: Self.encoding(for: part)) else {
                    bodyFailure = .invalidBody
                    continue
                }
                if mime == "text/html", html == nil { html = value }
                if mime == "text/plain", plain == nil { plain = value }
            } else if let id = Self.imageID(part) {
                images[id] = "data:\(mime);base64,\(data.base64EncodedString())"
            }
            totalBytes += data.count
        }

        let content: String
        if let html { content = Self.replaceInlineImages(in: html, images: images) }
        else if let plain { content = "<pre>\(Self.linkedPlainText(plain))</pre>" }
        else { throw bodyFailure }
        // Supply offline defaults ahead of the message markup. Let the HTML parser close the head
        // and create the body for fragments, or use the sender's existing body and its attributes.
        let document = """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'">\(content)
        """
        let subject = message.payload.header("Subject")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = subject.flatMap { $0.isEmpty ? nil : $0 } ?? "Newsletter"
        let identity = GmailNewsletterID(accountID: accountID, messageID: message.id)
        let url = URL(string: "https://example.invalid/newsletter")!
        let mailbox = Self.senderMailbox(headers: message.payload.headers)
        let sender = Self.senderName(message.payload.header("From"))
        let received = message.internalDate.flatMap(Int64.init).map {
            Date(timeIntervalSince1970: Double($0) / 1000)
        }
        return ImportedNewsletter(
            sourceID: identity.sourceID,
            snapshot: PageSnapshot(data: Data(document.utf8), originalURL: url, title: title, format: .html,
                                   readingMetadata: PageReadingMetadata(publishedAt: nil,
                                                                        text: plain ?? html.flatMap(NewsletterOfflineImages.readableText),
                                                                        sourceName: sender, receivedAt: received,
                                                                        senderDomain: mailbox?.domain, senderAddress: mailbox?.address))
        )
    }

    func makeOfflineNewsletter(
        accountID: String, attachments: [String: String] = [:],
        download: @escaping NewsletterOfflineImages.Download = NewsletterImageRequest.download,
        checkActive: @MainActor () throws -> Void = {}
    ) async throws -> ImportedNewsletter {
        let newsletter = try makeNewsletter(accountID: accountID, attachments: attachments)
        let snapshot = try await NewsletterOfflineImages.capture(in: newsletter.snapshot, download: download,
                                                                checkActive: checkActive)
        return ImportedNewsletter(sourceID: newsletter.sourceID, snapshot: snapshot)
    }

    static func senderDomain(headers: [GmailMessage.Part.Header]?) -> String? {
        senderMailbox(headers: headers)?.domain
    }

    private static func senderMailbox(headers: [GmailMessage.Part.Header]?) -> (address: String, domain: String)? {
        let from = headers?.filter { $0.name.caseInsensitiveCompare("From") == .orderedSame }
        guard from?.count == 1 else { return nil }
        return senderMailbox(from?.first?.value)
    }

    static func senderDomain(_ from: String?) -> String? {
        senderMailbox(from)?.domain
    }

    // Accept a single unambiguous mailbox, never an address embedded in a display name.
    private static func senderMailbox(_ from: String?) -> (address: String, domain: String)? {
        guard let from else { return nil }
        let value = from.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = #"^(?:(?:"[^"\r\n]*"|[^<>",\r\n]+)?\s*<)?([A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+)@([A-Za-z0-9.-]+)>?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
              let localRange = Range(match.range(at: 1), in: value),
              let domainRange = Range(match.range(at: 2), in: value) else { return nil }
        // Angle brackets must be paired; reject lists and malformed headers.
        guard value.contains("<") == value.hasSuffix(">") else { return nil }
        let domain = String(value[domainRange]).lowercased()
        guard let url = NewsletterImageRequest.eligible("https://\(domain)/"), url.host == domain else { return nil }
        return (String(value[localRange]) + "@" + domain, domain)
    }

    private static func senderName(_ from: String?) -> String? {
        guard let from else { return nil }
        guard let opening = from.lastIndex(of: "<"), let closing = from[opening...].firstIndex(of: ">") else {
            return senderFallback(from)
        }
        let mailbox = String(from[from.index(after: opening)..<closing])
        var name = from[..<opening].trimmingCharacters(in: .whitespacesAndNewlines)
        if name.hasPrefix("\""), name.hasSuffix("\""), name.count >= 2 {
            name = String(name.dropFirst().dropLast())
                .replacingOccurrences(of: #"\\(.)"#, with: "$1", options: .regularExpression)
        }
        // Adjacent RFC 2047 encoded words share whitespace only for transport.
        name = name.replacingOccurrences(of: #"\?=\s+=\?"#, with: "?==?", options: .regularExpression)
        for word in encodedWord.matches(in: name, range: NSRange(name.startIndex..., in: name)).reversed() {
            guard let range = Range(word.range, in: name), let charset = Range(word.range(at: 1), in: name),
                  let scheme = Range(word.range(at: 2), in: name), let payload = Range(word.range(at: 3), in: name),
                  let decoded = decodeHeaderWord(charset: String(name[charset]), scheme: String(name[scheme]),
                                                 payload: String(name[payload])) else { continue }
            name.replaceSubrange(range, with: decoded)
        }
        name = name.components(separatedBy: .whitespacesAndNewlines.union(.controlCharacters))
            .filter { !$0.isEmpty }.joined(separator: " ")
        return name.isEmpty || name.caseInsensitiveCompare(mailbox) == .orderedSame
            ? senderFallback(mailbox) : String(name.prefix(200))
    }

    private static let mailboxPattern = try! NSRegularExpression(
        pattern: #"^([^\s@<>]+)@([A-Za-z0-9.-]+)(?:\s*\(([^()]*)\))?$"#
    )

    private static func senderFallback(_ mailbox: String) -> String? {
        let address = mailbox.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = mailboxPattern.firstMatch(in: address, range: NSRange(address.startIndex..., in: address)),
              let user = Range(match.range(at: 1), in: address), let host = Range(match.range(at: 2), in: address)
        else { return nil }
        if let comment = Range(match.range(at: 3), in: address), !address[comment].contains("@") {
            let display = address[comment].trimmingCharacters(in: .whitespacesAndNewlines)
            if !display.isEmpty { return String(display.prefix(200)) }
        }
        let labels = address[host].lowercased().split(separator: ".")
        guard labels.count >= 2 else { return nil }
        let brandIndex = labels.count >= 3 && labels.last?.count == 2 && ["co", "com", "net", "org"].contains(labels[labels.count - 2])
            ? labels.count - 3 : labels.count - 2
        let brand = labels[brandIndex]
        switch brand {
        case "nytimes": return "The New York Times"
        case "sfchronicle": return "San Francisco Chronicle"
        case "gmail", "outlook", "hotmail", "live", "icloud", "yahoo", "aol", "proton", "protonmail":
            let userName = address[user].prefix { $0 != "+" }
            return String(userName.split { ".-_".contains($0) }.map { $0.capitalized }.joined(separator: " ").prefix(200))
        default:
            return String(brand.replacingOccurrences(of: "-", with: " ").capitalized.prefix(200))
        }
    }

    private static let encodedWord = try! NSRegularExpression(pattern: #"=\?([^?]+)\?([BbQq])\?([^?]*)\?="#)

    private static func decodeHeaderWord(charset: String, scheme: String, payload: String) -> String? {
        let data: Data?
        if scheme.lowercased() == "b" {
            data = Data(base64Encoded: payload)
        } else {
            var bytes: [UInt8] = []
            var encoded = Array(payload.utf8)[...]
            while let first = encoded.popFirst() {
                if first == 61 {
                    guard encoded.count >= 2, let byte = UInt8(String(decoding: encoded.prefix(2), as: UTF8.self), radix: 16)
                    else { return nil }
                    bytes.append(byte)
                    encoded = encoded.dropFirst(2)
                } else {
                    bytes.append(first == 95 ? 32 : first)
                }
            }
            data = Data(bytes)
        }
        let encoding = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
        guard let data, encoding != kCFStringEncodingInvalidId else { return nil }
        return String(data: data, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding)))
    }

    private static func isText(_ part: Part) -> Bool {
        (part.filename ?? "").isEmpty && ["text/html", "text/plain"].contains(part.mimeType.lowercased())
    }

    private static func imageID(_ part: Part) -> String? {
        guard ["image/png", "image/jpeg", "image/gif", "image/webp"].contains(part.mimeType.lowercased()),
              let id = part.header("Content-ID")?.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t\r\n")),
              !id.isEmpty else { return nil }
        return id
    }

    private static func decodeBase64URL(_ encoded: String) -> Data? {
        var base64 = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.utf8.count % 4) % 4)
        return Data(base64Encoded: base64)
    }

    private static func encoding(for part: Part) -> String.Encoding {
        guard let parameter = part.header("Content-Type")?.split(separator: ";").dropFirst().first(where: {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("charset=")
        }), let value = parameter.split(separator: "=", maxSplits: 1).last else { return .utf8 }
        let name = value.trimmingCharacters(in: CharacterSet(charactersIn: " \"'\t\r\n"))
        let encoding = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        guard encoding != kCFStringEncodingInvalidId else { return .utf8 }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))
    }

    private static let inlineImagePattern = try! NSRegularExpression(
        pattern: #"(?i)(?<![\w:-])(src|background)\s*=\s*(?:"cid:([^"]+)"|'cid:([^']+)'|cid:([^\s>]+))"#
    )

    private static func replaceInlineImages(in html: String, images: [String: String]) -> String {
        guard !images.isEmpty else { return html }
        var bytesRemaining = max(0, maxHTMLWithInlineImages - html.utf8.count)
        var content = ""
        var cursor = html.startIndex
        // Each replacement copies a complete data URL. Bound expansion before appending,
        // including when the sender repeats a large inline image many times.
        inlineImagePattern.enumerateMatches(in: html, range: NSRange(html.startIndex..., in: html)) { match, _, _ in
            guard let match, let range = Range(match.range, in: html),
                  let attributeRange = Range(match.range(at: 1), in: html),
                  let idRange = (2...4).compactMap({ Range(match.range(at: $0), in: html) }).first else { return }
            let cid = String(html[idRange])
            guard let image = images[cid.removingPercentEncoding ?? cid] else { return }
            let attribute = html[attributeRange]
            let growth = attribute.utf8.count + 3 + image.utf8.count - html[range].utf8.count
            guard growth <= bytesRemaining else { return }
            bytesRemaining -= growth
            content += html[cursor..<range.lowerBound]
            content += "\(attribute)=\"\(image)\""
            cursor = range.upperBound
        }
        content += html[cursor...]
        return content
    }

    private static let linkDetector = try! NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    private static func linkedPlainText(_ text: String) -> String {
        var result = ""
        var cursor = text.startIndex
        let matches = linkDetector.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for match in matches {
            guard let url = match.url, let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  let range = Range(match.range, in: text) else { continue }
            result += escapeHTML(String(text[cursor..<range.lowerBound]))
            result += "<a href=\"\(escapeHTML(url.absoluteString))\">\(escapeHTML(String(text[range])))</a>"
            cursor = range.upperBound
        }
        result += escapeHTML(String(text[cursor...]))
        return result
    }

    private static func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
