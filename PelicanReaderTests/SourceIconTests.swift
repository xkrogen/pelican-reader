import XCTest
import UIKit
import SwiftUI
import ImageIO
@testable import PelicanReader

final class SourceIconTests: XCTestCase {
    func testNormalizesLargeImageAndRejectsInvalidData() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 100)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        }
        let icon = try XCTUnwrap(SourceIcon.normalizedFavicon(try XCTUnwrap(image.pngData())))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(icon.data as CFData, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, 84)
        XCTAssertEqual(properties[kCGImagePropertyPixelHeight] as? Int, 42)
        XCTAssertNil(SourceIcon.normalizedFavicon(Data("not an image".utf8)))
    }

    @MainActor
    func testWebsiteFetchChoosesSharperIconAfterFirstSuccessfulDownload() async throws {
        let first = try XCTUnwrap(URL(string: "https://example.org/first.png"))
        let larger = try XCTUnwrap(URL(string: "https://example.org/favicon.ico"))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        func image(width: Int) throws -> Data {
            let size = CGSize(width: width, height: width)
            let rendered = UIGraphicsImageRenderer(size: size, format: format).image { context in
                UIColor.red.setFill()
                context.fill(CGRect(origin: .zero, size: size))
            }
            return try XCTUnwrap(rendered.pngData())
        }
        let images = [first: try image(width: 16), larger: try image(width: 96)]
        let result = await SourceIcon.fetch([first, larger], download: { url in
            images[url].map { OfflinePageResource(data: $0, mimeType: "image/png") }
        })
        XCTAssertEqual(result.flatMap(SourceIcon.cachedFavicon)?.resolution, 84)
    }

    @MainActor
    func testTransparentFaviconUsesWhiteTileEvenInDarkMode() throws {
        let icon = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(x: 8, y: 8, width: 8, height: 8))
        }
        let badge = SourceBadge(source: "Daily", icon: icon.pngData()).environment(\.colorScheme, .dark)
        let rendered = try XCTUnwrap(ImageRenderer(content: badge).cgImage)
        let bitmap = try XCTUnwrap(CGContext(data: nil, width: 42, height: 42, bitsPerComponent: 8,
            bytesPerRow: 42 * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.draw(rendered, in: CGRect(x: 0, y: 0, width: 42, height: 42))
        let bytes = try XCTUnwrap(bitmap.data).assumingMemoryBound(to: UInt8.self)
        func pixel(_ x: Int) -> [UInt8] {
            let start = (21 * 42 + x) * 4
            return (0..<4).map { bytes[start + $0] }
        }
        XCTAssertEqual(pixel(10), [255, 255, 255, 255])
        XCTAssertEqual(pixel(21), [0, 0, 0, 255])
    }

    func testLegacyMetadataDecodesWithoutIcon() throws {
        let metadata = try JSONDecoder().decode(PageReadingMetadata.self, from: Data("{}".utf8))
        XCTAssertNil(metadata.icon)
    }
}

extension SourceIconTests {
    func testSenderDomainUsesMailboxAndRejectsAmbiguousHeaders() {
        XCTAssertEqual(NewsletterContent.senderDomain("News <reader@NEWS.example.org>"), "news.example.org")
        XCTAssertEqual(NewsletterContent.senderDomain("reader@example.org"), "example.org")
        XCTAssertEqual(NewsletterContent.senderDomain("\"spoof@other.org\" <reader@example.org>"), "example.org")
        XCTAssertEqual(NewsletterContent.senderDomain("<reader@example.org>"), "example.org")
        for value in ["spoof@example.org <reader@localhost>", "reader@example.org, other@other.org", "reader@localhost", "reader@example.org>", ""] {
            XCTAssertNil(NewsletterContent.senderDomain(value), value)
        }
        XCTAssertNil(NewsletterContent.senderDomain(nil))
        XCTAssertNil(NewsletterContent.senderDomain(headers: [
            .init(name: "From", value: "a@example.org"), .init(name: "FROM", value: "b@example.com")
        ]))
    }

    func testSenderDomainMetadataSurvivesIconChanges() throws {
        let legacy = try JSONDecoder().decode(PageReadingMetadata.self, from: Data("{}".utf8))
        XCTAssertNil(legacy.senderDomain)
        let updated = legacy.withSenderDomain("example.org").withIcon(Data([1]))
        XCTAssertEqual(updated.senderDomain, "example.org")
        XCTAssertEqual(updated.withSenderDomain(nil).icon, Data([1]))
        XCTAssertEqual(try JSONDecoder().decode(PageReadingMetadata.self, from: JSONEncoder().encode(updated)), updated)
    }
}
