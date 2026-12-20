import Foundation
import XCTest
@testable import PelicanReader

final class LibraryRecoveryTests: XCTestCase {
    @MainActor
    func testVersionOneLibraryWithoutNewFieldsLoadsDefaults() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try XCTUnwrap(URL(string: "https://example.test/legacy"))
        let id = UUID()
        let addedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let oldDocument: [String: Any] = [
            "version": 1,
            "articles": [[
                "id": id.uuidString,
                "requestedURL": url.absoluteString,
                "title": "Legacy article",
                "addedAt": addedAt.timeIntervalSinceReferenceDate,
                "isRead": false,
                "isArchived": false
            ]],
            "importedNewsletterIDs": [],
            "acceptedShareIDs": [],
            "cacheLimitBytes": 1_000_000
        ]
        let metadata = root.appending(path: "metadata", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: oldDocument).write(to: metadata.appending(path: "Library.json"))

        let store = try makeStore(at: root)
        XCTAssertEqual(store.articles.map(\.id), [id])
        XCTAssertTrue(store.publisherLogins.isEmpty)
        XCTAssertEqual(store.newsletterLabel, "newsletters")
    }

    @MainActor
    func testBackupPreservesLabelPublishersAndReceiptsButExcludesSnapshots() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try makeStore(at: root.appending(path: "source"))
        try source.setNewsletterLabel("My News")
        let login = try XCTUnwrap(PublisherLogin(input: "www.example.test/path"))
        try source.rememberPublisher(login)
        let share = QueuedLink(url: try XCTUnwrap(URL(string: "https://example.test/shared")))
        let inbox = SharedInbox(directory: root.appending(path: "inbox"))
        try inbox.enqueue(share)
        try source.drain(inbox)
        let article = try XCTUnwrap(source.articles.first)
        let snapshot = PageSnapshot(data: Data("private cached bytes".utf8), originalURL: article.requestedURL,
                                   title: "Cached", format: .html)
        try source.store(snapshot, for: article.id)
        let backup = try source.exportBackup()
        let text = try XCTUnwrap(String(data: backup, encoding: .utf8))
        XCTAssertFalse(text.contains("private cached bytes"))

        let target = try makeStore(at: root.appending(path: "target"))
        try target.restoreBackup(backup)
        XCTAssertEqual(target.newsletterLabel, "My News")
        XCTAssertEqual(target.publisherLogins.map(\.id), ["example.test"])
        XCTAssertFalse(target.isCached(article.id))
        try target.drain(inbox)
        XCTAssertEqual(target.articles.count, 1, "The accepted share receipt must prevent duplicate import.")
        try target.delete(article.id)
        try inbox.enqueue(share)
        try target.drain(inbox)
        XCTAssertTrue(target.articles.isEmpty, "The receipt remains after deleting the article.")
    }

    @MainActor
    func testFutureOrInvalidBackupDoesNotLoseLiveState() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let target = try makeStore(at: root)
        let keptID = try target.saveLink(XCTUnwrap(URL(string: "https://example.test/live")))
        let future = try JSONSerialization.data(withJSONObject: ["version": 99])
        XCTAssertThrowsError(try target.restoreBackup(future))
        XCTAssertThrowsError(try target.restoreBackup(Data("{ broken".utf8)))
        XCTAssertEqual(target.articles.map(\.id), [keptID])
    }

    @MainActor
    func testCorruptCachedSnapshotIsRemovedWithoutRemovingMetadata() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let id = try store.saveLink(XCTUnwrap(URL(string: "https://example.test/corrupt")))
        let snapshotURL = root.appending(path: "snapshots").appending(path: id.uuidString).appendingPathExtension("snapshot")
        try Data("bad property list".utf8).write(to: snapshotURL)
        try store.refreshCacheIndex()
        XCTAssertTrue(store.isCached(id))
        XCTAssertNil(try store.readSnapshot(for: id))
        XCTAssertFalse(store.isCached(id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: snapshotURL.path))
        XCTAssertEqual(store.articles.map(\.id), [id])
    }

    @MainActor
    func testSecondStoreDoesNotReplaceExistingCachedCopy() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let id = try store.saveLink(XCTUnwrap(URL(string: "https://example.test/copy")))
        let first = PageSnapshot(data: Data("first".utf8), originalURL: try XCTUnwrap(URL(string: "https://example.test/first")),
                                 title: "First", format: .html)
        let second = PageSnapshot(data: Data("second".utf8), originalURL: try XCTUnwrap(URL(string: "https://example.test/second")),
                                  title: "Second", format: .html)
        try store.store(first, for: id)
        try store.store(second, for: id)
        XCTAssertEqual(try store.readSnapshot(for: id), first)
        XCTAssertEqual(store.articles.first?.title, "First")
    }

    @MainActor
    func testNewsletterRehydrationOnlyForEligibleInboxItems() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let url = try XCTUnwrap(URL(string: "https://example.test/news"))
        let snapshot = PageSnapshot(data: Data("copy".utf8), originalURL: url, title: "News", format: .html)
        try store.saveNewsletter(sourceID: "message-inbox", snapshot: snapshot)
        let inboxItem = try XCTUnwrap(store.articles.first)
        try store.clearSnapshot(inboxItem.id)
        XCTAssertTrue(store.shouldImportNewsletter("message-inbox"))
        XCTAssertFalse(store.shouldImportNewsletter("message-inbox", excluding: [inboxItem.id]))

        try store.toggleArchive(inboxItem.id)
        XCTAssertFalse(store.shouldImportNewsletter("message-inbox"), "Archived items are never rehydrated.")
        try store.toggleArchive(inboxItem.id)
        try store.delete(inboxItem.id)
        XCTAssertFalse(store.shouldImportNewsletter("message-inbox"), "Deleted messages remain in the import receipt set.")
    }

    @MainActor
    func testReopenReconcilesOrphanedSnapshotFiles() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let id = try store.saveLink(XCTUnwrap(URL(string: "https://example.test/orphan")))
        let snapshot = PageSnapshot(data: Data("orphan".utf8), originalURL: try XCTUnwrap(URL(string: "https://example.test/orphan")),
                                   title: "Orphan", format: .html)
        let data = try PropertyListEncoder().encode(snapshot)
        let orphanID = UUID()
        try data.write(to: root.appending(path: "snapshots").appending(path: orphanID.uuidString).appendingPathExtension("snapshot"))
        let reopened = try makeStore(at: root)
        XCTAssertFalse(reopened.isCached(id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "snapshots").appending(path: orphanID.uuidString)
            .appendingPathExtension("snapshot").path))
    }

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "Pelican Recovery Tests \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @MainActor
    private func makeStore(at root: URL) throws -> LibraryStore {
        try LibraryStore(metadataDirectory: root.appending(path: "metadata", directoryHint: .isDirectory),
                         snapshotDirectory: root.appending(path: "snapshots", directoryHint: .isDirectory))
    }
}
