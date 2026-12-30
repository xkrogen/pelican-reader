import Foundation
import NaturalLanguage
import WebKit

struct PageReadingMetadata: Codable, Equatable, Sendable {
    let publishedAt: Date?
    let sourceName: String?
    let receivedAt: Date?
    let wordCount: Int?
    let icon: Data?
    let senderDomain: String?
    let senderAddress: String?

    var minutes: Int? {
        guard let wordCount, wordCount > 0 else { return nil }
        return Int(ceil(Double(wordCount) / 225))
    }

    init(publishedAt: Date?, text: String?, sourceName: String? = nil, receivedAt: Date? = nil, icon: Data? = nil,
         senderDomain: String? = nil, senderAddress: String? = nil) {
        self.icon = icon
        self.senderDomain = senderDomain
        self.senderAddress = senderAddress
        self.sourceName = sourceName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.receivedAt = receivedAt
        self.publishedAt = publishedAt
        wordCount = text.flatMap { text in
            let tokenizer = NLTokenizer(unit: .word)
            tokenizer.string = text
            let count = tokenizer.tokens(for: text.startIndex..<text.endIndex).count
            return count > 0 ? count : nil
        }
    }

    func withIcon(_ icon: Data?) -> Self {
        Self(publishedAt: publishedAt, sourceName: sourceName, receivedAt: receivedAt, wordCount: wordCount, icon: icon,
             senderDomain: senderDomain, senderAddress: senderAddress)
    }

    func withSenderDomain(_ senderDomain: String?) -> Self {
        Self(publishedAt: publishedAt, sourceName: sourceName, receivedAt: receivedAt, wordCount: wordCount, icon: icon,
             senderDomain: senderDomain, senderAddress: senderAddress)
    }

    private init(publishedAt: Date?, sourceName: String?, receivedAt: Date?, wordCount: Int?, icon: Data?,
                 senderDomain: String?, senderAddress: String?) {
        self.publishedAt = publishedAt
        self.sourceName = sourceName
        self.receivedAt = receivedAt
        self.wordCount = wordCount
        self.senderDomain = senderDomain
        self.senderAddress = senderAddress
        self.icon = icon
    }

    @MainActor
    static func capture(in webView: WKWebView) async -> Self? {
        let result = try? await webView.evaluateJavaScript(
            """
            (() => {
                const content = document.querySelector('article') ||
                    document.querySelector('main, [role="main"]');
                const published = document.querySelector(
                    'meta[property="article:published_time"], meta[name="article:published_time"], meta[itemprop="datePublished"]'
                )?.content || content?.querySelector('time[itemprop="datePublished"]')?.dateTime;
                // Use visible article text. Avoid counting navigation and document-wide boilerplate.
                const site = document.querySelector('meta[property="og:site_name"], meta[name="application-name"]')?.content;
                const icons = Array.from(document.head?.querySelectorAll(
                    'link[rel~="icon" i], link[rel~="apple-touch-icon" i], link[rel~="apple-touch-icon-precomposed" i]'
                ) || []).slice(0, 4).map(link => link.href);
                return { site: site?.trim().slice(0, 100) || '', published: published || '', text: content?.innerText.slice(0, 250000) || '', icons };
            })()
            """,
            in: nil, contentWorld: .defaultClient
        ) as? [String: Any]
        guard let result else { return nil }
        let date = (result["published"] as? String).flatMap(Self.parsePublication)
        var urls: [URL] = []
        for value in result["icons"] as? [String] ?? [] {
            if let url = NewsletterImageRequest.eligible(value), !urls.contains(url) { urls.append(url) }
        }
        if let page = webView.url, let root = URL(string: "/favicon.ico", relativeTo: page)?.absoluteURL,
           let url = NewsletterImageRequest.eligible(root.absoluteString), !urls.contains(url) { urls.append(url) }
        let icon = await SourceIcon.fetch(urls)
        let metadata = Self(publishedAt: date, text: result["text"] as? String, sourceName: result["site"] as? String, icon: icon)
        return metadata.publishedAt == nil && metadata.wordCount == nil && metadata.sourceName?.isEmpty != false && metadata.icon == nil ? nil : metadata
    }

    static func parsePublication(_ value: String) -> Date? {
        let formatted = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: formatted) { return date }
        iso.formatOptions = [.withInternetDateTime]
        return iso.date(from: formatted)
    }
}
