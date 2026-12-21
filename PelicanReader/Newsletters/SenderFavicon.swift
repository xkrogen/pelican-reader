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
        for homepage in homepages {
            guard !Task.isCancelled, ContinuousClock.now < deadline else { return nil }
            guard visitedPages.insert(homepage).inserted else { continue }
            // A sender's bare domain may accept mail but never answer HTTPS.
            // Leave time for the next host, including its redirects and icon.
            let limit = homepage == homepages.last ? deadline : min(deadline, .now + .seconds(3))
            let head = await before(limit) { await pageHead(homepage) }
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
                if let data = await before(iconLimit, { await download(icon)?.data }), !Task.isCancelled,
                   let favicon = SourceIcon.normalizedFavicon(data) { return favicon }
            }
        }
        return nil
    }

    private static func before<T: Sendable>(
        _ deadline: ContinuousClock.Instant, _ request: @escaping @Sendable () async -> T?
    ) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await request() }
            group.addTask {
                try? await Task.sleep(until: deadline, clock: .continuous)
                return nil
            }
            let result = await group.next() ?? nil
            group.cancelAll()
            return result
        }
    }

    static func homepages(for domain: String) -> [URL] {
        let host = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        func homepage(_ name: String) -> URL? {
            guard let url = NewsletterImageRequest.eligible("https://\(name)/"), url.host == name else { return nil }
            return url
        }
        guard let exact = homepage(host) else { return [] }
        let labels = host.split(separator: ".")
        guard let last = labels.last else { return [] }
        let commonTLD = publisherTLDs.contains(String(last))
        let uk = labels.suffix(2).elementsEqual(["co", "uk"])
        if (labels.count == 2 && commonTLD) || (labels.count == 3 && uk) {
            guard let www = homepage("www." + host) else { return [exact] }
            return [exact, www]
        }
        // Strip one familiar mail-only label on common publisher domains.
        guard let first = labels.first, mailLabels.contains(String(first)) else { return [exact] }
        let hasPublisherTLD = labels.count == 3 && commonTLD
        let hasUKPublisherSuffix = labels.count == 4 && uk
        guard hasPublisherTLD || hasUKPublisherSuffix else { return [exact] }
        let publisher = labels.dropFirst().joined(separator: ".")
        guard !sharedSuffixes.contains(publisher) else { return [exact] }
        return [exact] + [publisher, "www." + publisher].compactMap(homepage)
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
        var urls: [URL] = []
        for index in 0..<Int(nodes.nodeNr) {
            guard let node = table[index], let relation = property(node, "rel") else { continue }
            let tokens = relation.lowercased().split(whereSeparator: \.isWhitespace)
            guard tokens.contains("icon") || tokens.contains("apple-touch-icon"),
                  let address = property(node, "href"), let url = iconURL(address, relativeTo: page),
                  !urls.contains(url) else { continue }
            urls.append(url)
            if urls.count == 2 { break }
        }
        return urls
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
