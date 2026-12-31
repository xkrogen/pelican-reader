import XCTest
@testable import PelicanReader

final class SnapshotMediaTests: XCTestCase {
    private let url = URL(string: "https://example.test/article")!

    func testArchiveKeepsDocumentAndStylesWhileRemovingMedia() throws {
        let html = """
        <article><a href="/another">Read more</a><img src="/hero" alt="The harbor">
        <video src="/clip.mp4"></video><audio src="/story.mp3"></audio></article>
        """
        let css = "article { color: red; background-image: url(/hero); }"
        let font = resource("font/woff2", path: "/typeface", text: "font bytes")
        let archive: [String: Any] = [
            "WebMainResource": resource("text/html", path: "/article", text: html),
            "WebSubresources": [
                resource("image/jpeg", path: "/hero", text: "photo bytes"),
                resource("video/mp4", path: "/clip.mp4", text: "video bytes"),
                resource("audio/mpeg", path: "/story.mp3", text: "audio bytes"),
                resource("text/css", path: "/article.css", text: css),
                font
            ],
            OfflineDocument.generatedStylesKey: ["article { margin: 1rem }"],
            "CustomArchiveField": "preserved"
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: archive, format: .binary, options: 0)
        let metadata = PageReadingMetadata(publishedAt: nil, text: "The harbor", sourceName: "Harbor Post")
        let snapshot = PageSnapshot(data: data, originalURL: url, title: "A Harbor Story", format: .webArchive,
                                    readingMetadata: metadata)
        let stripped = try XCTUnwrap(SnapshotMedia.removingMedia(from: snapshot))
        let doc = try OfflineDocument(snapshot: stripped)
        XCTAssertEqual(doc.markup, html)
        XCTAssertEqual(Set(doc.resources.keys), ["pelican-https://example.test/article.css",
                                                 "pelican-https://example.test/typeface"])
        XCTAssertEqual(doc.resources["pelican-https://example.test/article.css"]?.data, Data(css.utf8))
        XCTAssertTrue(doc.hasGeneratedStyles)
        let newArchive = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: stripped.data, format: nil) as? [String: Any]
        )
        XCTAssertEqual(newArchive["CustomArchiveField"] as? String, "preserved")
        XCTAssertEqual(stripped.originalURL, url)
        XCTAssertEqual(stripped.title, snapshot.title)
        XCTAssertEqual(stripped.readingMetadata, metadata)
        XCTAssertNil(SnapshotMedia.removingMedia(from: stripped))
    }

    func testInlineMediaIsRemovedWithoutRewritingReadableExamplesOrFonts() throws {
        let html = """
        <p>Example: data:image/png;base64,VklTSUJMRQ==</p>
        <textarea>data:image/png;base64,VklTSUJMRQ==</textarea>
        <!-- <img src="data:image/png;base64,Q09NTUVOVA=="> -->
        <img alt="The harbor" srcset="data:image/png;base64,UEhPVE8= 1x, /large.png 2x">
        <img src="data:image/svg+xml,&lt;svg aria-label='Embedded diagram'&gt;&lt;/svg&gt;">
        <audio src='data:audio/mpeg;base64,U09VTkQ='></audio>
        <style>
        .hero { background-image: url(data:image/svg+xml,%3Csvg%3E%3C/svg%3E); color: red }
        @font-face { src: url(data:font/woff2;base64,Rk9OVA==) }
        </style>
        """
        let snapshot = PageSnapshot(data: Data(html.utf8), originalURL: url, title: "Article", format: .html)
        let stripped = try XCTUnwrap(SnapshotMedia.removingMedia(from: snapshot))
        let markup = try OfflineDocument(snapshot: stripped).markup
        XCTAssertFalse(markup.contains("UEhPVE8="))
        XCTAssertFalse(markup.contains("U09VTkQ="))
        XCTAssertFalse(markup.contains("%3Csvg"))
        XCTAssertFalse(markup.contains("Embedded diagram"))
        XCTAssertTrue(markup.contains("/large.png 2x"))
        XCTAssertTrue(markup.contains("alt=\"The harbor\""))
        XCTAssertTrue(markup.contains("color: red"))
        XCTAssertTrue(markup.contains("<p>Example: data:image/png;base64,VklTSUJMRQ==</p>"))
        XCTAssertTrue(markup.contains("<textarea>data:image/png;base64,VklTSUJMRQ==</textarea>"))
        XCTAssertTrue(markup.contains("Q09NTUVOVA=="))
        XCTAssertTrue(markup.contains("data:font/woff2;base64,Rk9OVA=="))
        XCTAssertNil(SnapshotMedia.removingMedia(from: stripped))
    }

    func testInteractiveBundleKeepsEntryAndNonMediaResources() throws {
        let html = Data("<p>The harbor</p>".utf8)
        let script = OfflinePageResource(data: Data("document.title = 'Harbor'".utf8), mimeType: "text/javascript")
        let bundle = OfflinePageBundle(entryPath: "/article", resources: [
            "/article": OfflinePageResource(data: html, mimeType: "text/html; charset=utf-8"),
            "/app.js": script,
            "/asset": OfflinePageResource(data: Data([1, 2, 3]), mimeType: "Image/PNG; charset=binary")
        ], imagePaths: ["https://example.net/logo.svg": "data:image/svg+xml;base64,c3Zn"])
        let snapshot = PageSnapshot(data: html, originalURL: url, title: "Article", format: .html, interactive: bundle)
        let stripped = try XCTUnwrap(SnapshotMedia.removingMedia(from: snapshot))
        let interactive = try XCTUnwrap(stripped.interactive)
        XCTAssertEqual(stripped.data, html)
        XCTAssertEqual(interactive.entryPath, bundle.entryPath)
        XCTAssertNil(interactive.imagePaths)
        XCTAssertNil(interactive.resources["/asset"])
        XCTAssertEqual(interactive.resources["/article"], bundle.resources["/article"])
        XCTAssertEqual(interactive.resources["/app.js"], script)
    }

    func testCorruptArchiveIsIneligible() {
        let snapshot = PageSnapshot(data: Data("not an archive".utf8), originalURL: url, title: "Article",
                                    format: .webArchive)
        XCTAssertNil(SnapshotMedia.removingMedia(from: snapshot))
    }

    private func resource(_ type: String, path: String, text: String) -> [String: Any] {
        ["WebResourceMIMEType": type, "WebResourceURL": URL(string: path, relativeTo: url)!.absoluteString,
         "WebResourceData": Data(text.utf8)]
    }
}
