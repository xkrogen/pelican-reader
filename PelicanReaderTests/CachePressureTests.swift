import XCTest
@testable import PelicanReader

@MainActor
final class CachePressureTests: XCTestCase {
    private func library() throws -> LibraryStore {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return try LibraryStore(metadataDirectory: root.appending(path: "metadata"),
                                snapshotDirectory: root.appending(path: "cache"))
    }

    private func snapshot(_ title: String, daysOld: Int, mediaBytes: Int = 4_000, textBytes: Int = 0) -> PageSnapshot {
        let image = "<img src=\"data:image/png;base64,\(String(repeating: "A", count: mediaBytes))\">"
        let text = String(repeating: "a", count: textBytes)
        let markup = "<p>Keep the article text.\(text)</p>" + (mediaBytes > 0 ? image : "")
        return PageSnapshot(data: Data(markup.utf8), originalURL: URL(string: "https://example.test")!,
                            title: title, format: .html,
                            readingMetadata: .init(publishedAt: nil, text: nil,
                                                   receivedAt: Date.now.addingTimeInterval(Double(-daysOld) * 86_400)))
    }

    private func add(_ snapshot: PageSnapshot, to store: LibraryStore, archived: Bool = false) throws -> UUID {
        try store.saveNewsletter(sourceID: snapshot.title, snapshot: snapshot)
        let id = try XCTUnwrap(store.articles.first(where: { $0.newsletterID == snapshot.title })?.id)
        if archived { try store.toggleArchive(id) }
        return id
    }

    func testSoftLimitOnlyStripsOlderArchivedMediaAndProtectsReopen() async throws {
        let store = try library()
        let reopened = try add(snapshot("Reopened", daysOld: 40), to: store, archived: true)
        let oldest = try add(snapshot("Oldest", daysOld: 30), to: store, archived: true)
        let newer = try add(snapshot("Newer", daysOld: 12), to: store, archived: true)
        let active = try add(snapshot("Active", daysOld: 55), to: store)
        try store.markOpened(reopened)
        try store.setSoftLimit(store.cacheUsageBytes - 1_000)

        let timeout = Date.now.addingTimeInterval(3)
        while store.cacheUsageBytes > store.softLimitBytes, Date.now < timeout {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertLessThanOrEqual(store.cacheUsageBytes, store.softLimitBytes)
        let trimmed = try XCTUnwrap(store.readSnapshot(for: oldest))
        XCTAssertEqual(trimmed.mediaRemoved, true)
        XCTAssertTrue(String(decoding: trimmed.data, as: UTF8.self).contains("Keep the article text."))
        for id in [reopened, newer, active] {
            XCTAssertNil(try XCTUnwrap(store.readSnapshot(for: id)).mediaRemoved)
        }
    }

    func testHardLimitPreservesTextBeforeDroppingCopies() throws {
        let store = try library()
        let old = try add(snapshot("Active old", daysOld: 40), to: store)
        let archived = try add(snapshot("Archived new", daysOld: 3), to: store, archived: true)
        let before = store.cacheUsageBytes
        try store.setCacheLimit(before - 1_000)
        XCTAssertEqual(try store.readSnapshot(for: archived)?.mediaRemoved, true)
        XCTAssertNil(try XCTUnwrap(store.readSnapshot(for: old)).mediaRemoved)
        try store.setCacheLimit(before - 5_000)
        XCTAssertEqual(try store.readSnapshot(for: old)?.mediaRemoved, true)
        XCTAssertTrue(store.isCached(archived))
        XCTAssertLessThanOrEqual(store.cacheUsageBytes, store.cacheLimitBytes)
        try store.setCacheLimit(1)
        XCTAssertFalse(store.isCached(old))
        XCTAssertFalse(store.isCached(archived))
        XCTAssertEqual(store.articles.count, 2)
    }

    func testOversizeIncomingSnapshotCanFitWithoutMedia() throws {
        let store = try library()
        try store.setCacheLimit(1_000)
        let id = try add(snapshot("Oversize", daysOld: 0), to: store)
        let trimmed = try XCTUnwrap(store.readSnapshot(for: id))
        XCTAssertEqual(trimmed.mediaRemoved, true)
        XCTAssertTrue(String(decoding: trimmed.data, as: UTF8.self).contains("Keep the article text."))
    }

    func testFailedReplacementKeepsOtherCopiesIntact() throws {
        let store = try library()
        let active = snapshot("Active text", daysOld: 20, mediaBytes: 0, textBytes: 6_000)
        let media = snapshot("Archived media", daysOld: 25, mediaBytes: 3_000)
        let original = snapshot("Replacement target", daysOld: 15, mediaBytes: 0)
        let activeID = try add(active, to: store)
        let mediaID = try add(media, to: store, archived: true)
        let targetID = try add(original, to: store, archived: true)
        let usage = store.cacheUsageBytes
        try store.setCacheLimit(usage)
        let revision = store.snapshotRevision
        let replacement = snapshot("Replacement", daysOld: 15, mediaBytes: 0, textBytes: 8_000)

        XCTAssertThrowsError(try store.store(replacement, for: targetID, replacing: true)) { error in
            guard case LibraryError.replacementDoesNotFit = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertEqual(try store.readSnapshot(for: activeID), active)
        XCTAssertEqual(try store.readSnapshot(for: mediaID), media)
        XCTAssertEqual(try store.readSnapshot(for: targetID), original)
        XCTAssertEqual(store.cacheUsageBytes, usage)
        XCTAssertEqual(store.snapshotRevision, revision)
    }

    func testReplacementCanFitAfterReducingOtherCopies() throws {
        let store = try library()
        let activeID = try add(snapshot("Active media", daysOld: 20), to: store)
        let original = snapshot("Replacement target", daysOld: 15, mediaBytes: 0)
        let targetID = try add(original, to: store, archived: true)
        try store.setCacheLimit(store.cacheUsageBytes)
        let replacement = snapshot("Replacement", daysOld: 15, mediaBytes: 0, textBytes: 3_000)

        try store.store(replacement, for: targetID, replacing: true)
        XCTAssertEqual(try store.readSnapshot(for: activeID)?.mediaRemoved, true)
        XCTAssertEqual(try store.readSnapshot(for: targetID), replacement)
        XCTAssertLessThanOrEqual(store.cacheUsageBytes, store.cacheLimitBytes)
    }

    func testSoftLimitDefaultsAndRecoversAfterLowerHardLimitIsRaised() throws {
        let store = try library()
        XCTAssertEqual(store.cacheLimitBytes, 1_000_000_000)
        XCTAssertEqual(store.softLimitBytes, 250_000_000)
        try store.setSoftLimit(320_000_000)
        try store.setCacheLimit(100_000_000)
        XCTAssertEqual(store.softLimitBytes, 100_000_000)
        let restored = try library()
        try restored.restoreBackup(store.exportBackup())
        XCTAssertEqual(restored.softLimitBytes, 100_000_000)
        try restored.setCacheLimit(1_000_000_000)
        XCTAssertEqual(restored.softLimitBytes, 320_000_000)
    }
}
