import Foundation

enum ReadingPriority: Int, Codable, CaseIterable, Hashable {
    case p1 = 1, p2, p3, p4, p5
}

enum LibrarySort: String, Codable, CaseIterable, Hashable {
    case recency, priority, title, source
}

enum LibrarySection: String {
    case inbox, saved, archive
}

struct NewsletterRule: Codable, Equatable, Identifiable {
    enum Kind: String, Codable, CaseIterable, Hashable {
        case sender, address, prefix, exact
    }

    var id: UUID
    var kind: Kind
    var pattern: String
    var priority: ReadingPriority

    init(id: UUID = UUID(), kind: Kind, pattern: String, priority: ReadingPriority) {
        self.id = id
        self.kind = kind
        self.pattern = pattern
        self.priority = priority
    }

    var normalizedPattern: String { Self.normalize(pattern) }

    var specificity: (Int, Int) {
        switch kind {
        case .exact: (3, 0)
        case .prefix: (2, normalizedPattern.count)
        case .address: (1, 0)
        case .sender: (0, 0)
        }
    }

    func matches(_ article: LibraryArticle) -> Bool {
        guard article.newsletterID != nil else { return false }
        let pattern = normalizedPattern
        guard !pattern.isEmpty else { return false }
        switch kind {
        case .sender:
            return article.readingMetadata?.sourceName.map(Self.normalize) == pattern
        case .address:
            return article.readingMetadata?.senderAddress.map(Self.normalize) == pattern
        case .prefix:
            return Self.normalize(article.title).hasPrefix(pattern)
        case .exact:
            return Self.normalize(article.title) == pattern
        }
    }

    static func suggestedPrefix(for title: String) -> String? {
        guard let colon = title.firstIndex(of: ":"),
              title[..<colon].contains(where: { !$0.isWhitespace }),
              title[title.index(after: colon)...].contains(where: { !$0.isWhitespace }) else { return nil }
        return title[...colon].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalize(_ value: String) -> String {
        value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }
}
