import CFNetwork
import Foundation
import Network

enum NewsletterImageRequest {
    static let pageHeadLimit = 128 * 1024

    static let download: NewsletterOfflineImages.Download = { url in
        guard var url = eligible(url.absoluteString) else { return nil }
        for _ in 0..<3 {
            guard !Task.isCancelled, let response = await fetch(url) else { return nil }
            if let location = response.location {
                guard let redirected = URL(string: location, relativeTo: url)?.absoluteURL,
                      let allowed = eligible(redirected.absoluteString), allowed != url else { return nil }
                url = allowed
            } else if let data = response.data {
                return OfflinePageResource(data: data, mimeType: response.mimeType)
            } else {
                return nil
            }
        }
        return nil
    }

    static func isLivePreviewEligible(_ url: URL) -> Bool {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-enable-test-fixtures"),
           url.scheme == "http", url.port == 8765, url.user == nil, url.password == nil {
            if url.host() == "localhost", url.path() == "/session/redirect" { return true }
            if url.host() == "127.0.0.1", ["/session/article", "/feature"].contains(url.path()) { return true }
        }
        #endif
        return previewTarget(url, allowArticleRedirects: true) != nil
    }

    // Use the same address checks and pinned, credential-free transport as remote images.
    static func pageHeadResponse(
        _ initial: URL,
        allowLocalFixture: Bool = false,
        allowArticleRedirects: Bool = false
    ) async -> (url: URL, data: Data)? {
        var url = initial
        var visited: Set<URL> = []
        for _ in 0..<(allowArticleRedirects ? 8 : 3) {
            guard !Task.isCancelled, let target = previewTarget(url, allowLocalFixture: allowLocalFixture,
                                                                allowArticleRedirects: allowArticleRedirects),
                  visited.insert(target).inserted,
                  let response = await fetch(target, preview: true) else { return nil }
            if let location = response.location {
                guard let next = URL(string: location, relativeTo: target) else { return nil }
                url = next.absoluteURL
            } else {
                guard let data = response.data else { return nil }
                if allowArticleRedirects, url.scheme == "https", url.host() == target.host() {
                    // Keep the fragment for navigation even though HTTP requests omit it.
                    return (url, data)
                }
                return (target, data)
            }
        }
        return nil
    }

    static func previewTarget(
        _ url: URL,
        allowLocalFixture: Bool = true,
        allowArticleRedirects: Bool = false
    ) -> URL? {
        #if DEBUG && targetEnvironment(simulator)
        if allowLocalFixture, ProcessInfo.processInfo.arguments.contains("-enable-test-fixtures"),
           (url.absoluteString == "http://127.0.0.1:8765/public-preview" ||
            (allowArticleRedirects && url.absoluteString == "http://127.0.0.1:8765/track/story?uid=42")) { return url }
        #endif
        let address = url.absoluteString.removingPercentEncoding ?? url.absoluteString
        let accountAction = #"(?i)(?:^|[/?&=._-])(?:unsub(?:scribe)?|remove|sign[-_]?in|login|opt[-_]?out|logout|sign[-_]?out|magic[-_]?link|password|verify|confirm|activate|delete|reset|auth)(?:$|[/?&=._#-])"#
        guard address.range(of: accountAction, options: .regularExpression) == nil else { return nil }

        // Tapped links may be signed. Preserve every query field and apply the
        // same policy at each redirect, independent of the image tracker filter.
        if allowArticleRedirects {
            return validatedURL(url.absoluteString, tapped: true)
        }
        guard !address.lowercased().contains("token="),
              !url.pathComponents.contains(where: { $0.count > 120 && (!$0.contains("-") || $0.contains("~")) }),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return nil }
        // Drop campaign fields from background metadata requests. Keep the encoded
        // values and ordering of article parameters, including repeated keys.
        if let query = parts.percentEncodedQuery {
            let fields = query.split(separator: "&", omittingEmptySubsequences: false)
            let names = fields.map {
                let name = String($0.prefix { $0 != "=" })
                return (name.removingPercentEncoding ?? name).lowercased()
            }
            let hasNewsletterCampaign = names.contains("campaign_id") && names.contains("instance_id")
            let kept: [Substring] = zip(fields, names).compactMap { field, name in
                if name.hasPrefix("utm_") || ["tracking", "gclid", "fbclid", "mc_cid", "mc_eid"].contains(name) {
                    return nil
                }
                if hasNewsletterCampaign && ["campaign_id", "emc", "instance_id", "regi_id", "segment_id", "user_id"].contains(name) {
                    return nil
                }
                return field
            }
            parts.percentEncodedQuery = kept.isEmpty ? nil : kept.joined(separator: "&")
        }
        return parts.string.flatMap(eligible)
    }

    static func eligible(_ source: String) -> URL? {
        validatedURL(source, tapped: false)
    }

    private static func validatedURL(_ source: String, tapped: Bool) -> URL? {
        let address = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard address.utf8.count <= (tapped ? 16_384 : 4096),
              var parts = URLComponents(string: address.hasPrefix("//") ? "https:" + address : address),
              let scheme = parts.scheme?.lowercased(), scheme == "https" || scheme == "http",
              parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == (scheme == "http" ? 80 : 443),
              let host = parts.host?.lowercased(), host.utf8.count <= 253,
              host.range(of: #"^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{1,62}$"#,
                         options: .regularExpression) != nil,
              !["local", "localhost", "internal", "lan", "home", "arpa", "test", "invalid", "example"]
                .contains(host.split(separator: ".").last.map(String.init) ?? "")
        else { return nil }
        guard tapped || !isTracker(parts) else { return nil }
        parts.scheme = "https"
        parts.port = nil
        parts.fragment = nil
        return parts.url
    }

    static func isTracker(_ source: String) -> Bool {
        let address = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: address.hasPrefix("//") ? "https:" + address : address),
              parts.host != nil else { return false }
        return isTracker(parts)
    }

    private static func isTracker(_ parts: URLComponents) -> Bool {
        let host = parts.host?.lowercased() ?? ""
        let tracking = #"(?i)(?:^|[./_?=-])(?:track(?:ing|er)?|pixel|beacon|open(?:ed|s)?|analytics|(?:o|t)\.gif)(?:[./_?=-]|$)"#
        return host.split(separator: ".").contains("liveintent") ||
            (host + "/" + parts.path).range(of: tracking, options: .regularExpression) != nil ||
            (parts.queryItems ?? []).contains {
                $0.name.range(of: #"(?i)^(?:e-?mail|recipient(?:[_-]?id)?|subscriber(?:[_-]?id)?|user[_-]?id|uid|track(?:ing)?(?:[_-]?id)?)$"#,
                              options: .regularExpression) != nil
            }
    }

    private struct Response {
        var data: Data?
        var mimeType = ""
        var location: String?
    }

    private static let transportQueue = DispatchQueue(label: "PelicanReader.newsletter-images", attributes: .concurrent)
    private static let headerLimit = 24_000
    private static let overheadLimit = 100_000
    private static let crlf = Data([13, 10])
    private static let headerEnd = Data([13, 10, 13, 10])

    private static func fetch(_ url: URL, preview: Bool = false) async -> Response? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let hostname = parts.host,
              !Task.isCancelled else { return nil }

        // The TLS socket uses the checked address, avoiding a second DNS lookup at connect time.
        // SNI and certificate verification still use the original hostname.
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, hostname)
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, "http/1.1")
        let parameters = NWParameters(tls: tls)
        let target = (parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath)
            + (parts.percentEncodedQuery.map { "?\($0)" } ?? "")
        guard target.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        let request = Data(("GET \(target) HTTP/1.1\r\nHost: \(hostname)\r\nAccept: \(preview ? "text/html" : "image/*")\r\nUser-Agent: PelicanReader/1.0\r\n" +
                            "Accept-Encoding: identity\r\nConnection: close\r\n\r\n").utf8)
        #if DEBUG && targetEnvironment(simulator)
        if preview, hostname == "127.0.0.1" {
            return await exchange(request, connection: NWConnection(host: "127.0.0.1", port: 8765, using: .tcp), preview: true)
        }
        #endif
        guard let endpoints = await endpoints(for: hostname) else { return nil }
        for endpoint in endpoints where !Task.isCancelled {
            if let response = await exchange(request, connection: NWConnection(to: endpoint, using: parameters), preview: preview) {
                return response
            }
        }
        return nil
    }

    private static func endpoints(for host: String) async -> [NWEndpoint]? {
        let answers = AsyncStream<[NWEndpoint]?> { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.yield(resolve(host))
                continuation.finish()
            }
            transportQueue.asyncAfter(deadline: .now() + 2) { continuation.finish() }
        }
        for await endpoints in answers { return endpoints }
        return nil
    }

    private static func resolve(_ host: String) -> [NWEndpoint]? {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var head: UnsafeMutablePointer<addrinfo>?
        // Use an absolute DNS name so the resolver doesn't try local search suffixes.
        guard getaddrinfo(host + ".", nil, &hints, &head) == 0, let head else { return nil }
        defer { freeaddrinfo(head) }
        var ipv4: IPv4Address?
        var ipv6: IPv6Address?
        var cursor: UnsafeMutablePointer<addrinfo>? = head
        while let entry = cursor?.pointee {
            cursor = entry.ai_next
            switch entry.ai_family {
            case AF_INET:
                let socket = UnsafeRawPointer(entry.ai_addr).assumingMemoryBound(to: sockaddr_in.self)
                let data = withUnsafeBytes(of: socket.pointee.sin_addr) { Data($0) }
                guard publicIPv4(Array(data)) else { return nil }
                if ipv4 == nil { ipv4 = IPv4Address(data) }
            case AF_INET6:
                let socket = UnsafeRawPointer(entry.ai_addr).assumingMemoryBound(to: sockaddr_in6.self)
                let data = withUnsafeBytes(of: socket.pointee.sin6_addr) { Data($0) }
                guard publicIPv6(Array(data)) else { return nil }
                if ipv6 == nil { ipv6 = IPv6Address(data) }
            default:
                continue
            }
        }
        return [ipv4.map { NWEndpoint.hostPort(host: .ipv4($0), port: .https) },
                ipv6.map { NWEndpoint.hostPort(host: .ipv6($0), port: .https) }].compactMap { $0 }
    }

    static func publicIPv4(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 4 else { return false }
        let a = bytes[0], b = bytes[1], c = bytes[2]
        return (1...223).contains(a) && ![10, 127].contains(a) &&
            !(a == 100 && (64...127).contains(b)) &&
            !(a == 169 && b == 254) && !(a == 172 && (16...31).contains(b)) &&
            !(a == 192 && (b == 168 || (b == 0 && [0, 2].contains(c)) || (b == 88 && c == 99))) &&
            !(a == 198 && (b == 18 || b == 19 || (b == 51 && c == 100))) &&
            !(a == 203 && b == 0 && c == 113)
    }

    static func publicIPv6(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 16 else { return false }
        // Permit well-known NAT64 only when the embedded IPv4 destination is public.
        if bytes.prefix(12).elementsEqual([0, 100, 255, 155, 0, 0, 0, 0, 0, 0, 0, 0]) {
            return publicIPv4(Array(bytes.suffix(4)))
        }
        return (0x20...0x3f).contains(bytes[0]) &&
            !(bytes[0] == 0x20 && bytes[1] == 0x01 && (bytes[2] <= 1 || (bytes[2] == 0x0d && bytes[3] == 0xb8))) &&
            !(bytes[0] == 0x20 && bytes[1] == 0x02) &&
            !(bytes[0] == 0x3f && bytes[1] == 0xff)
    }

    private static func exchange(_ request: Data, connection: NWConnection, preview: Bool) async -> Response? {
        await withTaskCancellationHandler {
            guard !Task.isCancelled else { return nil }
            connection.start(queue: transportQueue)
            transportQueue.asyncAfter(deadline: .now() + 4) { connection.cancel() }
            defer { connection.cancel() }
            let sent = await withCheckedContinuation { completion in
                connection.send(content: request, completion: .contentProcessed { error in
                    completion.resume(returning: error == nil)
                })
            }
            return sent ? await readResponse(connection, preview: preview) : nil
        } onCancel: {
            connection.cancel()
        }
    }

    private static func readResponse(_ connection: NWConnection, preview: Bool) async -> Response? {
        var buffer = Data()
        var header: CFHTTPMessage?
        var length: Int?
        var chunked = false
        var mime = ""
        var limit = NewsletterOfflineImages.imageLimit
        while !Task.isCancelled {
            let (data, complete, failed) = await withCheckedContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 32_768) { data, _, complete, error in
                    continuation.resume(returning: (data, complete, error != nil))
                }
            }
            guard !failed else { return nil }
            if let data { buffer.append(data) }
            if header == nil {
                guard let end = buffer.range(of: headerEnd)?.upperBound else {
                    if complete || buffer.count > headerLimit { return nil }
                    continue
                }
                guard end <= headerLimit else { return nil }
                let message = CFHTTPMessageCreateEmpty(nil, false).takeRetainedValue()
                let parsed = buffer.withUnsafeBytes { bytes in
                    CFHTTPMessageAppendBytes(message, bytes.bindMemory(to: UInt8.self).baseAddress!, end)
                }
                guard parsed, CFHTTPMessageIsHeaderComplete(message) else { return nil }
                let status = CFHTTPMessageGetResponseStatusCode(message)
                func field(_ name: CFString) -> String? {
                    CFHTTPMessageCopyHeaderFieldValue(message, name)?.takeRetainedValue() as String?
                }
                if [301, 302, 303, 307, 308].contains(status), let location = field("Location" as CFString) {
                    return Response(location: location)
                }
                guard status == 200 else { return nil }
                let encoding = field("Content-Encoding" as CFString)?.lowercased() ?? "identity"
                guard encoding == "identity" else { return nil }
                mime = field("Content-Type" as CFString)?.lowercased().split(separator: ";").first.map(String.init) ?? ""
                if preview {
                    guard mime == "text/html" || mime == "application/xhtml+xml" else { return nil }
                } else {
                    guard mime.hasPrefix("image/") || mime.isEmpty || mime == "application/octet-stream" else { return nil }
                    if mime == "image/gif" { limit = NewsletterOfflineImages.gifLimit }
                }
                if let transfer = field("Transfer-Encoding" as CFString) {
                    guard transfer.lowercased() == "chunked" else { return nil }
                    chunked = true
                } else if let contentLength = field("Content-Length" as CFString) {
                    guard let size = Int(contentLength), size > 0, preview || size <= limit else { return nil }
                    length = size
                }
                buffer = Data(buffer[end...])
                header = message
            }
            if preview {
                let maxBytes = pageHeadLimit
                let head = chunked ? decodeChunks(buffer, limit: maxBytes, partial: true) : Data(buffer.prefix(maxBytes))
                guard let head else { return nil }
                if complete || length == buffer.count || buffer.count >= maxBytes ||
                   String(decoding: head, as: UTF8.self).localizedCaseInsensitiveContains("</head>") {
                    return Response(data: head, mimeType: mime)
                }
                continue
            }
            guard buffer.count <= limit + (chunked ? overheadLimit : 0) else { return nil }
            if let length, buffer.count >= length {
                guard buffer.count == length else { return nil }
                return Response(data: buffer, mimeType: mime)
            }
            if complete {
                if chunked {
                    guard let decoded = decodeChunks(buffer, limit: limit) else { return nil }
                    return Response(data: decoded, mimeType: mime)
                }
                return length == nil ? Response(data: buffer, mimeType: mime) : nil
            }
        }
        return nil
    }

    private static func decodeChunks(_ input: Data, limit: Int, partial: Bool = false) -> Data? {
        var data = Data()
        var offset = 0
        while offset < input.count {
            guard let newline = input.range(of: crlf, in: offset..<min(input.count, offset + 256)) else { return partial ? data : nil }
            guard
                  let sizeField = String(bytes: input[offset..<newline.lowerBound], encoding: .ascii)?.split(separator: ";").first,
                  let size = Int(sizeField, radix: 16), size >= 0 else { return nil }
            if size == 0 { return data }
            let start = newline.upperBound
            if partial && (size > limit - data.count || size > input.count - start - 2) {
                data.append(input[start...].prefix(min(size, limit - data.count)))
                return data
            }
            guard size <= limit - data.count else { return nil }
            let end = start + size
            guard end + 2 <= input.count, input[end..<(end + 2)] == crlf else { return nil }
            data.append(input[start..<end])
            offset = end + 2
        }
        return partial ? data : nil
    }
}
