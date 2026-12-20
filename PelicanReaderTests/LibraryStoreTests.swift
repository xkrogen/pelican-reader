import XCTest
import UIKit
@testable import PelicanReader

final class LibraryStoreTests: XCTestCase {
    @MainActor
    func testSeparateInboxAndSavedPreserveReceiptDateAndDestinationAcrossRestore() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        XCTAssertFalse(store.splitInbox)
        try store.setSplitInbox(true)
        let url = try XCTUnwrap(URL(string: "https://www.nytimes.com/sample"))
        try store.saveLink(url)
        let link = try XCTUnwrap(store.articles.first)
        XCTAssertTrue(link.isSaved)
        XCTAssertEqual(link.displaySource, "The New York Times")
        XCTAssertEqual(link.displayDate, link.addedAt)
        let received = Date(timeIntervalSince1970: 1_700_000_000)
        let metadata = PageReadingMetadata(publishedAt: nil, text: "News", sourceName: "Morning Report", receivedAt: received)
        let copy = PageSnapshot(data: Data("text".utf8), originalURL: url, title: "News", format: .html, readingMetadata: metadata)
        try store.saveNewsletter(sourceID: "mail", snapshot: copy)
        let mail = try XCTUnwrap(store.articles.first)
        XCTAssertFalse(mail.isSaved)
        try store.moveToSaved(mail.id)
        try store.toggleArchive(mail.id)
        let restored = try makeStore(at: root.appending(path: "restored"))
        try restored.restoreBackup(store.exportBackup())
        XCTAssertTrue(restored.splitInbox)
        try restored.toggleArchive(mail.id)
        let saved = try XCTUnwrap(restored.articles.first)
        XCTAssertTrue(saved.isSaved)
        XCTAssertFalse(saved.isArchived)
        XCTAssertEqual(saved.displaySource, "Morning Report")
        XCTAssertEqual(saved.displayDate, received)
        XCTAssertFalse(restored.isCached(mail.id))
    }

    @MainActor
    func testShareReceiptSurvivesReopenAndDeletion() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let inbox = SharedInbox(directory: root.appending(path: "inbox"))
        let url = try XCTUnwrap(URL(string: "https://example.test/shared"))
        let share = QueuedLink(url: url)

        try inbox.enqueue(share)
        try store.drain(inbox)
        let saved = try XCTUnwrap(store.articles.first)

        let reopened = try makeStore(at: root)
        XCTAssertEqual(reopened.articles.map(\.id), [saved.id])
        try reopened.delete(saved.id)
        try inbox.enqueue(share)
        try reopened.drain(inbox)
        XCTAssertTrue(reopened.articles.isEmpty, "A committed share receipt must prevent replay after deletion.")

        let invalidURL = try XCTUnwrap(URL(string: "file:///tmp/not-a-web-link"))
        XCTAssertThrowsError(try reopened.saveLink(invalidURL))

        let malformed = QueuedLink(url: invalidURL)
        try FileManager.default.createDirectory(at: inbox.directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(malformed).write(
            to: inbox.directory.appending(path: malformed.id.uuidString).appendingPathExtension("json")
        )
        XCTAssertThrowsError(try reopened.drain(inbox))
        XCTAssertTrue(reopened.articles.isEmpty)
    }

    @MainActor
    func testBackupRestoresMetadataWithoutSnapshotsAndRejectsMalformedData() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try makeStore(at: root.appending(path: "source"))
        let sourceURL = try XCTUnwrap(URL(string: "https://www.example.test/kept"))
        let sourceID = try source.saveLink(sourceURL)
        let readingMetadata = PageReadingMetadata(
            publishedAt: PageReadingMetadata.parsePublication("2026-12-01T12:00:00.000Z"),
            text: String(repeating: "word ", count: 226)
        )
        XCTAssertNotNil(readingMetadata.publishedAt)
        XCTAssertEqual(readingMetadata.minutes, 2)
        let snapshot = PageSnapshot(
            data: Data("offline page".utf8), originalURL: sourceURL,
            title: "Kept title", format: .html, readingMetadata: readingMetadata
        )
        try source.store(snapshot, for: sourceID)
        try source.markOpened(sourceID)
        try source.toggleArchive(sourceID)
        let sharedURL = try XCTUnwrap(URL(string: "https://example.test/pending-share"))
        let inbox = SharedInbox(directory: root.appending(path: "Pending Shares"))
        try inbox.enqueue(QueuedLink(url: sharedURL))
        let backup = try source.exportBackup(draining: inbox)
        XCTAssertTrue(try inbox.pendingFiles().isEmpty)
        XCTAssertEqual(source.articles.filter { $0.requestedURL == sharedURL }.count, 1)

        let target = try makeStore(at: root.appending(path: "target"))
        let discardedURL = try XCTUnwrap(URL(string: "https://example.test/discarded"))
        let discardedID = try target.saveLink(discardedURL)
        try target.store(snapshot, for: discardedID)
        XCTAssertGreaterThan(target.cacheUsageBytes, 0)

        XCTAssertThrowsError(try target.restoreBackup(backup))
        XCTAssertEqual(target.articles.map(\.id), [discardedID])
        XCTAssertTrue(target.isCached(discardedID))
        try target.delete(discardedID)

        try target.restoreBackup(backup)
        let restored = try XCTUnwrap(target.articles.first { $0.id == sourceID })
        XCTAssertEqual(target.articles.filter { $0.requestedURL == sharedURL }.count, 1)
        XCTAssertEqual(restored.requestedURL, sourceURL)
        XCTAssertEqual(restored.resolvedURL, sourceURL)
        XCTAssertEqual(restored.title, "Kept title")
        XCTAssertEqual(restored.displaySource, "example.test")
        XCTAssertEqual(restored.readingMetadata, readingMetadata)
        XCTAssertEqual(restored.addedAt, source.articles.first { $0.id == sourceID }?.addedAt)
        XCTAssertTrue(restored.isRead)
        XCTAssertTrue(restored.isArchived)
        XCTAssertFalse(target.isCached(sourceID))
        XCTAssertFalse(target.isCached(discardedID))
        XCTAssertEqual(target.cacheUsageBytes, 0)

        XCTAssertThrowsError(try target.restoreBackup(Data("not a backup".utf8)))
        XCTAssertEqual(target.articles, source.articles, "A malformed backup must leave live metadata intact.")
    }

    @MainActor
    func testOversizeReplacementDoesNotEvictWorkingArchivedCopy() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let url = try XCTUnwrap(URL(string: "https://example.test/archive"))
        let old = PageSnapshot(data: Data(repeating: 1, count: 500), originalURL: url, title: "Saved", format: .html)
        try store.saveNewsletter(sourceID: "archived", snapshot: old)
        let archived = try XCTUnwrap(store.articles.first)
        try store.toggleArchive(archived.id)
        try store.saveNewsletter(sourceID: "unread", snapshot: old)
        try store.setCacheLimit(store.cacheUsageBytes + 50)
        let large = PageSnapshot(data: Data(repeating: 1, count: 800), originalURL: url, title: "New", format: .html)
        XCTAssertThrowsError(try store.store(large, for: archived.id, replacing: true))
        XCTAssertEqual(try store.readSnapshot(for: archived.id), old)
        XCTAssertTrue(store.articles.allSatisfy { store.isCached($0.id) })
    }

    @MainActor
    func testCacheEvictsInExactPriorityOrder() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let urls = try (1...4).map { index in
            try XCTUnwrap(URL(string: "https://example.test/article-\(index)"))
        }
        let ids = try urls.map { try store.saveLink($0) }
        try store.markOpened(ids[1])
        try store.toggleArchive(ids[2])
        try store.markOpened(ids[3])
        try store.toggleArchive(ids[3])

        let snapshotURL = try XCTUnwrap(URL(string: "https://example.test/captured"))
        let snapshot = PageSnapshot(
            data: Data(repeating: 7, count: 256), originalURL: snapshotURL,
            title: "Cached", format: .html
        )
        let snapshotSize = try PropertyListEncoder().encode(snapshot).count
        try store.setCacheLimit(snapshotSize * 3)
        for id in ids {
            try store.store(snapshot, for: id)
        }

        XCTAssertTrue(store.isCached(ids[0]), "Unread Inbox items have highest retention priority.")
        XCTAssertTrue(store.isCached(ids[1]), "Read Inbox items have second priority.")
        XCTAssertTrue(store.isCached(ids[2]), "Unread Archive items have third priority.")
        XCTAssertFalse(store.isCached(ids[3]), "Read Archive items have lowest retention priority.")
        XCTAssertEqual(store.cacheUsageBytes, snapshotSize * 3)
    }

    @MainActor
    func testNewsletterImportIsIdempotentAfterDeletion() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let url = try XCTUnwrap(URL(string: "https://example.test/newsletter/1"))
        let snapshot = PageSnapshot(
            data: Data("newsletter".utf8), originalURL: url,
            title: "Weekly Field Notes", format: .html
        )

        try store.saveNewsletter(sourceID: "gmail:test:message-1", snapshot: snapshot)
        let imported = try XCTUnwrap(store.articles.first)
        try store.saveNewsletter(sourceID: "gmail:test:message-1", snapshot: snapshot)
        XCTAssertEqual(store.articles.map(\.id), [imported.id])
        XCTAssertTrue(store.isCached(imported.id))

        try store.delete(imported.id)
        try store.saveNewsletter(sourceID: "gmail:test:message-1", snapshot: snapshot)
        XCTAssertTrue(store.articles.isEmpty, "A previously imported message must not return after deletion.")
    }

    @MainActor
    func testSourceIconPersistsInCacheAndIsRemovedOnDeletion() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let url = try XCTUnwrap(URL(string: "https://example.test/icon"))
        let id = try store.saveLink(url)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 100)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        }
        let metadata = PageReadingMetadata(publishedAt: nil, text: "Article", icon: try XCTUnwrap(image.pngData()))
        try store.store(PageSnapshot(data: Data("body".utf8), originalURL: url, title: "Article", format: .html,
                                     readingMetadata: metadata), for: id)
        let firstArticle = try XCTUnwrap(store.articles.first)
        let icon = try XCTUnwrap(store.sourceIcon(for: firstArticle))
        XCTAssertNil(store.articles.first?.readingMetadata?.icon)
        XCTAssertFalse(String(decoding: try store.exportBackup(), as: UTF8.self).contains(icon.base64EncodedString()))
        try store.saveLink(try XCTUnwrap(URL(string: "https://example.test/another")))
        let second = try XCTUnwrap(store.articles.first)
        XCTAssertEqual(store.sourceIcon(for: second), icon)
        let reopened = try makeStore(at: root)
        XCTAssertNotNil(reopened.sourceIcon(for: firstArticle))
        XCTAssertNotNil(reopened.sourceIcon(for: second))
        let snapshotSize = try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: root.appending(path: "snapshots/\(id.uuidString).snapshot").path)[.size] as? NSNumber).intValue
        XCTAssertEqual(reopened.cacheUsageBytes, snapshotSize + icon.count)
        try reopened.setCacheLimit(1)
        XCTAssertNil(reopened.sourceIcon(for: firstArticle))
        XCTAssertNil(reopened.sourceIcon(for: second))
        try reopened.delete(id)
        XCTAssertNil(reopened.sourceIcon(for: firstArticle))
        XCTAssertNil(try makeStore(at: root).sourceIcon(for: firstArticle))
    }

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "Pelican Library Tests \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @MainActor
    private func makeStore(at root: URL) throws -> LibraryStore {
        try LibraryStore(
            metadataDirectory: root.appending(path: "metadata", directoryHint: .isDirectory),
            snapshotDirectory: root.appending(path: "snapshots", directoryHint: .isDirectory)
        )
    }
}
