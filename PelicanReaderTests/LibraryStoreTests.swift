import XCTest
import UIKit
@testable import PelicanReader

final class LibraryStoreTests: XCTestCase {
    @MainActor
    func testReadingProgressPersistsIndependentlyForLinksAndNewsletters() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let url = try XCTUnwrap(URL(string: "https://example.test/progress"))
        let link = try store.saveLink(url)
        let copy = PageSnapshot(data: Data("text".utf8), originalURL: url, title: "Mail", format: .html)
        try store.saveNewsletter(sourceID: "progress-mail", snapshot: copy)
        let mail = try XCTUnwrap(store.articles.first(where: { $0.newsletterID != nil }))
        XCTAssertNil(mail.readingProgress)
        try store.setReadingProgress(0.4, for: link)
        try store.setReadingProgress(2, for: mail.id)
        try store.toggleArchive(mail.id)
        try store.toggleRead(link)
        try store.clearSnapshot(mail.id)
        try store.saveNewsletter(sourceID: "progress-mail", snapshot: copy)
        let reopened = try makeStore(at: root)
        XCTAssertEqual(reopened.articles.first(where: { $0.id == link })?.readingProgress, 0.4)
        XCTAssertEqual(reopened.articles.first(where: { $0.id == mail.id })?.readingProgress, 1)
        try reopened.setReadingProgress(-1, for: link)
        XCTAssertEqual(reopened.articles.first(where: { $0.id == link })?.readingProgress, 0)
        try reopened.setReadingProgress(.nan, for: link)
        try reopened.delete(link)
        try reopened.setReadingProgress(0.5, for: link)
    }

    @MainActor
    func testDisplayTitleRemovesOnlyPublisherBranding() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        try store.saveLink(XCTUnwrap(URL(string: "https://www.nytimes.com/sample")))
        var article = try XCTUnwrap(store.articles.first)
        let headline = "Opinion | I Enrolled an A.I. Agent in College. It Just Graduated."
        for title in ["\(headline) - The New York Times", "THE NEW YORK TIMES | \(headline)",
                      "The New York Times: \(headline) — The New York Times", "\(headline)·The New York Times"] {
            article.title = title
            XCTAssertEqual(article.displayTitle, headline)
            XCTAssertEqual(article.title, title)
        }
        for title in ["The New York Times", "The New York Times Wins", "Inside The New York Times | Opinion",
                      "The New York Times - ", "Opinion | The New York Times Magazine", "The New York Times-style layout"] {
            article.title = title
            XCTAssertEqual(article.displayTitle, title.trimmingCharacters(in: .whitespaces))
        }
        article.readingMetadata = PageReadingMetadata(publishedAt: nil, text: nil, sourceName: "News (UK)")
        article.title = "Markets – News (UK)"
        XCTAssertEqual(article.displayTitle, "Markets")
    }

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
        var newsletter = saved
        newsletter.title = "Morning Report | News"
        XCTAssertEqual(newsletter.displayTitle, newsletter.title)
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

extension LibraryStoreTests {
    @MainActor
    func testPublisherLoginAndWebsiteShareBestIconAcrossRelaunchAndRemoval() async throws {
        let login = try XCTUnwrap(PublisherLogin(input: "example.org"))
        let url = try XCTUnwrap(URL(string: "https://www.example.org/article"))
        let tile = try publisherIcon(width: 84, transparent: false)
        let glyph = try publisherIcon(width: 32, transparent: true)
        for loginWins in [false, true] {
            let root = try makeRoot()
            defer { try? FileManager.default.removeItem(at: root) }
            let store = try makeStore(at: root)
            let id = try store.saveLink(url)
            let website = try XCTUnwrap(store.articles.first)
            try store.rememberPublisher(login)
            try await store.cachePublisherMetadata { _ in
                .init(title: "Example", icon: loginWins ? glyph : tile)
            }
            XCTAssertEqual(store.sourceIcon(for: website), loginWins ? glyph : tile)
            try store.store(publisherSnapshot(url: url, icon: loginWins ? tile : glyph), for: id)

            let reopened = try makeStore(at: root)
            for library in [store, reopened] {
                let chosen = try XCTUnwrap(library.sourceIcon(for: login))
                XCTAssertEqual(SourceIcon.cachedFavicon(chosen)?.resolution, 32)
                XCTAssertEqual(library.sourceIcon(for: website), chosen)
            }
            if loginWins {
                try reopened.removePublisher(login)
            } else {
                try reopened.delete(id)
            }
            let fallback = loginWins ? reopened.sourceIcon(for: website) : reopened.sourceIcon(for: login)
            XCTAssertEqual(fallback.flatMap(SourceIcon.cachedFavicon)?.resolution, 84)
        }
    }

    @MainActor
    func testSharperNewsletterIconReplacesLegacyWebsiteIconAcrossRelaunch() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let url = try XCTUnwrap(URL(string: "https://www.example.org/article"))
        let websiteID = try store.saveLink(url)
        let lowResolution = try publisherIcon(width: 16, transparent: true)
        try store.store(publisherSnapshot(url: url, icon: lowResolution), for: websiteID)
        let website = try XCTUnwrap(store.articles.first)
        let original = try XCTUnwrap(store.sourceIcon(for: website))
        let newsletterURL = try XCTUnwrap(URL(string: "https://archive.example.net/message"))
        try store.saveNewsletter(sourceID: "gmail:4:demo:first", snapshot: publisherSnapshot(
            url: newsletterURL, senderDomain: "email.example.org"
        ))
        let newsletter = try XCTUnwrap(store.articles.first)
        XCTAssertEqual(store.sourceIcon(for: newsletter), original)

        let highResolution = try publisherIcon(width: 96, transparent: false)
        await store.refreshSenderIcons(accountID: "demo", canContinue: { true }, lookup: { _ in nil }, fetch: { _ in highResolution })
        let chosen = try XCTUnwrap(store.sourceIcon(for: newsletter))
        XCTAssertEqual(SourceIcon.cachedFavicon(chosen)?.resolution, 84)
        XCTAssertEqual(store.sourceIcon(for: website), chosen)

        let reopened = try makeStore(at: root)
        XCTAssertEqual(reopened.sourceIcon(for: newsletter), chosen)
        XCTAssertEqual(reopened.sourceIcon(for: website), chosen)
        try reopened.delete(newsletter.id)
        XCTAssertEqual(reopened.sourceIcon(for: website), original)
    }

    @MainActor
    func testTransparentWebsiteIconReplacesOpaqueNewsletterIconAcrossRelaunch() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let newsletterURL = try XCTUnwrap(URL(string: "https://archive.example.net/message"))
        try store.saveNewsletter(sourceID: "gmail:4:demo:first", snapshot: publisherSnapshot(
            url: newsletterURL, senderDomain: "email.example.org"
        ))
        let newsletter = try XCTUnwrap(store.articles.first)
        let opaqueIcon = try publisherIcon(width: 96, transparent: false)
        await store.refreshSenderIcons(accountID: "demo", canContinue: { true }, lookup: { _ in nil }, fetch: { _ in opaqueIcon })
        let opaque = try XCTUnwrap(store.sourceIcon(for: newsletter))
        XCTAssertEqual(SourceIcon.cachedFavicon(opaque)?.resolution, 84)

        let url = try XCTUnwrap(URL(string: "https://www.example.org/article"))
        let websiteID = try store.saveLink(url)
        let website = try XCTUnwrap(store.articles.first)
        XCTAssertEqual(store.sourceIcon(for: website), opaque)
        let glyph = try publisherIcon(width: 32, transparent: true)
        try store.store(publisherSnapshot(url: url, icon: glyph), for: websiteID)
        let chosen = try XCTUnwrap(store.sourceIcon(for: website))
        XCTAssertEqual(SourceIcon.cachedFavicon(chosen)?.resolution, 32)
        XCTAssertEqual(store.sourceIcon(for: newsletter), chosen)

        let reopened = try makeStore(at: root)
        XCTAssertEqual(reopened.sourceIcon(for: website), chosen)
        XCTAssertEqual(reopened.sourceIcon(for: newsletter), chosen)
        try reopened.saveNewsletter(sourceID: "gmail:4:demo:second", snapshot: publisherSnapshot(
            url: newsletterURL, senderDomain: "news.example.org"
        ))
        let arrival = try XCTUnwrap(reopened.articles.first)
        XCTAssertEqual(reopened.sourceIcon(for: arrival), chosen)

        var fetches = 0
        for _ in 0..<2 {
            await reopened.refreshSenderIcons(accountID: "demo", canContinue: { true }, lookup: { _ in nil }, fetch: { _ in
                fetches += 1
                return opaqueIcon
            })
        }
        XCTAssertEqual(fetches, 1, "An opaque candidate ranked below the cached glyph uses the cooldown.")
        XCTAssertEqual(reopened.sourceIcon(for: newsletter), chosen)
        try reopened.delete(websiteID)
        XCTAssertEqual(reopened.sourceIcon(for: arrival), chosen)

        try reopened.saveNewsletter(sourceID: "gmail:4:demo:unrelated", snapshot: publisherSnapshot(
            url: url, senderDomain: "other.org"
        ))
        let unrelated = try XCTUnwrap(reopened.articles.first)
        XCTAssertNil(reopened.sourceIcon(for: unrelated), "The sender's name and message URL do not identify the publisher.")
    }

    @MainActor
    private func publisherIcon(width: Int, transparent: Bool) throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let bounds = CGRect(x: 0, y: 0, width: width, height: width)
        let image = UIGraphicsImageRenderer(size: bounds.size, format: format).image { context in
            UIColor.black.setFill()
            context.fill(transparent ? bounds.insetBy(dx: bounds.width / 4, dy: bounds.height / 4) : bounds)
        }
        return try XCTUnwrap(image.pngData())
    }

    private func publisherSnapshot(url: URL, senderDomain: String? = nil, icon: Data? = nil) -> PageSnapshot {
        PageSnapshot(data: Data("Saved text".utf8), originalURL: url, title: "Morning", format: .html,
                     readingMetadata: .init(publishedAt: nil, text: "Saved text", sourceName: "Daily", icon: icon, senderDomain: senderDomain))
    }

    @MainActor
    func testImprovesLegacySenderIconWithoutEvictingOrChangingNewsletter() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let original = try makeStore(at: root)
        let domain = "news.example.org"
        let page = PageSnapshot(data: Data("Saved text".utf8), originalURL: URL(string: "https://example.invalid/newsletter")!,
                                title: "Morning", format: .html,
                                readingMetadata: .init(publishedAt: nil, text: "Saved text", senderDomain: domain))
        for id in ["first", "second"] {
            try original.saveNewsletter(sourceID: "gmail:4:demo:" + id, snapshot: page)
        }
        func png(_ width: Int) throws -> Data {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: width), format: format).image { ctx in
                UIColor.orange.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: width, height: width))
            }
            return try XCTUnwrap(image.pngData())
        }
        let legacy = try XCTUnwrap(SourceIcon.normalizedFavicon(png(16))).data
        let improved = try png(96)
        XCTAssertGreaterThan(try XCTUnwrap(SourceIcon.normalizedFavicon(improved)).data.count, legacy.count)
        for article in original.articles {
            let file = root.appending(path: "snapshots/\(article.id.uuidString).icon.png")
            try legacy.write(to: file)
        }
        let store = try makeStore(at: root)
        let usage = store.cacheUsageBytes
        var fetches = 0
        func refresh(_ store: LibraryStore, returning data: Data?) async {
            await store.refreshSenderIcons(accountID: "demo", canContinue: { true }, lookup: { _ in
                XCTFail("The sender domain is already recorded")
                return nil
            }, fetch: { sender in
                XCTAssertEqual(sender, domain)
                fetches += 1
                return data
            })
        }
        await refresh(store, returning: nil)
        await refresh(store, returning: improved)
        XCTAssertEqual(fetches, 1)
        XCTAssertEqual(store.cacheUsageBytes, usage)
        XCTAssertTrue(store.articles.allSatisfy { store.sourceIcon(for: $0) == legacy })

        let reopened = try makeStore(at: root)
        let cacheLimit = reopened.cacheLimitBytes
        try reopened.setCacheLimit(usage)
        await refresh(reopened, returning: improved)
        XCTAssertEqual(fetches, 2)
        XCTAssertTrue(reopened.articles.allSatisfy { reopened.isCached($0.id) && reopened.sourceIcon(for: $0) == legacy })
        try reopened.setCacheLimit(cacheLimit)
        await refresh(reopened, returning: improved)
        XCTAssertEqual(fetches, 3)
        let final = try makeStore(at: root)
        await refresh(final, returning: nil)
        XCTAssertEqual(fetches, 3)
        let icon = try XCTUnwrap(final.sourceIcon(for: try XCTUnwrap(final.articles.first)))
        XCTAssertEqual(SourceIcon.cachedFavicon(icon)?.resolution, 84)
        XCTAssertEqual(final.cacheUsageBytes, usage + 2 * (icon.count - legacy.count))
        for article in final.articles {
            XCTAssertEqual(try final.readSnapshot(for: article.id), page)
        }
        try final.delete(try XCTUnwrap(final.articles.first).id)
        XCTAssertEqual(final.sourceIcon(for: try XCTUnwrap(final.articles.first)), icon)
    }

    @MainActor
    func testSenderIconsMigrateOnceAndShareCacheWithoutChangingMessages() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let original = try makeStore(at: root)
        let page = PageSnapshot(data: Data("Saved text".utf8), originalURL: URL(string: "https://example.invalid/newsletter")!,
                                title: "Morning", format: .html,
                                readingMetadata: .init(publishedAt: nil, text: "Saved text", sourceName: "Daily"))
        for id in ["first", "second"] {
            try original.saveNewsletter(sourceID: "gmail:4:demo:" + id, snapshot: page)
        }
        let first = try XCTUnwrap(original.articles.first)
        try original.markOpened(first.id)
        let metadata = root.appending(path: "metadata/Library.json")
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: metadata)) as? [String: Any])
        var entries = try XCTUnwrap(document["articles"] as? [[String: Any]])
        for i in entries.indices { entries[i]["newsletterCacheVersion"] = 2 }
        document["articles"] = entries
        try JSONSerialization.data(withJSONObject: document).write(to: metadata)
        let obsolete = root.appending(path: "snapshots/\(first.id.uuidString).icon.png")
        try Data("broken legacy banner".utf8).write(to: obsolete)

        let store = try makeStore(at: root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: obsolete.path))
        let image = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(x: 8, y: 8, width: 16, height: 16))
        }
        var lookups = 0
        var fetches = 0
        func refresh(_ library: LibraryStore, account: String = "demo", enabled: Bool = true) async {
            await library.refreshSenderIcons(accountID: account, canContinue: { enabled }, lookup: { identity in
                XCTAssertEqual(identity.accountID, "demo")
                lookups += 1
                return "news.example.org"
            }, fetch: { domain in
                XCTAssertEqual(domain, "news.example.org")
                fetches += 1
                return image.pngData()
            })
        }
        await refresh(store, account: "other")
        await refresh(store, enabled: false)
        XCTAssertEqual(lookups, 0)
        await refresh(store)
        let reopened = try makeStore(at: root)
        await refresh(reopened)
        XCTAssertEqual(lookups, 2)
        XCTAssertEqual(fetches, 1)
        for article in reopened.articles {
            XCTAssertNotNil(reopened.sourceIcon(for: article))
            XCTAssertEqual(try reopened.readSnapshot(for: article.id), page)
            XCTAssertEqual(article.isRead, article.id == first.id)
        }
        try reopened.delete(first.id)
        let remaining = try XCTUnwrap(reopened.articles.first)
        XCTAssertNotNil(reopened.sourceIcon(for: remaining))
        try reopened.clearSnapshots(.all)
        XCTAssertEqual(reopened.cacheUsageBytes, 0)
        XCTAssertTrue(reopened.articles.allSatisfy { reopened.sourceIcon(for: $0) == nil })
    }
}
