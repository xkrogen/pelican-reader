import Foundation
import XCTest
@testable import PelicanReader

final class LibraryPrioritiesTests: XCTestCase {
    @MainActor
    func testRulesApplyToExistingAndFutureNewslettersBySpecificity() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let first = try saveNewsletter("first", title: "Morning Notes: First edition", to: store)
        XCTAssertEqual(store.priority(for: first), .p3)

        let sender = NewsletterRule(kind: .sender, pattern: "Example  News", priority: .p5)
        try store.saveRule(sender)
        XCTAssertEqual(store.priority(for: first), .p5)
        let later = try saveNewsletter("later", title: "MORNING NOTES: Second edition", to: store)
        XCTAssertEqual(store.priority(for: later), .p5)

        let address = NewsletterRule(kind: .address, pattern: "EDITIONS@example.test", priority: .p4)
        let broad = NewsletterRule(kind: .prefix, pattern: "Morning", priority: .p2)
        let specific = NewsletterRule(kind: .prefix, pattern: "morning notes:", priority: .p1)
        let exact = NewsletterRule(kind: .exact, pattern: " Morning Notes: FIRST EDITION ", priority: .p4)
        for rule in [exact, specific, broad, address] { try store.saveRule(rule) }
        XCTAssertEqual(store.matchingRule(for: first)?.id, exact.id)
        XCTAssertEqual(store.priority(for: first), .p4)
        XCTAssertEqual(store.matchingRule(for: later)?.id, specific.id)
        XCTAssertEqual(store.priority(for: later), .p1)

        try store.setPriority(.p3, for: later.id)
        let overridden = try XCTUnwrap(store.articles.first { $0.id == later.id })
        XCTAssertEqual(overridden.priorityOverride, .p3)
        XCTAssertEqual(store.priority(for: overridden), .p3)
        try store.setPriority(nil, for: later.id)
        let automatic = try XCTUnwrap(store.articles.first { $0.id == later.id })
        XCTAssertNil(automatic.priorityOverride)
        XCTAssertEqual(store.priority(for: automatic), .p1)

        let removals: [(NewsletterRule, ReadingPriority)] = [
            (exact, .p1), (specific, .p2), (broad, .p4), (address, .p5), (sender, .p3)
        ]
        for (rule, priority) in removals {
            try store.deleteRule(rule.id)
            XCTAssertEqual(store.priority(for: first), priority)
        }
        XCTAssertNil(store.matchingRule(for: first))
    }

    @MainActor
    func testRuleMatchingUsesNewsletterMetadataAndSuggestsAColonPrefix() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let title = "Morning Notes: First edition"
        let newsletter = try saveNewsletter("legacy", title: title, address: nil, to: store)
        let sender = NewsletterRule(kind: .sender, pattern: "EXAMPLE NEWS", priority: .p4)
        let address = NewsletterRule(kind: .address, pattern: "editions@example.test", priority: .p2)
        try store.saveRule(address)
        try store.saveRule(sender)
        XCTAssertEqual(store.matchingRule(for: newsletter)?.id, sender.id)

        let url = try XCTUnwrap(URL(string: "https://example.test/link"))
        let id = try store.saveLink(url)
        try store.store(PageSnapshot(data: Data("article".utf8), originalURL: url, title: title, format: .html,
                                     readingMetadata: .init(publishedAt: nil, text: nil, sourceName: "Example News")), for: id)
        try store.saveRule(NewsletterRule(kind: .exact, pattern: title, priority: .p1))
        let link = try XCTUnwrap(store.articles.first { $0.id == id })
        XCTAssertNil(store.matchingRule(for: link))
        XCTAssertEqual(store.priority(for: link), .p3)

        XCTAssertEqual(NewsletterRule.suggestedPrefix(for: "  Morning Notes: First: edition  "), "Morning Notes:")
        XCTAssertNil(NewsletterRule.suggestedPrefix(for: "Morning Notes"))
        XCTAssertNil(NewsletterRule.suggestedPrefix(for: "Morning Notes: "))
        XCTAssertNil(NewsletterRule.suggestedPrefix(for: " : First edition"))
    }

    @MainActor
    func testSaveRuleRejectsBlankOrDuplicateMatchesAndCanReplaceARule() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let first = NewsletterRule(kind: .sender, pattern: "Example News", priority: .p4)
        try store.saveRule(first)

        XCTAssertThrowsError(try store.saveRule(.init(kind: .sender, pattern: "\n EXAMPLE   NEWS \t", priority: .p1))) {
            XCTAssertEqual($0.localizedDescription, LibraryError.duplicatePriorityRule.localizedDescription)
        }
        XCTAssertThrowsError(try store.saveRule(.init(kind: .prefix, pattern: " \n\t ", priority: .p1))) {
            XCTAssertEqual($0.localizedDescription, LibraryError.emptyPriorityRulePattern.localizedDescription)
        }
        XCTAssertEqual(store.priorityRules, [first])

        let replacement = NewsletterRule(id: first.id, kind: .sender, pattern: " Example News  ", priority: .p2)
        let otherKind = NewsletterRule(kind: .exact, pattern: first.pattern, priority: .p5)
        try store.saveRule(replacement)
        try store.saveRule(otherKind)
        XCTAssertEqual(store.priorityRules.map(\.id), [first.id, otherKind.id])
        XCTAssertEqual(store.priorityRules.first?.pattern, first.pattern)
        XCTAssertEqual(store.priorityRules.first?.priority, .p2)
    }

    @MainActor
    func testSortUsesDisplayedValuesAndBreaksTiesByRecency() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let url = try XCTUnwrap(URL(string: "https://example.test/link"))
        let link = try store.saveLink(url)
        try store.store(PageSnapshot(data: Data("article".utf8), originalURL: url, title: "Omega - Alpha", format: .html,
                                     readingMetadata: .init(publishedAt: nil, text: nil, sourceName: "Omega")), for: link)
        let newest = try saveNewsletter("newest", title: "Zulu", sender: "Beta", received: 300, to: store)
        let newer = try saveNewsletter("newer", title: "Beta", sender: "Alpha", received: 200, to: store)
        let oldest = try saveNewsletter("oldest", title: "Beta", sender: "Alpha", received: 100, to: store)
        try store.saveRule(.init(kind: .exact, pattern: "Beta", priority: .p1))
        try store.setPriority(.p5, for: newest.id)
        let entries = store.articles

        XCTAssertEqual(store.sorted(entries, by: .recency).map(\.id), [link, newest.id, newer.id, oldest.id])
        XCTAssertEqual(store.sorted(entries, by: .priority).map(\.id), [newer.id, oldest.id, link, newest.id])
        XCTAssertEqual(store.sorted(entries, by: .title).map(\.id), [link, newer.id, oldest.id, newest.id])
        XCTAssertEqual(store.sorted(entries, by: .source).map(\.id), [newer.id, oldest.id, newest.id, link])
    }

    @MainActor
    func testPrioritiesRulesAndSectionSortsSurviveReopeningAndBackupRestore() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceRoot = root.appending(path: "source")
        let original = try makeStore(at: sourceRoot)
        let orders: [(LibrarySection, LibrarySort)] = [(.inbox, .priority), (.saved, .title), (.archive, .source)]
        for (section, _) in orders { XCTAssertEqual(original.sortOrder(for: section), .recency) }
        let article = try saveNewsletter("issue", title: "Field notes", to: original)
        let rule = NewsletterRule(kind: .address, pattern: "editions@example.test", priority: .p4)
        try original.saveRule(rule)
        try original.setPriority(.p3, for: article.id)
        for (section, sort) in orders { try original.setSortOrder(sort, for: section) }

        let reopened = try makeStore(at: sourceRoot)
        let restored = try makeStore(at: root.appending(path: "restored"))
        try restored.restoreBackup(reopened.exportBackup())
        for store in [reopened, restored] {
            let item = try XCTUnwrap(store.articles.first)
            XCTAssertEqual(item.id, article.id)
            XCTAssertEqual(item.priorityOverride, .p3)
            XCTAssertEqual(store.priority(for: item), .p3)
            XCTAssertEqual(store.priorityRules, [rule])
            XCTAssertEqual(store.matchingRule(for: item), rule)
            for (section, sort) in orders { XCTAssertEqual(store.sortOrder(for: section), sort) }
        }
    }

    private func makeRoot() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "LibraryPriorities-\(UUID())")
    }

    @MainActor
    private func makeStore(at root: URL) throws -> LibraryStore {
        try LibraryStore(metadataDirectory: root.appending(path: "metadata"), snapshotDirectory: root.appending(path: "snapshots"))
    }

    @MainActor
    private func saveNewsletter(_ id: String, title: String, sender: String = "Example News",
                                address: String? = "editions@example.test", received: TimeInterval = 100,
                                to store: LibraryStore) throws -> LibraryArticle {
        let url = try XCTUnwrap(URL(string: "https://example.test/news/\(id)"))
        let metadata = PageReadingMetadata(publishedAt: nil, text: nil, sourceName: sender,
                                           receivedAt: Date(timeIntervalSince1970: received), senderAddress: address)
        let snapshot = PageSnapshot(data: Data("newsletter".utf8), originalURL: url, title: title, format: .html,
                                    readingMetadata: metadata)
        try store.saveNewsletter(sourceID: id, snapshot: snapshot)
        return try XCTUnwrap(store.articles.first { $0.newsletterID == id })
    }
}
