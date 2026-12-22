import Foundation
import libxml2

enum SenderFavicon {
    typealias PageHead = @Sendable (URL) async -> (url: URL, data: Data)?

    private static let mailLabels: Set<String> = ["email", "emails", "mail", "news", "newsletter", "newsletters"]
    private static let publisherTLDs: Set<String> = ["ai", "com", "edu", "net", "org"]
    private static let sharedSuffixes: Set<String> = [
        "com.ai", "net.ai", "org.ai", "off.ai", "gov.ai", "edu.ai",
        "amazonaws.com", "appspot.com", "azurewebsites.net", "blogspot.com", "blogspot.co.uk",
        "beehiiv.com", "cloudfront.net", "firebaseapp.com", "herokuapp.com", "list-manage.com",
        "myshopify.com", "substack.com", "tumblr.com", "weebly.com", "wixsite.com", "wordpress.com",
        "wpengine.com"
    ]

    static func fetch(domain: String) async -> Data? {
        await fetch(domain: domain, pageHead: { await NewsletterImageRequest.pageHeadResponse($0) },
                    download: NewsletterImageRequest.download)
    }

    static func fetch(
        domain: String, pageHead: @escaping PageHead, download: @escaping NewsletterOfflineImages.Download
    ) async -> Data? {
        let homepages = homepages(for: domain)
        let deadline = ContinuousClock.now + .seconds(8)
        var visitedPages = Set<URL>()
        var attemptedIcons = Set<URL>()
        var best: SourceIcon.Favicon?
        for homepage in homepages {
            guard !Task.isCancelled, ContinuousClock.now < deadline else { break }
            guard visitedPages.insert(homepage).inserted else { continue }
            // A sender's bare domain may accept mail but never answer HTTPS.
            // Leave time for the next host, including its redirects and icon.
            let limit = homepage == homepages.last ? deadline : min(deadline, .now + .seconds(3))
            let head = await SourceIcon.before(limit) { await pageHead(homepage) }
            let finalURL = head?.url ?? homepage
            // A redirect to the final fallback host consumes that candidate.
            // Give its icon the remaining budget even if the redirect was slow.
            let iconLimit = finalURL.host == homepages.last?.host ? deadline : limit
            visitedPages.insert(finalURL)
            var icons = head.map { declaredIcons(in: $0.data, relativeTo: $0.url) } ?? []
            if let root = iconURL("/favicon.ico", relativeTo: finalURL) { icons.append(root) }
            for icon in icons {
                guard !Task.isCancelled, ContinuousClock.now < iconLimit else { break }
                guard attemptedIcons.insert(icon).inserted else { continue }
                guard let data = await SourceIcon.before(iconLimit, { await download(icon)?.data }), !Task.isCancelled,
                      let favicon = SourceIcon.normalizedFavicon(data), favicon.rank > (best?.rank ?? 0) else { continue }
                if favicon.isIdeal { return favicon.data }
                best = favicon
            }
        }
        return Task.isCancelled ? nil : best?.data
    }

    static func homepages(for domain: String) -> [URL] {
        let host = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        func homepage(_ name: String) -> URL? {
            guard let url = NewsletterImageRequest.eligible("https://\(name)/"), url.host == name else { return nil }
            return url
        }
        guard let exact = homepage(host) else { return [] }
        if isPublisherDomain(host) {
            guard let www = homepage("www." + host) else { return [exact] }
            return [exact, www]
        }
        guard let publisher = publisherParent(of: host) else { return [exact] }
        return [exact] + [publisher, "www." + publisher].compactMap(homepage)
    }

    static func publisherHost(for domain: String) -> String {
        let host = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        return publisherParent(of: bare) ?? bare
    }

    private static func isPublisherDomain(_ host: String) -> Bool {
        let labels = host.split(separator: ".")
        if labels.count == 3 { return labels.suffix(2).elementsEqual(["co", "uk"]) }
        guard labels.count == 2, let last = labels.last else { return false }
        return publisherTLDs.contains(String(last))
    }

    private static func publisherParent(of host: String) -> String? {
        // Strip one familiar mail-only label on common publisher domains.
        guard let dot = host.firstIndex(of: "."), mailLabels.contains(String(host[..<dot])) else { return nil }
        let publisher = String(host[host.index(after: dot)...])
        guard isPublisherDomain(publisher), !sharedSuffixes.contains(publisher) else { return nil }
        return publisher
    }

    private static func declaredIcons(in data: Data, relativeTo page: URL) -> [URL] {
        guard data.count <= NewsletterImageRequest.pageHeadLimit,
              let document = data.withUnsafeBytes({ bytes in
                  htmlReadMemory(bytes.baseAddress?.assumingMemoryBound(to: CChar.self), Int32(bytes.count), nil, "UTF-8",
                                 Int32(HTML_PARSE_NONET.rawValue | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue))
              }) else { return [] }
        defer { xmlFreeDoc(document) }
        guard let context = xmlXPathNewContext(document) else { return [] }
        defer { xmlXPathFreeContext(context) }
        guard let matches = xmlXPathEvalExpression("/html/head/link", context) else { return [] }
        defer { xmlXPathFreeObject(matches) }
        guard let nodes = matches.pointee.nodesetval?.pointee, let table = nodes.nodeTab, nodes.nodeNr > 0 else { return [] }
        var candidates: [URL: (priority: Int, order: Int)] = [:]
        for index in 0..<Int(nodes.nodeNr) {
            guard let node = table[index], let relation = property(node, "rel") else { continue }
            let tokens = relation.lowercased().split(whereSeparator: \.isWhitespace)
            let isTouchIcon = tokens.contains("apple-touch-icon") || tokens.contains("apple-touch-icon-precomposed")
            guard tokens.contains("icon") || isTouchIcon,
                  let address = property(node, "href"), let url = iconURL(address, relativeTo: page) else { continue }
            let priority = declaredResolution(property(node, "sizes"))
                ?? (isTouchIcon ? SourceIcon.faviconPixelSize : 0)
            if let previous = candidates[url], previous.priority >= priority { continue }
            candidates[url] = (priority, candidates[url]?.order ?? index)
        }
        return candidates.sorted { lhs, rhs in
            if lhs.value.priority == rhs.value.priority { return lhs.value.order < rhs.value.order }
            return lhs.value.priority > rhs.value.priority
        }.prefix(4).map(\.key)
    }

    private static func declaredResolution(_ sizes: String?) -> Int? {
        let tokens = sizes?.lowercased().split(whereSeparator: \.isWhitespace) ?? []
        return tokens.compactMap { token -> Int? in
            if token == "any" { return SourceIcon.faviconPixelSize }
            let dimensions = token.split(separator: "x", omittingEmptySubsequences: false)
            guard dimensions.count == 2, let width = Int(dimensions[0]), let height = Int(dimensions[1]),
                  (2...8192).contains(width), (2...8192).contains(height),
                  max(width, height) <= min(width, height) * 2 else { return nil }
            return min(max(width, height), SourceIcon.faviconPixelSize)
        }.max()
    }

    private static func property(_ node: xmlNodePtr, _ name: String) -> String? {
        guard let value = xmlGetProp(node, name) else { return nil }
        defer { xmlFree(value) }
        return String(cString: value)
    }

    private static func iconURL(_ address: String, relativeTo page: URL) -> URL? {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty, let absolute = URL(string: address, relativeTo: page)?.absoluteURL else { return nil }
        return NewsletterImageRequest.eligible(absolute.absoluteString)
    }
}
