import ImageIO
import UIKit
import XCTest
@testable import PelicanReader

final class SenderFaviconTests: XCTestCase {
    func testHomepageCandidatesKeepThePublisherDomainIntact() {
        XCTAssertEqual(SenderFavicon.homepages(for: " Newsletter.Example.com ").map(\.absoluteString), [
            "https://newsletter.example.com/", "https://example.com/", "https://www.example.com/"
        ])
        XCTAssertEqual(SenderFavicon.homepages(for: "email.example.co.uk").map(\.absoluteString), [
            "https://email.example.co.uk/", "https://example.co.uk/", "https://www.example.co.uk/"
        ])
        for host in ["press.example.com", "email.co.uk", "mail.github.io", "newsletter.blogspot.com", "mail.substack.com"] {
            XCTAssertEqual(SenderFavicon.homepages(for: host).map(\.absoluteString), ["https://\(host)/"])
        }
        for address in ["reader@example.com", "example.com:443", "example.com/news", "example.com?recipient=1", "127.0.0.1"] {
            XCTAssertTrue(SenderFavicon.homepages(for: address).isEmpty)
        }
    }

    @MainActor
    func testUsesAdvertisedIconRelativeToRedirectedHomepage() async throws {
        let finalPage = try XCTUnwrap(URL(string: "https://www.example.com/edition/"))
        let html = """
        <html><head>
          <link rel="stylesheet" href="style.css">
          <link rel="icon" href="https://reader:secret@example.com/icon.png">
          <link rel="icon" href="https://127.0.0.1/icon.png">
          <link rel="SHORTCUT ICON" href="assets/icon.png?a=1&amp;b=2">
        </head><body><link rel="icon" href="/body.png"></body></html>
        """
        let iconURL = "https://www.example.com/edition/assets/icon.png?a=1&b=2"
        let fixture = Fixture(
            pages: ["https://example.com/": (finalPage, Data(html.utf8))],
            images: [iconURL: try png(width: 96, height: 96)]
        )
        let result = await SenderFavicon.fetch(domain: "example.com", pageHead: { await fixture.page($0) },
                                               download: { await fixture.image($0) })
        let data = try XCTUnwrap(result)
        let image = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let frame = try XCTUnwrap(CGImageSourceCreateImageAtIndex(image, 0, nil))
        XCTAssertEqual(frame.width, 64)
        XCTAssertEqual(frame.height, 64)
        let requests = await fixture.requests
        XCTAssertEqual(requests, ["https://example.com/", iconURL])
    }

    @MainActor
    func testMailDomainFallsBackToPublisherRootAfterAnUnsuitableDeclaredIcon() async throws {
        let finalPage = try XCTUnwrap(URL(string: "https://www.example.com/edition/"))
        let html = "<html><head><link rel='apple-touch-icon' href='/banner.png'></head></html>"
        let fixture = Fixture(
            pages: ["https://example.com/": (finalPage, Data(html.utf8))],
            images: [
                "https://www.example.com/banner.png": try png(width: 120, height: 24),
                "https://www.example.com/favicon.ico": try png(width: 32, height: 32)
            ]
        )
        let icon = await SenderFavicon.fetch(domain: "email.example.com", pageHead: { await fixture.page($0) },
                                             download: { await fixture.image($0) })
        XCTAssertNotNil(icon)
        let requests = await fixture.requests
        XCTAssertEqual(requests, [
            "https://email.example.com/", "https://email.example.com/favicon.ico", "https://example.com/",
            "https://www.example.com/banner.png", "https://www.example.com/favicon.ico"
        ])
    }

    @MainActor
    func testLiveNewYorkTimesSenderFavicon() async throws {
        guard ProcessInfo.processInfo.environment["PELICAN_LIVE_FAVICON_TEST"] == "1" else {
            throw XCTSkip("Set PELICAN_LIVE_FAVICON_TEST=1 for the public New York Times favicon check.")
        }
        let icon = await SenderFavicon.fetch(domain: "email.nytimes.com")
        let image = try XCTUnwrap(icon.flatMap { UIImage(data: $0) })
        let attachment = XCTAttachment(image: image)
        attachment.name = "NYT sender favicon"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func png(width: Int, height: Int) throws -> Data {
        let size = CGSize(width: width, height: height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.orange.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        return try XCTUnwrap(image.pngData())
    }

    private actor Fixture {
        let pages: [String: (url: URL, data: Data)]
        let images: [String: Data]
        private(set) var requests: [String] = []

        init(pages: [String: (url: URL, data: Data)], images: [String: Data]) {
            self.pages = pages
            self.images = images
        }

        func page(_ url: URL) -> (url: URL, data: Data)? {
            requests.append(url.absoluteString)
            return pages[url.absoluteString]
        }

        func image(_ url: URL) -> OfflinePageResource? {
            requests.append(url.absoluteString)
            return images[url.absoluteString].map { OfflinePageResource(data: $0, mimeType: "image/png") }
        }
    }
}
