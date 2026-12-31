import Foundation
import CryptoKit

struct Subscription: Identifiable, Codable, Hashable, Sendable {
    enum Kind: String, Codable, CaseIterable, Hashable { case gmail, feed }
    let id: UUID
    let kind: Kind
    var source: String
    var feedTitle: String?
    var lastFetched: Date?

    init(id: UUID = UUID(), kind: Kind, source: String) {
        self.id = id
        self.kind = kind
        self.source = source.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func migrated(_ label: String) -> Self {
        Self(id: UUID(uuidString: "B515D495-135B-487C-B818-A88A848547ED")!, kind: .gmail, source: label)
    }

    var title: String {
        if kind == .gmail { return source }
        return feedTitle ?? URL(string: source)?.host() ?? "Feed"
    }

    var key: String {
        kind.rawValue + "|" + (kind == .gmail ? source.lowercased() : source)
    }

    var valid: Bool {
        guard !source.isEmpty, !source.contains(where: \.isNewline) else { return false }
        return kind == .gmail ? source.utf8.count <= 255 : LinkInput.parse(source) != nil
    }

    func receipt(for entry: FeedEntry) -> Data {
        Data(SHA256.hash(data: Data((source + "\u{0}" + entry.id).utf8)))
    }
}

enum SubscriptionError: LocalizedError {
    case duplicate, invalidURL, removed
    var errorDescription: String? {
        switch self {
        case .duplicate: "You already subscribe to this source."
        case .invalidURL: "Enter an HTTP or HTTPS feed URL without a username or password."
        case .removed: "This subscription has changed. Refresh it to try again."
        }
    }
}
