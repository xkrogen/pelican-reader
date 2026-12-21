import XCTest
@testable import PelicanReader

@MainActor
final class LinkPreviewTests: XCTestCase {
    func testOnlyHostIsEmphasizedAndTrackingURLSurvives() {
        let url = URL(string: "https://example.org:443/news/example.org?source=" + String(repeating: "a", count: 500))!
        let address = LinkPreviewHeader.address(url)
        XCTAssertEqual(String(address.characters), url.absoluteString)
        let emphasis = address.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }
        XCTAssertEqual(emphasis.map { String(address[$0.range].characters) }, ["example.org"])
    }

    func testRetryOnlyForKnownPublisherArticleDestinations() throws {
        let publishers = [try XCTUnwrap(PublisherLogin(input: "www.example.org"))]
        XCTAssertTrue(CaptureBrowser.canRetry(URL(string: "https://news.example.org/article")!, publishers: publishers))
        for url in ["https://notexample.org/article", "https://example.org.evil.com/story",
                    "https://example.org/unsub", "http://example.org/story", "https://example.org/login"] {
            XCTAssertFalse(CaptureBrowser.canRetry(URL(string: url)!, publishers: publishers))
        }
    }

    func testPreviewDropsCampaignFieldsAndKeepsEncodedArticleKeys() {
        let url = URL(string: "https://news.example.org/story?utm_source=a&id=a%2Bb&id=4&tracking=123#section")!
        XCTAssertEqual(NewsletterImageRequest.previewTarget(url)?.absoluteString,
                       "https://news.example.org/story?id=a%2Bb&id=4")
    }

    func testTappedLinksPreserveTrackingRedirectsAndEncodedQueries() {
        let key = String(repeating: "aB0-", count: 40)
        let links = [
            "https://tracking.example.org/CL0/https:%2F%2Fnews.example.org%2Fstory/1/\(key)?uid=42&utm_source=mail&token=a%2Bb#section",
            "https://dispatch.example.org/f/a/fakeid~~/version~/\(key)~~?tracking_id=7&uid=2",
            "https://dispatch.example.org/f/settings/fakeid~~/version~/\(key)~~?token=a%2Bb&id=3"
        ]
        for link in links {
            let url = URL(string: link)!
            let expected = link.components(separatedBy: "#")[0]
            XCTAssertEqual(NewsletterImageRequest.previewTarget(url, allowArticleRedirects: true)?.absoluteString, expected)
            XCTAssertTrue(NewsletterImageRequest.isLivePreviewEligible(url))
        }
        XCTAssertNil(NewsletterImageRequest.previewTarget(URL(string: links[1])!))
        XCTAssertNil(NewsletterImageRequest.eligible(links[0]))
        let http = URL(string: "http://tracking.example.org/track?uid=4")!
        XCTAssertEqual(NewsletterImageRequest.previewTarget(http, allowArticleRedirects: true)?.absoluteString,
                       "https://tracking.example.org/track?uid=4")
    }

    func testTappedLinksStillRejectExplicitAccountActionsAndPrivateAddresses() {
        for link in ["https://news.example.org/unsubscribe", "https://news.example.org/reset?token=1",
                     "https://news.example.org/login", "https://news.example.org/?action=logout",
                     "https://127.0.0.1/story", "https://site.local/story"] {
            XCTAssertNil(NewsletterImageRequest.previewTarget(URL(string: link)!, allowArticleRedirects: true), link)
        }
    }

    func testPreviewDropsRecipientIdentifiersOnlyFromRecognizedNewsletterCampaign() {
        let article = URL(string: "https://news.example.org/story?campaign_id=10&id=20&instance_id=1&user%5Fid=recipient&regi_id=42")!
        XCTAssertEqual(NewsletterImageRequest.previewTarget(article)?.absoluteString, "https://news.example.org/story?id=20")
        let profile = URL(string: "https://news.example.org/profile?user_id=recipient")!
        XCTAssertNil(NewsletterImageRequest.previewTarget(profile))
    }

    func testTitleParsesEntitiesAndIgnoresScripts() {
        let html = "<head><script>var s = '<title>fake</title>';</script><title> Clouds  &amp;\n Sky </title></head>"
        XCTAssertEqual(LinkPreviewHeader.title(Data(html.utf8)), "Clouds & Sky")
        XCTAssertNil(LinkPreviewHeader.title(Data("<body>No title</body>".utf8)))
    }

    func testNoAutomaticPreviewForLocalOrAccountActionLinks() {
        for url in ["https://127.0.0.1/admin", "https://account@example.org",
                    "https://news.example.org/%75nsubscribe", "https://news.example.org/?action=logout",
                    "https://news.example.org/reset?token=1", "file:///private/file"] {
            XCTAssertNil(NewsletterImageRequest.previewTarget(URL(string: url)!))
        }
        let article = URL(string: "https://news.example.org/read?id=3")!
        XCTAssertEqual(NewsletterImageRequest.previewTarget(article), article)
    }
}
