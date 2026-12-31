import XCTest
@testable import PelicanReader

@MainActor
final class LibrarySearchTests: XCTestCase {
    func testSearchesFullHTMLWithMetadataAndExcludesNoncontent() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appending(path: "snapshots")
        let store = try LibraryStore(metadataDirectory: root.appending(path: "support"), snapshotDirectory: directory)
        let url = try XCTUnwrap(URL(string: "https://example.invalid/newsletter"))
        let metadata = PageReadingMetadata(publishedAt: nil, text: nil, sourceName: "Météo",
                                           senderDomain: "dispatch.example.test", senderAddress: "newsdesk@dispatch.example.test")
        let html = """
            <!doctype html>
            <html>
            <head><title>unlistedmetadata</title><style>.styleonly { display: none }</style></head>
            <body>
            <p>\(String(repeating: "newsletter ", count: 25_000))</p>
            <p>Crème &amp; br&ucirc;l&eacute;e</p>
            <p>co<em>ö</em>perate</p>
            <p>firstblock</p><p>nextblock</p>
            <p>firstline<br>nextline</p>
            <script>window.scriptonly = true;</script>
            <template><p>templateonly</p></template>
            <div hidden><p>hiddenonly</p></div>
            <!-- commentonly -->
            </body>
            </html>
            """
        try store.saveNewsletter(sourceID: "sample", snapshot: PageSnapshot(
            data: Data(html.utf8), originalURL: url, title: "Weekday bulletin", format: .html, readingMetadata: metadata
        ))
        let article = try XCTUnwrap(store.articles.first)
        let search = LibrarySearch()

        let matches = await search.matches("BULLETIN meteO   newsdesk dispatch.example.test CREME brûlée cooperate",
                                           in: store.articles, directory: directory)
        XCTAssertEqual(matches, [article.id])
        for term in ["unlistedmetadata", "styleonly", "scriptonly", "templateonly", "hiddenonly", "commentonly",
                     "firstblocknextblock", "firstlinenextline", "example.invalid"] {
            let matches = await search.matches(term, in: store.articles, directory: directory)
            XCTAssertTrue(matches.isEmpty, term)
        }
    }

    func testSearchesWebArchiveMainResourceAndUncachedMetadata() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appending(path: "snapshots")
        let store = try LibraryStore(metadataDirectory: root.appending(path: "support"), snapshotDirectory: directory)
        let requestedURL = try XCTUnwrap(URL(string: "https://example.test/original-link"))
        let resolvedURL = try XCTUnwrap(URL(string: "https://example.test/captured-article"))
        let savedID = try store.saveLink(requestedURL)
        let pendingURL = try XCTUnwrap(URL(string: "https://pending.example.test/uncached-link"))
        let pendingID = try store.saveLink(pendingURL)
        let html = try XCTUnwrap("<html><body><article>Piñata parade</article></body></html>".data(using: .isoLatin1))
        let archive = try PropertyListSerialization.data(fromPropertyList: [
            "WebMainResource": [
                "WebResourceURL": resolvedURL.absoluteString,
                "WebResourceMIMEType": "text/html",
                "WebResourceTextEncodingName": "ISO-8859-1",
                "WebResourceData": html
            ],
            "WebSubresources": [[
                "WebResourceURL": "https://example.test/script.js",
                "WebResourceMIMEType": "application/javascript",
                "WebResourceData": Data("subresourceonly".utf8)
            ]]
        ], format: .binary, options: 0)
        try store.store(PageSnapshot(data: archive, originalURL: resolvedURL, title: "Street party", format: .webArchive),
                        for: savedID)
        let search = LibrarySearch()

        let archived = await search.matches("original-link PINATA captured-article", in: store.articles, directory: directory)
        XCTAssertEqual(archived, [savedID])
        let resource = await search.matches("subresourceonly", in: store.articles, directory: directory)
        XCTAssertTrue(resource.isEmpty)
        let uncached = await search.matches("uncached-link pending.example.test", in: store.articles, directory: directory)
        XCTAssertEqual(uncached, [pendingID])
        let mixedArticles = await search.matches("uncached-link parade", in: store.articles, directory: directory)
        XCTAssertTrue(mixedArticles.isEmpty)
        let tag = try XCTUnwrap(LibraryTag("Référence"))
        let tagged = await search.matches("pending.example.test reference", in: store.articles,
                                          directory: directory, tags: [pendingID: [tag]])
        XCTAssertEqual(tagged, [pendingID])
        let afterRemovingTag = await search.matches("reference", in: store.articles, directory: directory)
        XCTAssertTrue(afterRemovingTag.isEmpty)
    }

    func testCachedBodyFollowsSnapshotReplacementAndRemoval() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appending(path: "snapshots")
        let store = try LibraryStore(metadataDirectory: root.appending(path: "support"), snapshotDirectory: directory)
        let url = try XCTUnwrap(URL(string: "https://example.test/saved-link"))
        let id = try store.saveLink(url)
        let snapshotFile = directory.appending(path: id.uuidString).appendingPathExtension("snapshot")
        let search = LibrarySearch()
        let original = PageSnapshot(data: Data("<p>firstbody</p>".utf8), originalURL: url, title: "Saved", format: .html)
        try store.store(original, for: id)
        let initial = await search.matches("firstbody", in: store.articles, directory: directory)
        XCTAssertEqual(initial, [id])

        let originalValues = try snapshotFile.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let originalDate = try XCTUnwrap(originalValues.contentModificationDate)
        let replacement = PageSnapshot(data: Data("<p>otherbody</p>".utf8), originalURL: url, title: "Saved", format: .html)
        try store.store(replacement, for: id, replacing: true)
        try FileManager.default.setAttributes([.modificationDate: originalDate], ofItemAtPath: snapshotFile.path)
        let replacementBytes = try snapshotFile.resourceValues(forKeys: [.fileSizeKey]).fileSize
        XCTAssertEqual(replacementBytes, originalValues.fileSize)
        let replaced = await search.matches("firstbody", in: store.articles, directory: directory)
        XCTAssertTrue(replaced.isEmpty)
        let updated = await search.matches("otherbody", in: store.articles, directory: directory)
        XCTAssertEqual(updated, [id])

        try FileManager.default.removeItem(at: snapshotFile)
        XCTAssertTrue(store.isCached(id), "The store's cache inventory still reflects the last write.")
        let missing = await search.matches("otherbody", in: store.articles, directory: directory)
        XCTAssertTrue(missing.isEmpty)
        let metadata = await search.matches("Saved", in: store.articles, directory: directory)
        XCTAssertEqual(metadata, [id])
    }
}
