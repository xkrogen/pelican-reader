import Foundation

struct FeedPage {
    var title: String?
    var entries: [FeedEntry] = []
    var next: URL?
}

enum FeedParser {
    private struct JSONFeed: Decodable {
        struct Item: Decodable {
            let id: String
            let url: String?
            let external_url: String?
            let title: String?
            let date_published: String?
            let date_modified: String?
        }

        let version: String
        let title: String
        let next_url: String?
        let items: [Item]
    }

    static func parse(_ data: Data, relativeTo url: URL) throws -> FeedPage {
        // JSONDecoder handles a byte order mark and detects UTF-16/32 JSON.
        if let feed = try? JSONDecoder().decode(JSONFeed.self, from: data),
           ["https://jsonfeed.org/version/1", "https://jsonfeed.org/version/1.1"].contains(feed.version) {
            let dates = FeedDates()
            return FeedPage(
                title: clean(feed.title),
                entries: feed.items.compactMap { item in
                    guard let articleURL = FeedClient.webURL(item.url, relativeTo: url)
                        ?? FeedClient.webURL(item.external_url, relativeTo: url) else { return nil }
                    return FeedEntry(
                        id: clean(item.id) ?? articleURL.absoluteString, url: articleURL,
                        title: clean(item.title) ?? articleURL.absoluteString,
                        date: dates.parse(item.date_published) ?? dates.parse(item.date_modified)
                    )
                },
                next: FeedClient.webURL(feed.next_url, relativeTo: url)
            )
        }

        // Reject document type declarations before parsing. Removing NULs also detects the
        // ASCII markup in UTF-16 and UTF-32 feeds, without decoding the whole feed as text.
        let markup = Data(data.filter { $0 != 0 })
        guard markup.range(of: Data("<!DOCTYPE".utf8)) == nil else { throw FeedClient.Failure.unsupportedFeed }
        let parser = XMLParser(data: data)
        let delegate = XMLFeed(base: url)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = delegate
        let parsed = parser.parse()
        try Task.checkCancellation()
        guard parsed, delegate.hasFeed else { throw FeedClient.Failure.unsupportedFeed }
        return delegate.page
    }

    static func clean(_ value: String?) -> String? {
        guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}

private final class XMLFeed: NSObject, XMLParserDelegate {
    private static let atom = "http://www.w3.org/2005/Atom"
    private static let dc = "http://purl.org/dc/elements/1.1/"

    enum Format { case rss, atom }

    private struct Element {
        let name: String
        let namespace: String
        let base: URL
    }

    private struct Item {
        var id: String?
        var url: URL?
        var permalink: URL?
        var title: String?
        var published: Date?
        var updated: Date?
    }

    private struct TextField {
        let depth: Int
        let isPermalink: Bool
        var text = ""
    }

    private let base: URL
    private let dates = FeedDates()
    private var stack: [Element] = []
    private var item: Item?
    private var field: TextField?
    private var format: Format?
    private(set) var hasFeed = false
    private(set) var page = FeedPage()

    init(base: URL) { self.base = base }

    private var metadataDepth: Int { format == .rss ? 2 : 1 }
    private var atMetadata: Bool {
        stack.count == metadataDepth + 1 && (format == .atom || (stack[1].name == "channel" && stack[1].namespace.isEmpty))
    }

    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
        attributes: [String: String]
    ) {
        guard stack.count < 64, !Task.isCancelled else {
            parser.abortParsing()
            return
        }

        let namespace = namespaceURI ?? ""
        let inheritedBase = stack.last?.base ?? base
        let elementBase = FeedClient.webURL(attributes["xml:base"], relativeTo: inheritedBase) ?? inheritedBase
        stack.append(Element(name: name, namespace: namespace, base: elementBase))

        if stack.count == 1 {
            switch (name, namespace) {
            case ("rss", ""): format = .rss
            case ("feed", Self.atom):
                format = .atom
                hasFeed = true
            default: parser.abortParsing()
            }
            return
        }
        if format == .rss, stack.count == 2, name == "channel", namespace.isEmpty { hasFeed = true }
        if atMetadata {
            if (format == .rss && name == "item" && namespace.isEmpty) ||
                (format == .atom && name == "entry" && namespace == Self.atom) {
                item = Item()
            } else if name == "link", namespace == Self.atom, attributes["rel"] == "next", page.next == nil {
                page.next = FeedClient.webURL(attributes["href"], relativeTo: elementBase)
            } else if name == "title", namespace == (format == .rss ? "" : Self.atom) {
                field = TextField(depth: stack.count, isPermalink: false)
            }
            return
        }
        guard item != nil, stack.count == metadataDepth + 2 else { return }

        switch (format, namespace, name) {
        case (.rss, "", "guid"):
            field = TextField(depth: stack.count, isPermalink: attributes["isPermaLink"]?.lowercased() != "false")
        case (.rss, "", "title"), (.rss, "", "link"), (.rss, "", "pubDate"), (.rss, Self.dc, "date"),
             (.atom, Self.atom, "id"), (.atom, Self.atom, "title"),
             (.atom, Self.atom, "published"), (.atom, Self.atom, "updated"):
            field = TextField(depth: stack.count, isPermalink: false)
        case (.atom, Self.atom, "link"):
            guard (attributes["rel"] ?? "alternate") == "alternate", item?.url == nil else { return }
            item?.url = FeedClient.webURL(attributes["href"], relativeTo: elementBase)
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        field?.text.append(string)
    }

    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        if let text = String(data: data, encoding: .utf8) { field?.text.append(text) }
    }

    func parser(
        _ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?
    ) {
        defer { _ = stack.popLast() }
        if let field, field.depth == stack.count, let element = stack.last {
            self.field = nil
            if let text = FeedParser.clean(field.text) {
                if atMetadata {
                    page.title = text
                } else {
                    switch (name, element.namespace) {
                    case ("guid", ""):
                        item?.id = text
                        if field.isPermalink { item?.permalink = FeedClient.webURL(text) }
                    case ("id", Self.atom): item?.id = text
                    case ("title", _): item?.title = text
                    case ("link", ""): item?.url = FeedClient.webURL(text, relativeTo: element.base)
                    case ("pubDate", ""), ("published", Self.atom): item?.published = dates.parse(text)
                    case ("date", Self.dc), ("updated", Self.atom): item?.updated = dates.parse(text)
                    default: break
                    }
                }
            }
        }
        if atMetadata, let item {
            self.item = nil
            if let url = item.url ?? item.permalink {
                page.entries.append(FeedEntry(
                    id: item.id ?? url.absoluteString, url: url, title: item.title ?? url.absoluteString,
                    date: item.published ?? item.updated
                ))
            }
        }
    }
}

private struct FeedDates {
    private let iso = ISO8601DateFormatter()
    private let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private let rssFormatters: [DateFormatter] = [
        "EEE, d MMM yyyy HH:mm:ss z", "EEE, d MMM yyyy HH:mm z",
        "d MMM yyyy HH:mm:ss z", "d MMM yyyy HH:mm z",
        "EEE, d MMM yy HH:mm:ss z", "EEE, d MMM yy HH:mm z",
        "d MMM yy HH:mm:ss z", "d MMM yy HH:mm z",
        "yyyy-MM-dd",
    ].map { pattern in
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = pattern
        return formatter
    }

    func parse(_ value: String?) -> Date? {
        guard let value = FeedParser.clean(value) else { return nil }
        return fractional.date(from: value) ?? iso.date(from: value)
            ?? rssFormatters.lazy.compactMap { $0.date(from: value) }.first
    }
}
