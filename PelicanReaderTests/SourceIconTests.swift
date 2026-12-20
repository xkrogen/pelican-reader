import XCTest
import UIKit
import ImageIO
@testable import PelicanReader

final class SourceIconTests: XCTestCase {
    func testNormalizesLargeImageAndRejectsInvalidData() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 100)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        }
        let icon = try XCTUnwrap(SourceIcon.normalized(try XCTUnwrap(image.pngData())))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(icon as CFData, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertLessThanOrEqual(try XCTUnwrap(properties[kCGImagePropertyPixelWidth] as? Int), 64)
        XCTAssertLessThanOrEqual(try XCTUnwrap(properties[kCGImagePropertyPixelHeight] as? Int), 64)
        XCTAssertNil(SourceIcon.normalized(Data("not an image".utf8)))
    }

    func testLegacyMetadataDecodesWithoutIcon() throws {
        let metadata = try JSONDecoder().decode(PageReadingMetadata.self, from: Data("{}".utf8))
        XCTAssertNil(metadata.icon)
    }
}

extension SourceIconTests {
    @MainActor
    func testNewsletterUsesOnlyLabeledDownloadedLogo() async throws {
        let png = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 72, height: 72)).image { context in
            UIColor.orange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 72, height: 72))
        }.pngData())
        let url = URL(string: "https://news.example.org/photo.png")!
        for label in ["Publication logo", "Cover photo"] {
            let html = "<html><body><img alt='\(label)' src='\(url.absoluteString)'></body></html>"
            let page = PageSnapshot(data: Data(html.utf8), originalURL: url, title: "Daily", format: .html,
                                    readingMetadata: .init(publishedAt: nil, text: "News", sourceName: "Daily"))
            let captured = try await NewsletterOfflineImages.capture(in: page, download: { requested in
                requested == url ? OfflinePageResource(data: png, mimeType: "image/png") : nil
            })
            XCTAssertEqual(captured.format, .webArchive)
            XCTAssertEqual(captured.readingMetadata?.icon != nil, label == "Publication logo")
        }
    }
}
