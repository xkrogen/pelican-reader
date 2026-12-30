import Foundation
import Testing
import WebKit
@testable import PelicanReader

struct NewsletterPrototypeTests {
    private func encode(_ text: String) -> String {
        Data(text.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private func message(_ payload: [String: Any]) throws -> GmailMessage {
        let json = try JSONSerialization.data(withJSONObject: ["id": "message-1", "payload": payload])
        return try JSONDecoder().decode(GmailMessage.self, from: json)
    }

    @Test func inlineImageAndLinks() throws {
        let html = #"<p>Hello <a href="https://example.com/redirect?a=1&amp;b=2">read</a><img src="cid:logo"></p>"#
        let input = try message(["mimeType": "multipart/related", "headers": [["name": "Subject", "value": "Issue"]], "parts": [
            ["mimeType": "multipart/alternative", "parts": [
                ["mimeType": "text/plain", "body": ["data": encode("plain")]],
                ["mimeType": "text/html", "body": ["data": encode(html)]]]],
            ["mimeType": "image/png", "headers": [["name": "Content-ID", "value": "<logo>"]], "body": ["data": "aGVsbG8"]]
        ]])
        let result = try NewsletterContent(input).makeNewsletter(accountID: "test")
        let output = try #require(String(data: result.snapshot.data, encoding: .utf8))
        #expect(result.sourceID == "gmail:4:test:message-1")
        #expect(result.snapshot.title == "Issue")
        #expect(output.contains("data:image/png;base64,aGVsbG8="))
        #expect(output.contains(#"href="https://example.com/redirect?a=1&amp;b=2""#))
        #expect(output.contains("default-src 'none'"))
    }

    @Test func plainTextIsEscaped() throws {
        let input = try message(["mimeType": "text/plain", "body": ["data": encode("<hello> & goodbye")]])
        let result = try NewsletterContent(input).makeNewsletter(accountID: "test")
        let output = try #require(String(data: result.snapshot.data, encoding: .utf8))
        #expect(output.contains("<pre>&lt;hello&gt; &amp; goodbye</pre>"))
    }

    @Test func rejectsMalformedAndAttachmentOnly() throws {
        let malformed = try message(["mimeType": "text/html", "body": ["data": "!"]])
        #expect(throws: NewsletterImportError.self) { try NewsletterContent(malformed).makeNewsletter(accountID: "test") }
        let attachment = try message(["mimeType": "text/plain", "filename": "file.txt", "body": ["data": encode("attachment")]])
        #expect(throws: NewsletterImportError.self) { try NewsletterContent(attachment).makeNewsletter(accountID: "test") }
        let remoteBody = try message(["mimeType": "text/html", "body": ["attachmentId": "remote"]])
        #expect(throws: NewsletterImportError.self) { try NewsletterContent(remoteBody).makeNewsletter(accountID: "test") }
    }

    #if DEBUG
    @Test func syntheticSamplesAreStable() throws {
        let first = try NewsletterPrototype.samples()
        let second = try NewsletterPrototype.samples()
        #expect(first.count == 1)
        #expect(first.map(\.sourceID) == second.map(\.sourceID))
    }
    #endif
}

extension NewsletterPrototypeTests {
    @MainActor
    @Test func newsletterImagesReplayLocallyWithOriginalTextAndMetadata() async throws {
        let image = "https://photos.example.com/cover.png?width=600&fit=cover"
        let html = """
            <!doctype html><html lang="fr"><head><title>Marché</title>
            <style>.hero { background-image: url('\(image)') }</style></head>
            <style>@media (max-width: 600px) { .mobile { display: table-row !important } }</style>
            <body class="issue"><p>Le marché ouvre demain. 🚀</p>
            <picture><source srcset="https://photos.example.com/cover.png?width=600&amp;fit=cover 600w">
            <img id="cover" src="//photos.example.com/cover.png?width=600&amp;fit=cover" alt="Marché"></picture>
            <img id="lazy" data-src="https://photos.example.com/cover.png?width=600&amp;fit=cover" alt="Marché">
            <div style="display:none">
                <img id="alternate" src="https://photos.example.com/cover.png?width=600&amp;fit=cover">
                <img src="https://photos.example.com/hidden-only.png">
            </div>
            <table><tr class="mobile" style="display:none"><td><img id="mobile" src="https://photos.example.com/phone.png"></td></tr></table>
            <table id="banner" class="hero"><tr><td>Marché</td></tr></table>
            <img id="pixel" width="1" src="https://photos.example.com/unique.png">
            <img src="https://mail.example.com/track/open.gif">
            <img id="ad" src="https://liveintent.publisher.com/content/individual-creative.jpg" width="600">
            <img src="https://photos.example.com/cover.png?recipient_id=private">
            <img src="https://127.0.0.1/image.jpg">
            <a href="https://example.com/story?a=1&amp;b=2">Read the story</a>
            </body></html>
            """
        let body = ["mimeType": "text/html", "headers": [
            ["name": "Subject", "value": "Le Journal"],
            ["name": "From", "value": "=?UTF-8?Q?Le_Journal_du_March=C3=A9?= <newsletter@example.com>"]
        ], "body": ["data": encode(html)]] as [String: Any]
        let json = try JSONSerialization.data(withJSONObject: ["id": "issue", "internalDate": "1765987780000", "payload": body])
        let message = try JSONDecoder().decode(GmailMessage.self, from: json)
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAIAAAAmkwkpAAAAEElEQVR4nGNgYPiPhIjiAACOsw/xs6MvMwAAAABJRU5ErkJggg=="))
        let newsletter = try await NewsletterContent(message).makeOfflineNewsletter(accountID: "test", download: { url in
            #expect(url.absoluteString == image || url.absoluteString == "https://photos.example.com/phone.png")
            return OfflinePageResource(data: png, mimeType: "image/png")
        })
        let snapshot = newsletter.snapshot
        #expect(snapshot.readingMetadata?.sourceName == "Le Journal du Marché")
        #expect(snapshot.readingMetadata?.senderAddress == "newsletter@example.com")
        #expect(snapshot.readingMetadata?.withIcon(nil).withSenderDomain("example.com").senderAddress == "newsletter@example.com")
        #expect(snapshot.readingMetadata?.receivedAt == Date(timeIntervalSince1970: 1_765_987_780))
        #expect(snapshot.readingMetadata?.minutes == 1)
        #expect(snapshot.format == .webArchive)
        #expect(try OfflineDocument(snapshot: snapshot).resources.count == 2)

        let replay = OfflineReplay()
        replay.webView.frame.size = CGSize(width: 393, height: 852)
        var ready = false
        replay.onReady = { ready = true }
        try await replay.load(snapshot)
        for _ in 0..<100 {
            if ready { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(ready)
        let result = try await replay.webView.callAsyncJavaScript(
            #"""
            const cover = document.getElementById('cover');
            const lazy = document.getElementById('lazy');
            await Promise.all([cover.decode(), lazy.decode(), document.getElementById("mobile").decode()]);
            const background = new Image();
            background.src = getComputedStyle(document.getElementById('banner')).backgroundImage.slice(5, -2);
            await background.decode();
            return [cover.naturalWidth, lazy.naturalWidth, background.naturalWidth,
                document.body.innerText.includes('Le marché ouvre demain. 🚀'),
                document.body.classList.contains('issue'),
                document.querySelector('meta[name="viewport"]')?.content,
                document.querySelector('a')?.href,
                performance.getEntriesByType('resource').filter(entry => /^https?:/.test(entry.name)).length,
                !document.getElementById('pixel') && !document.getElementById('ad'),
                document.getElementById('alternate').src === lazy.src];
            """#,
            arguments: [:], in: nil, contentWorld: .defaultClient
        )
        let evidence = try #require(result as? [Any])
        #expect(evidence[0] as? Int == 4)
        #expect(evidence[1] as? Int == 4)
        #expect(evidence[2] as? Int == 4)
        #expect(evidence[3] as? Bool == true)
        #expect(evidence[4] as? Bool == true)
        #expect(evidence[5] as? String == "width=device-width, initial-scale=1")
        #expect(evidence[6] as? String == "https://example.com/story?a=1&b=2")
        #expect(evidence[7] as? Int == 0)
        #expect(evidence[8] as? Bool == true)
        #expect(evidence[9] as? Bool == true)
    }

    @Test func bareSenderAddressUsesReadableName() throws {
        for (from, expected) in [("mail@newsletter.nytimes.com", "The New York Times"),
                                 ("morgan.lee+reading@gmail.test", "Morgan Lee"),
                                 ("news@some-journal.co.uk", "Some Journal")] {
            let input = try message(["mimeType": "text/plain", "body": ["data": encode("Good morning")],
                                     "headers": [["name": "From", "value": from]]])
            let newsletter = try NewsletterContent(input).makeNewsletter(accountID: "test")
            #expect(newsletter.snapshot.readingMetadata?.sourceName == expected)
        }
    }

    @Test func privateAndSpecialAddressesAreExcluded() {
        #expect(NewsletterImageRequest.eligible("https://local-address.local/picture.png") == nil)
        #expect(NewsletterImageRequest.eligible("https://2130706433/picture.png") == nil)
        #expect(NewsletterImageRequest.eligible("https://[::ffff:7f00:1]/picture.png") == nil)
        #expect(NewsletterImageRequest.eligible("https://cdn.example.com:8080/picture.png") == nil)
        #expect(NewsletterImageRequest.eligible("https://name:key@cdn.example.com/picture.png") == nil)
        for bytes: [UInt8] in [[127, 0, 0, 1], [10, 0, 0, 1], [172, 16, 1, 1], [192, 168, 1, 1],
                               [169, 254, 1, 1], [100, 64, 1, 1], [224, 0, 0, 1]] {
            #expect(!NewsletterImageRequest.publicIPv4(bytes))
        }
        #expect(NewsletterImageRequest.publicIPv4([8, 8, 8, 8]))
        #expect(!NewsletterImageRequest.publicIPv6([0, 100, 255, 155, 0, 0, 0, 0, 0, 0, 0, 0, 192, 168, 1, 1]))
        #expect(!NewsletterImageRequest.publicIPv6([0xfe, 0x80] + Array(repeating: 0, count: 14)))
    }

    @Test func repeatedLargeInlineImageFitsSnapshotBudget() throws {
        let repeated = String(repeating: #"<img src="cid:large">"#, count: 20)
        let html = #"<img id="first" src="cid:large">"# + repeated + "<p>End of issue</p>"
        let input = try message(["mimeType": "multipart/related", "parts": [
            ["mimeType": "text/html", "body": ["data": encode(html)]],
            ["mimeType": "image/png", "headers": [["name": "Content-ID", "value": "<large>"]],
             "body": ["data": Data(repeating: 0x61, count: 600_000).base64EncodedString()]]
        ]])
        let snapshot = try NewsletterContent(input).makeNewsletter(accountID: "test").snapshot
        let output = try #require(String(data: snapshot.data, encoding: .utf8))
        #expect(snapshot.data.count < 4_010_000)
        #expect(output.contains(#"id="first" src="data:image/png;base64,"#))
        #expect(output.contains(#"<img src="cid:large">"#))
        #expect(output.contains("<p>End of issue</p>"))
    }

    @Test func invalidHTMLAndInlineImagesDoNotDiscardReadablePlainText() throws {
        let input = try message(["mimeType": "multipart/mixed", "parts": [
            ["mimeType": "text/html", "body": ["data": "!"]],
            ["mimeType": "image/png", "headers": [["name": "Content-ID", "value": "<invalid>"]], "body": ["data": "!"]],
            ["mimeType": "text/plain", "body": ["data": encode("Plain fallback")]]
        ]])
        let newsletter = try NewsletterContent(input).makeNewsletter(accountID: "test")
        let output = try #require(String(data: newsletter.snapshot.data, encoding: .utf8))
        #expect(output.contains("<pre>Plain fallback</pre>"))
    }

    @Test func legacyMIMECharsetAndEmptySubjectProduceReadableSnapshot() throws {
        let input = try message([
            "mimeType": "text/plain",
            "headers": [["name": "Content-Type", "value": "text/plain; charset=windows-1252"], ["name": "Subject", "value": " "]],
            "body": ["data": Data([0x80]).base64EncodedString()]
        ])
        let newsletter = try NewsletterContent(input).makeNewsletter(accountID: "test")
        let output = try #require(String(data: newsletter.snapshot.data, encoding: .utf8))
        #expect(output.contains("<pre>€</pre>"))
        #expect(newsletter.snapshot.title == "Newsletter")
    }

    @Test func plainTextHTTPLinksAreAvailableToReaderNavigation() throws {
        let input = try message([
            "mimeType": "text/plain",
            "body": ["data": encode("Read https://example.com/issue?a=1&b=2 today and mail editor@example.com.")]
        ])
        let newsletter = try NewsletterContent(input).makeNewsletter(accountID: "test")
        let output = try #require(String(data: newsletter.snapshot.data, encoding: .utf8))
        #expect(output.contains(#"<a href="https://example.com/issue?a=1&amp;b=2">"#))
        #expect(!output.contains("mailto:"))
    }

    @Test func sourceIDRoundTripsWithoutLosingAccountBoundaries() throws {
        let identity = GmailNewsletterID(accountID: "🍊:one", messageID: "message-1")
        #expect(GmailNewsletterID(sourceID: identity.sourceID) == identity)
        #expect(GmailNewsletterID(sourceID: "gmail:1:🍊:message-1") == nil)
        #expect(GmailNewsletterID(sourceID: "gmail:4:test:") == nil)
    }
}
