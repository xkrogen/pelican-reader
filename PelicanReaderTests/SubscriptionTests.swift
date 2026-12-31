import XCTest
@testable import PelicanReader

@MainActor
final class SubscriptionTests: XCTestCase {
    private func library() throws -> LibraryStore {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return try LibraryStore(metadataDirectory: root.appending(path: "meta"), snapshotDirectory: root.appending(path: "cache"))
    }

    func testLegacyLabelMigrationMultipleSourcesAndRemoval() throws {
        let store = try library()
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: store.exportBackup()) as? [String: Any])
        legacy["newsletterLabel"] = "My News"
        legacy.removeValue(forKey: "subscriptions")
        try store.restoreBackup(JSONSerialization.data(withJSONObject: legacy))
        XCTAssertEqual(store.subscriptions.map(\.source), ["My News"])
        let second = Subscription(kind: .gmail, source: "Reading")
        try store.saveSubscription(second)
        XCTAssertThrowsError(try store.saveSubscription(.init(kind: .gmail, source: " reading ")))
        XCTAssertThrowsError(try store.saveSubscription(.init(kind: .feed, source: "file:///news")))
        let restored = try library()
        try restored.restoreBackup(store.exportBackup())
        XCTAssertEqual(restored.subscriptions, store.subscriptions)
        for source in restored.subscriptions { try restored.removeSubscription(source.id) }
        XCTAssertTrue(restored.subscriptions.isEmpty)
    }

    func testFeedImportRetainsIdentityAndReceiptsAfterRemoval() throws {
        let store = try library()
        let source = Subscription(kind: .feed, source: "https://example.org/feed")
        try store.saveSubscription(source)
        let url = URL(string: "https://example.org/story")!
        let date = Date(timeIntervalSince1970: 120000)
        let result = FeedResult(title: "News", entries: [FeedEntry(id: "entry", url: url, title: "Daily: Story", date: date)])
        XCTAssertEqual(try store.importFeed(result, from: source), 1)
        let row = try XCTUnwrap(store.articles.first)
        XCTAssertFalse(row.isSaved)
        XCTAssertEqual(row.displayDate, date)
        try store.store(.init(data: Data("story".utf8), originalURL: url, title: "Other", format: .html), for: row.id)
        XCTAssertEqual(store.articles.first?.displaySource, "News")
        XCTAssertEqual(store.articles.first?.title, "Daily: Story")
        XCTAssertEqual(try store.saveLink(url), row.id)
        XCTAssertEqual(store.articles.count, 1)
        let shared = try library()
        try shared.restoreBackup(store.exportBackup())
        let other = URL(string: "https://example.org/other")!
        let batch = FeedResult(title: "News", entries: [FeedEntry(id: "other", url: other, title: "Other", date: date)])
        XCTAssertEqual(try shared.importFeed(batch, from: source), 1)
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let inbox = SharedInbox(directory: directory)
        try inbox.enqueue(QueuedLink(url: other))
        try shared.drain(inbox)
        XCTAssertEqual(shared.articles.count, 2)
        XCTAssertTrue(try XCTUnwrap(shared.articles.first(where: { $0.requestedURL == other })).isSaved)
        XCTAssertTrue(try XCTUnwrap(store.articles.first).isSaved)
        XCTAssertEqual(try store.importFeed(result, from: source), 0)
        try store.removeSubscription(source.id)
        XCTAssertThrowsError(try store.importFeed(result, from: source))
        XCTAssertTrue(store.isCached(row.id))
        try store.delete(row.id)
        let restored = try library()
        try restored.restoreBackup(store.exportBackup())
        try restored.saveSubscription(source)
        XCTAssertEqual(try restored.importFeed(result, from: source), 0)
    }
}
