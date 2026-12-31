import XCTest
@testable import PelicanReader

@MainActor
final class CacheCleanupTests: XCTestCase {
    private func library() throws -> LibraryStore {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return try LibraryStore(metadataDirectory: root.appending(path: "metadata"), snapshotDirectory: root.appending(path: "cache"))
    }

    @discardableResult
    private func add(_ store: LibraryStore, days: Int, name: String = "Issue") throws -> UUID {
        let markup = "<p>Keep this text</p><img src=\"data:image/png;base64,\(String(repeating: "A", count: 4000))\">"
        let date = Calendar.current.date(byAdding: .day, value: -days, to: Date())!
        let snapshot = PageSnapshot(data: Data(markup.utf8), originalURL: URL(string: "https://example.test")!,
                                    title: name, format: .html,
                                    readingMetadata: .init(publishedAt: nil, text: nil, receivedAt: date))
        try store.saveNewsletter(sourceID: name, snapshot: snapshot)
        return try XCTUnwrap(store.articles.first(where: { $0.newsletterID == name })?.id)
    }

    func testPreviewAndCleanupPreserveStateAndText() async throws {
        let store = try library()
        let old = try add(store, days: 21)
        try store.toggleFavorite(old)
        try store.setReadingProgress(0.5, for: old)
        try store.toggleArchive(old)
        let recent = try add(store, days: 8, name: "Recent")
        let before = store.cacheUsageBytes
        let articles = store.articles
        let plan = await store.cleanupPlan()
        XCTAssertEqual(plan.targets(olderThan: 7, mediaOnly: true).count, 2)
        let targets = plan.targets(olderThan: 14, mediaOnly: true)
        XCTAssertEqual(targets.map(\.id), [old])
        XCTAssertEqual(store.cacheUsageBytes, before)
        let freed = try await store.applyCleanup(targets) { XCTAssertEqual($0.id, old) }
        XCTAssertGreaterThan(freed, 0)
        XCTAssertEqual(freed, before - store.cacheUsageBytes)
        XCTAssertEqual(freed, targets.first?.bytes)
        let saved = try XCTUnwrap(store.readSnapshot(for: old))
        XCTAssertTrue(String(decoding: saved.data, as: UTF8.self).contains("Keep this text"))
        XCTAssertEqual(saved.mediaRemoved, true)
        XCTAssertNil(try store.readSnapshot(for: recent)?.mediaRemoved)
        let updated = await store.cleanupPlan()
        XCTAssertTrue(updated.targets(olderThan: 14, mediaOnly: true).isEmpty)
        let all = updated.targets(olderThan: 0, mediaOnly: false)
        let cleared = try await store.applyCleanup(all) { _ in }
        XCTAssertEqual(cleared, before - freed)
        XCTAssertEqual(store.cacheUsageBytes, 0)
        XCTAssertEqual(store.articles, articles.map { item in
            var copy = item
            copy.downloadOnDemand = true
            return copy
        })
        XCTAssertFalse(store.shouldImportNewsletter("Recent"))
        try store.store(saved, for: recent)
        XCTAssertNil(store.articles.first(where: { $0.id == recent })?.downloadOnDemand)
    }

    func testClearingWebCopySurvivesRefreshUntilExplicitFetch() async throws {
        let store = try library()
        let url = URL(string: "https://example.org/feature")!
        let id = try store.saveLink(url)
        try store.store(.init(data: Data("story".utf8), originalURL: url, title: "Feature", format: .html), for: id)
        let plan = await store.cleanupPlan()
        _ = try await store.applyCleanup(plan.targets(olderThan: 0, mediaOnly: false)) { _ in }
        let queue = CaptureQueue(networkAvailable: false)
        queue.enqueueInbox(in: store)
        XCTAssertNil(queue.states[id])
        queue.enqueue(try XCTUnwrap(store.articles.first), in: store)
        XCTAssertEqual(queue.states[id], .waitingForConnection)
    }

    func testNewlyViewedAndReplacedCopiesAreProtected() async throws {
        let store = try library()
        let id = try add(store, days: 40)
        let preview = await store.cleanupPlan()
        let old = preview.targets(olderThan: 30, mediaOnly: false)
        XCTAssertEqual(old.count, 1)
        try store.markOpened(id)
        let amount = try await store.applyCleanup(old) { _ in XCTFail() }
        XCTAssertEqual(amount, 0)
        let next = await store.cleanupPlan()
        XCTAssertTrue(next.targets(olderThan: 7, mediaOnly: false).isEmpty)
        let original = try XCTUnwrap(store.readSnapshot(for: id))
        try store.store(original, for: id, replacing: true)
        let stale = try await store.applyCleanup(next.targets(olderThan: 0, mediaOnly: true)) { _ in XCTFail() }
        XCTAssertEqual(stale, 0)
        XCTAssertEqual(try store.readSnapshot(for: id), original)
    }
}
