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
        XCTAssertEqual(SenderFavicon.homepages(for: "email.co.uk").map(\.absoluteString), [
            "https://email.co.uk/", "https://www.email.co.uk/"
        ])
        XCTAssertEqual(SenderFavicon.homepages(for: "news.example.ai").map(\.absoluteString), [
            "https://news.example.ai/", "https://example.ai/", "https://www.example.ai/"
        ])
        for host in ["press.example.com", "news.com.ai", "news.org.ai", "mail.github.io", "newsletter.blogspot.com", "mail.substack.com"] {
            XCTAssertEqual(SenderFavicon.homepages(for: host).map(\.absoluteString), ["https://\(host)/"])
        }
        for address in ["reader@example.com", "example.com:443", "example.com/news", "example.com?recipient=1", "127.0.0.1"] {
            XCTAssertTrue(SenderFavicon.homepages(for: address).isEmpty)
        }
    }

    func testPublisherHostMatchesCommonWebsiteAndMailAliases() {
        XCTAssertEqual(SenderFavicon.publisherHost(for: "WWW.Example.COM"), "example.com")
        XCTAssertEqual(SenderFavicon.publisherHost(for: "email.example.com"), "example.com")
        XCTAssertEqual(SenderFavicon.publisherHost(for: "news.example.co.uk"), "example.co.uk")
        for host in ["press.example.com", "news.com.ai", "mail.substack.com", "news.team.substack.com"] {
            XCTAssertEqual(SenderFavicon.publisherHost(for: host), host)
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
            images: [iconURL: try png(width: 96, height: 96, transparent: true)]
        )
        let result = await SenderFavicon.fetch(domain: "example.com", pageHead: { await fixture.page($0) },
                                               download: { await fixture.image($0) })
        let data = try XCTUnwrap(result)
        let image = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let frame = try XCTUnwrap(CGImageSourceCreateImageAtIndex(image, 0, nil))
        XCTAssertEqual(frame.width, 84)
        XCTAssertEqual(frame.height, 84)
        let requests = await fixture.requests
        XCTAssertEqual(requests, ["https://example.com/", iconURL])
    }

    @MainActor
    func testRanksAllDeclarationsAndUsesDecodedResolution() async throws {
        let page = try XCTUnwrap(URL(string: "https://example.com/"))
        let html = """
        <html><head>
          <link rel="icon" href="/small.png" sizes="16x16">
          <link rel="icon" href="/medium.png" sizes="32x32">
          <link rel="icon" href="/misleading.png" sizes="256x256">
          <link rel="icon" href="/large.png" sizes="64x64">
        </head></html>
        """
        let fixture = Fixture(pages: [page.absoluteString: (page, Data(html.utf8))], images: [
            "https://example.com/small.png": try png(width: 16, height: 16),
            "https://example.com/medium.png": try png(width: 32, height: 32),
            "https://example.com/misleading.png": try png(width: 16, height: 16),
            "https://example.com/large.png": try png(width: 96, height: 96, transparent: true)
        ])
        let result = await SenderFavicon.fetch(domain: "example.com", pageHead: { await fixture.page($0) },
                                               download: { await fixture.image($0) })
        XCTAssertEqual(result.flatMap(SourceIcon.cachedFavicon)?.resolution, 84)
        let requests = await fixture.requests
        XCTAssertEqual(requests, [page.absoluteString, "https://example.com/misleading.png", "https://example.com/large.png"])
    }

    @MainActor
    func testContinuesPastLargeOpaqueTouchIconForDetailedTransparentFavicon() async throws {
        let page = try XCTUnwrap(URL(string: "https://example.com/"))
        let html = """
        <html><head>
          <link rel="apple-touch-icon" href="/touch.png" sizes="180x180">
          <link rel="icon" href="/glyph.png" sizes="32x32">
        </head></html>
        """
        let fixture = Fixture(pages: [page.absoluteString: (page, Data(html.utf8))], images: [
            "https://example.com/touch.png": try png(width: 180, height: 180),
            "https://example.com/glyph.png": try png(width: 32, height: 32, transparent: true),
            "https://example.com/favicon.ico": try png(width: 16, height: 16, transparent: true)
        ])
        let result = await SenderFavicon.fetch(domain: "example.com", pageHead: { await fixture.page($0) },
                                               download: { await fixture.image($0) })
        let icon = try XCTUnwrap(result.flatMap(SourceIcon.cachedFavicon))
        XCTAssertEqual(icon.resolution, 32)
        XCTAssertTrue(icon.hasTransparentBackground)
    }

    @MainActor
    func testICOUsesHighestResolutionFrame() throws {
        let frames = try [16, 64, 96].map { (size: $0, png: try png(width: $0, height: $0)) }
        var ico = Data([0, 0, 1, 0, UInt8(frames.count), 0])
        var offset = 6 + frames.count * 16
        for frame in frames {
            ico.append(contentsOf: [UInt8(frame.size), UInt8(frame.size), 0, 0, 1, 0, 32, 0])
            for value in [frame.png.count, offset] {
                var littleEndian = UInt32(value).littleEndian
                withUnsafeBytes(of: &littleEndian) { ico.append(contentsOf: $0) }
            }
            offset += frame.png.count
        }
        for frame in frames { ico.append(frame.png) }
        let source = try XCTUnwrap(CGImageSourceCreateWithData(ico as CFData, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 3)
        XCTAssertEqual(SourceIcon.normalizedFavicon(ico)?.resolution, 84)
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
        XCTAssertEqual(icon.flatMap(SourceIcon.cachedFavicon)?.resolution, 32)
        let requests = await fixture.requests
        XCTAssertEqual(requests, [
            "https://email.example.com/", "https://email.example.com/favicon.ico", "https://example.com/",
            "https://www.example.com/banner.png", "https://www.example.com/favicon.ico", "https://www.example.com/"
        ])
    }

    @MainActor
    func testStalledBareDomainLeavesTimeForWWWRedirect() async throws {
        let publisher = try XCTUnwrap(URL(string: "https://publisher.example.org/"))
        let html = "<html><head><link rel='icon' href='/icon.png'></head></html>"
        let fixture = Fixture(
            pages: ["https://www.example.com/": (publisher, Data(html.utf8))],
            images: ["https://publisher.example.org/icon.png": try png(width: 48, height: 48)]
        )
        let result = await SenderFavicon.fetch(domain: "example.com", pageHead: { page in
            if page.host == "example.com" {
                try? await Task.sleep(for: .seconds(30))
                return nil
            }
            return await fixture.page(page)
        }, download: { await fixture.image($0) })
        XCTAssertNotNil(result)
        let requests = await fixture.requests
        XCTAssertEqual(requests, ["https://www.example.com/", "https://publisher.example.org/icon.png",
                                  "https://publisher.example.org/favicon.ico"])
    }

    @MainActor
    func testRedirectToFinalHostKeepsRemainingIconBudget() async throws {
        let publisher = try XCTUnwrap(URL(string: "https://www.example.com/"))
        let png = try png(width: 32, height: 32)
        let result = await SenderFavicon.fetch(domain: "example.com", pageHead: { _ in
            try? await Task.sleep(for: .seconds(1))
            return (publisher, Data("<html><head></head></html>".utf8))
        }, download: { url in
            guard url.host == publisher.host else { return nil }
            try? await Task.sleep(for: .milliseconds(2400))
            return OfflinePageResource(data: png, mimeType: "image/png")
        })
        XCTAssertNotNil(result)
    }

    @MainActor
    func testLivePublisherFavicons() async throws {
        guard ProcessInfo.processInfo.environment["PELICAN_LIVE_FAVICON_TEST"] == "1" else {
            throw XCTSkip("Set PELICAN_LIVE_FAVICON_TEST=1 for live publisher favicon checks.")
        }
        for domain in ["email.nytimes.com", "tldrnewsletter.com", "news.codenewsletter.ai"] {
            let icon = await SenderFavicon.fetch(domain: domain)
            guard let image = icon.flatMap({ UIImage(data: $0) }) else {
                XCTFail("No favicon from \(domain)")
                continue
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = domain
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    @MainActor
    func testLiveParentDataFaviconResolution() async throws {
        guard ProcessInfo.processInfo.environment["PELICAN_LIVE_FAVICON_TEST"] == "1" else {
            throw XCTSkip("Set PELICAN_LIVE_FAVICON_TEST=1 for live publisher favicon checks.")
        }
        let result = await SenderFavicon.fetch(domain: "email.parentdata.org")
        let icon = try XCTUnwrap(result)
        XCTAssertEqual(SourceIcon.cachedFavicon(icon)?.resolution, 84)
        let attachment = XCTAttachment(image: try XCTUnwrap(UIImage(data: icon)))
        attachment.name = "ParentData sender favicon"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func png(width: Int, height: Int, transparent: Bool = false) throws -> Data {
        let size = CGSize(width: width, height: height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.orange.setFill()
            let bounds = CGRect(origin: .zero, size: size)
            context.fill(transparent ? bounds.insetBy(dx: size.width / 4, dy: size.height / 4) : bounds)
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
