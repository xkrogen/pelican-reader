import WebKit
import XCTest
@testable import PelicanReader

final class WebCaptureTests: XCTestCase {
    @MainActor
    func testVisiblePaymentGatewayStopsRefetchDespiteLongArticleBehindIt() async throws {
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 393, height: 750))
        web.loadHTMLString("""
            <main data-campaign="ARTICLE_PAYWALL">
              <div role="dialog" aria-modal="true" id="gateway-content" aria-label="Continue reading">
                <button data-testid="onsite-messaging-unit-paymentOptionsV2">Continue to checkout</button>
              </div>
            </main>
            <article><p>\(String(repeating: "sample ", count: 200))</p></article>
            """, baseURL: nil)
        try await wait("load subscription gate") { !web.isLoading }
        let gate = try await CaptureAccessGate.detect(in: web)
        XCTAssertEqual(gate, .subscription)
    }

    @MainActor
    func testMalformedArchiveDoesNotSignalReady() async throws {
        let replay = OfflineReplay()
        replay.onReady = { XCTFail("Malformed bytes must never count as a successfully opened page.") }
        let url = try XCTUnwrap(URL(string: "https://example.invalid/article"))
        let snapshot = PageSnapshot(data: Data("invalid archive".utf8), originalURL: url,
                                    title: "Broken copy", format: .webArchive)
        do {
            try await replay.load(snapshot)
            XCTFail("Expected to reject malformed archive bytes.")
        } catch OfflineReadingError.corruptArchive {
            XCTAssertFalse(replay.webView.isLoading)
        }
    }

    @MainActor
    func testCapturedArticleAndReplayIsolation() async throws {
        let base = try await fixtureBase()
        let browser = CaptureBrowser(dataStore: .nonPersistent())
        browser.webView.frame.size = CGSize(width: 393, height: 852)
        // Run the JavaScript redirect in a visible browser, as in the app.
        let window = try XCTUnwrap(UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }.first)
        window.addSubview(browser.webView)
        defer { browser.webView.removeFromSuperview() }
        browser.navigate(to: base.appendingPathComponent("start"))
        try await wait("the server and client redirects") {
            !browser.isLoading && browser.currentURL?.path() == "/article"
        }
        XCTAssertNil(browser.errorMessage)
        let articleURL = try XCTUnwrap(URL(string: "/article?edition=evening#story", relativeTo: base)?.absoluteURL)
        XCTAssertEqual(browser.currentURL, articleURL)

        _ = try await javascript("document.querySelector('#reveal-detail').click()", in: browser.webView)
        let capture = try await browser.takeSnapshot()
        XCTAssertEqual(capture.originalURL, articleURL)
        XCTAssertEqual(capture.title, "The Last Light at Harbor Point")
        XCTAssertEqual(capture.readingMetadata?.publishedAt, ISO8601DateFormatter().date(from: "2026-10-14T12:00:00Z"))
        XCTAssertEqual(capture.readingMetadata?.minutes, 2)
        let text = try await javascript("document.querySelector('#story').innerText", in: browser.webView) as? String
        XCTAssertTrue(text?.contains("END OF ARTICLE · The last light remains on.") == true)
        XCTAssertTrue(text?.contains("Mara found a brass compass") == true)
        let liveWidth = try await javascript("document.querySelector('#hero-image').naturalWidth", in: browser.webView) as? Int
        XCTAssertGreaterThan(liveWidth ?? 0, 0)
        let amended = try addingReplayCanaries(to: capture, base: base)
        let snapshotFile = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: snapshotFile) }
        try JSONEncoder().encode(amended).write(to: snapshotFile, options: .atomic)
        let stored = try JSONDecoder().decode(PageSnapshot.self, from: Data(contentsOf: snapshotFile))
        browser.webView.stopLoading()

        // Prove that this simulator and WebKit can reach the monitored server.
        let beforeControl = try await fixtureHits(base)["/canary.png", default: 0]
        let control = WKWebView(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        control.loadHTMLString("<img src='/canary.png?positive-control'>", baseURL: base)
        try await wait("the positive control to hit the fixture server") {
            try await self.fixtureHits(base)["/canary.png", default: 0] > beforeControl
        }

        let replay = OfflineReplay()
        replay.webView.frame.size = browser.webView.frame.size
        var readyCount = 0
        var link: URL?
        replay.onReady = { readyCount += 1 }
        replay.onLink = { link = $0.url }
        let beforeReplay = try await fixtureHits(base)
        do {
            try await replay.load(stored)
        } catch {
            XCTFail("Could not start isolated replay: \(error)")
            return
        }
        try await wait("the offline document to finish") { readyCount == 1 }

        let replayText = try await javascript("document.querySelector('#story').innerText", in: replay.webView) as? String
        // WebKit versions differ on terminal line breaks in innerText after archive replay.
        // Compare every word and internal paragraph break in the rendered article.
        XCTAssertEqual(replayText?.trimmingCharacters(in: .newlines), text?.trimmingCharacters(in: .newlines))
        let replayWidth = try await javascript("document.querySelector('#hero-image').naturalWidth", in: replay.webView) as? Int
        XCTAssertEqual(replayWidth, liveWidth, "Expected the editorial image bytes from the archive.")
        let background = try await javascript("getComputedStyle(document.body).backgroundImage", in: replay.webView) as? String
        XCTAssertTrue(background?.contains("paper.svg") == true, "Expected the archived stylesheet.")
        if let background, background.contains("paper.svg") {
            let cssImage = try await replay.webView.callAsyncJavaScript(
                """
                const source = getComputedStyle(document.body).backgroundImage;
                const image = new Image();
                image.src = source.slice(5, -2);
                try { await image.decode(); } catch { return 0; }
                return image.naturalWidth;
                """,
                arguments: [:],
                in: nil,
                contentWorld: .defaultClient
            ) as? Int
            XCTAssertEqual(cssImage, 180, "Expected the archived CSS background image bytes.")
        }

        let scriptState = try await javascript("document.body.dataset.replayScriptRan ?? ''", in: replay.webView) as? String
        XCTAssertEqual(scriptState, "")
        _ = try await javascript("document.querySelector('#article-end').scrollIntoView()", in: replay.webView)
        let missingWidth = try await javascript("document.querySelector('#missing-eager').naturalWidth", in: replay.webView) as? Int
        XCTAssertEqual(missingWidth, 0, "A resource missing from the archive must stay unavailable.")
        _ = try await javascript("document.querySelector('#related-link').click()", in: replay.webView)
        try await wait("the saved link to reach the app") { link != nil }
        XCTAssertEqual(
            link,
            URL(string: "/related/shore?edition=evening&source=harbor#field-notes", relativeTo: base)?.absoluteURL
        )
        try await Task.sleep(for: .milliseconds(400))
        let afterReplay = try await fixtureHits(base)
        XCTAssertEqual(afterReplay, beforeReplay, "Replay contacted the fixture server.")
        XCTAssertEqual(readyCount, 1)
    }

    @MainActor
    func testFeatureWithCDNAndGeneratedStylesKeepsItsLayoutOffline() async throws {
        let base = try await fixtureBase()
        let url = base.appending(path: "feature")
        let browser = CaptureBrowser(dataStore: .nonPersistent())
        browser.webView.frame.size = CGSize(width: 393, height: 852)
        browser.navigate(to: url)
        try await wait("the feature and its stylesheet") { !browser.isLoading && browser.currentURL == url }
        XCTAssertNil(browser.errorMessage)
        let layout = """
            (() => {
                const style = getComputedStyle(document.querySelector('figure.chart'));
                return [style.display, style.paddingLeft];
            })()
            """
        let live = try await javascript(layout, in: browser.webView) as? [String]
        XCTAssertEqual(live, ["grid", "42px"])

        let snapshot = try await browser.takeSnapshot()
        XCTAssertNil(snapshot.interactive, "The same-origin bundle cannot serve the feature stylesheet.")
        browser.webView.stopLoading()
        // The fixture counters are shared with other WebKit views. Start measuring
        // once they settle, then keep checking every path for requests during replay.
        var beforeReplay = try await fixtureHits(base)
        var unchangedSince = ContinuousClock.now
        try await wait("fixture requests to settle before replay") {
            let hits = try await self.fixtureHits(base)
            if hits != beforeReplay {
                beforeReplay = hits
                unchangedSince = .now
            }
            return ContinuousClock.now - unchangedSince >= .milliseconds(400)
        }

        let replay = OfflineReplay()
        replay.webView.frame = browser.webView.frame
        var loaded = false
        replay.onReady = { loaded = true }
        try await replay.load(snapshot)
        try await wait("the feature archive to load") { loaded }
        let offline = try await javascript(layout, in: replay.webView) as? [String]
        XCTAssertEqual(offline, live)
        let afterReplay = try await fixtureHits(base)
        XCTAssertEqual(afterReplay, beforeReplay)
    }

    @MainActor
    func testPrintOnlyCDNStylesheetAllowsInteractiveReplay() async throws {
        let base = try await fixtureBase()
        let url = base.appending(path: "feature").appending(queryItems: [.init(name: "media", value: "print")])
        let browser = CaptureBrowser(dataStore: .nonPersistent())
        browser.webView.frame.size = CGSize(width: 393, height: 852)
        browser.navigate(to: url)
        try await wait("the feature with its print stylesheet") { !browser.isLoading && browser.currentURL == url }
        XCTAssertNil(browser.errorMessage)

        let snapshot = try await browser.takeSnapshot()
        let bundle = try XCTUnwrap(snapshot.interactive, "The print stylesheet is inactive in the reader.")
        let beforeReplay = try await fixtureHits(base)
        let replay = InteractiveOfflineReplay(originalURL: url)
        defer { replay.stop() }
        replay.webView.frame = browser.webView.frame
        var loaded = false
        replay.onReady = { loaded = true }
        try await replay.load(bundle)
        try await wait("the interactive feature to load") { loaded }
        _ = try await javascript("document.querySelector('button').click()", in: replay.webView)
        let label = try await javascript("document.querySelector('button').textContent", in: replay.webView) as? String
        XCTAssertEqual(label, "Hide key")
        let afterReplay = try await fixtureHits(base)
        XCTAssertEqual(afterReplay, beforeReplay)
    }

    @MainActor
    func testImportedNewsletterReplayNeverRequestsTrackingImage() async throws {
        let base = try await fixtureBase()
        let tracker = base.appending(path: "newsletter-tracker-\(UUID().uuidString).png")
        let html = """
        <a href="https://tracking.example.org/f/opaque~~?uid=42"><img alt="Photo"><p>Photo credit</p></a>
        <a href="https://tracking.example.org/f/opaque~~?uid=420"><h3>Wrong story</h3></a>
        <a href="https://tracking.example.org/f/opaque~~?uid=42"><h3 hidden>Hidden story</h3><h3>Wind &amp; <em>Water</em></h3><p>Summary</p></a>
        <a href="https://example.org/short">Read the full story</a>
        <a aria-label="Read more" href="https://example.org/feature">A day at sea</a>
        <p id="issue-body">This week's newsletter</p>
        <img id="tracker" src="\(tracker.absoluteString)" width="1" height="1">
        """
        let control = WKWebView(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        control.loadHTMLString(html, baseURL: base)
        try await wait("the live newsletter control to request its tracking image") {
            let hits = try await self.fixtureHits(base)
            return !control.isLoading && hits[tracker.path(), default: 0] > 0
        }

        let payload: [String: Any] = [
            "id": "fixture",
            "payload": ["mimeType": "text/html", "body": ["data": Data(html.utf8).base64EncodedString()]]
        ]
        let message = try JSONDecoder().decode(GmailMessage.self, from: JSONSerialization.data(withJSONObject: payload))
        let newsletter = try NewsletterContent(message).makeNewsletter(accountID: "fixture")
        let beforeReplay = try await fixtureHits(base)[tracker.path(), default: 0]

        let replay = OfflineReplay()
        replay.webView.frame = control.frame
        var loaded = false
        replay.onReady = { loaded = true }
        try await replay.load(newsletter.snapshot)
        try await wait("the imported newsletter to finish") { loaded }
        let body = try await javascript("document.querySelector('#issue-body').textContent", in: replay.webView) as? String
        XCTAssertEqual(body, "This week's newsletter")
        var selection: ReaderLink?
        replay.onLink = { selection = $0 }
        for index in [0, 2, 3, 4] {
            selection = nil
            _ = try await javascript("document.links[\(index)].click()", in: replay.webView)
            try await wait("preview selection") { selection != nil }
            if index == 4 {
                XCTAssertEqual(selection?.headline, "A day at sea")
            } else if index == 3 {
                XCTAssertNil(selection?.headline)
            } else {
                XCTAssertEqual(selection?.url.absoluteString, "https://tracking.example.org/f/opaque~~?uid=42")
                XCTAssertEqual(selection?.headline, "Wind & Water")
            }
        }
        let afterReplay = try await fixtureHits(base)[tracker.path(), default: 0]
        XCTAssertEqual(afterReplay, beforeReplay, "Replaying an imported newsletter requested its tracking image.")
    }

    @MainActor
    func testQueuedCaptureFollowsScriptRedirectAfterReconnect() async throws {
        let base = try await fixtureBase()
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(metadataDirectory: directory.appending(path: "meta"),
                                     snapshotDirectory: directory.appending(path: "cache"))
        let id = try store.saveLink(base.appending(path: "start"))
        let queue = CaptureQueue(networkAvailable: false)
        queue.enqueueInbox(in: store)
        XCTAssertEqual(queue.states[id], .waitingForConnection)
        queue.setNetworkAvailable(true, in: store)
        let deadline = ContinuousClock.now + .seconds(50)
        while queue.states[id] != nil, ContinuousClock.now < deadline {
            if case .failed(let message) = queue.states[id] { return XCTFail(message) }
            try await Task.sleep(for: .milliseconds(100))
        }
        let copy = try XCTUnwrap(store.readSnapshot(for: id))
        XCTAssertEqual(copy.originalURL.path, "/article")
        XCTAssertEqual(copy.title, "The Last Light at Harbor Point")
    }

    @MainActor
    func testQueuedCaptureReusesPublisherSessionAndKeepsResponsiveAndLazyImages() async throws {
        let base = try await fixtureBase()
        let trial = [URLQueryItem(name: "trial", value: UUID().uuidString.lowercased())]
        let protectedURL = base.appending(path: "session/article").appending(queryItems: trial)

        let signedOut = CaptureBrowser(dataStore: .nonPersistent())
        signedOut.navigate(to: protectedURL)
        try await wait("the signed-out response") { !signedOut.isLoading && signedOut.errorMessage != nil }
        XCTAssertTrue(signedOut.errorMessage?.contains("Sign in") == true)
        do {
            _ = try await signedOut.takeSnapshot()
            XCTFail("A denied page must never replace an article snapshot.")
        } catch {
            XCTAssertFalse(signedOut.isLoading)
        }

        let loginPage = base.appending(path: "session/login").appending(queryItems: trial)
        do {
            let signedIn = CaptureBrowser()
            signedIn.webView.frame.size = CGSize(width: 393, height: 852)
            signedIn.navigate(to: loginPage)
            try await wait("the synthetic login") { !signedIn.isLoading && signedIn.currentURL == loginPage }
            XCTAssertNil(signedIn.errorMessage)

            signedIn.navigate(to: protectedURL)
            try await wait("the signed-in article") { !signedIn.isLoading && signedIn.currentURL == protectedURL }
            _ = try await signedIn.takeSnapshot()
            let lazySource = try await javascript("document.querySelector('#lazy-detail').getAttribute('src') ?? ''",
                                                  in: signedIn.webView) as? String
            XCTAssertEqual(lazySource, "", "Manual capture must leave the page's scroll position alone.")
        }

        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let metadata = directory.appending(path: "metadata")
        let cache = directory.appending(path: "cache")
        let store = try LibraryStore(metadataDirectory: metadata, snapshotDirectory: cache)
        let id = try store.saveLink(protectedURL)
        let article = try XCTUnwrap(store.articles.first)
        let queue = CaptureQueue()
        queue.enqueue(article, in: store)
        try await wait("the queued capture") { store.isCached(id) || !queue.states.keys.contains(id) }
        XCTAssertNil(queue.states[id])

        let reopened = try LibraryStore(metadataDirectory: metadata, snapshotDirectory: cache)
        let snapshot = try XCTUnwrap(reopened.readSnapshot(for: id))
        XCTAssertEqual(snapshot.originalURL, protectedURL)
        XCTAssertEqual(snapshot.title, "The Last Light at Harbor Point")

        let replay = OfflineReplay()
        replay.webView.frame.size = CGSize(width: 393, height: 852)
        var ready = false
        replay.onReady = { ready = true }
        try await replay.load(snapshot)
        try await wait("queued snapshot replay") { ready }
        let image = try await javascript("document.querySelector('#hero-image').naturalWidth", in: replay.webView) as? Int
        XCTAssertGreaterThan(image ?? 0, 0, "The queue must archive the responsive candidate needed by the reader.")
        let lazyImage = try await javascript("document.querySelector('#lazy-detail').naturalWidth", in: replay.webView) as? Int
        XCTAssertGreaterThan(lazyImage ?? 0, 0, "The queue must archive images the page loads after scrolling.")
    }

    @MainActor
    func testRedirectedHTTP200GateRetriesForOpenAndQueuedSave() async throws {
        let base = try await fixtureBase()
        let trial = URLQueryItem(name: "trial", value: UUID().uuidString.lowercased())
        let gate = URLQueryItem(name: "mode", value: "gate")
        let login = base.appending(path: "session/index").appending(queryItems: [trial])
        let resolved = base.appending(path: "session/article").appending(queryItems: [trial, gate])
        let wrapper = try XCTUnwrap(URL(string: "http://localhost:8765/session/redirect")).appending(queryItems: [trial, gate])
        let publisher = try XCTUnwrap(PublisherLogin(input: "127.0.0.1"))

        let signedIn = CaptureBrowser()
        signedIn.webView.frame.size = CGSize(width: 393, height: 852)
        signedIn.navigate(to: login)
        try await wait("the fixture's first-party sign-in") { !signedIn.isLoading && signedIn.currentURL == login }

        let path = resolved.path()
        let beforeOpen = try await fixtureHits(base)[path, default: 0]
        let browser = CaptureBrowser()
        browser.webView.frame.size = CGSize(width: 393, height: 852)
        browser.navigate(to: wrapper, readerPublishers: [publisher])
        try await wait("open after the publisher redirect") { !browser.isLoading }
        let afterOpen = try await fixtureHits(base)[path, default: 0]
        XCTAssertEqual(afterOpen - beforeOpen, 2, "A visible HTTP 200 access gate should be retried once.")
        XCTAssertEqual(browser.currentURL, resolved)
        XCTAssertEqual(browser.currentTitle, "The Last Light at Harbor Point")

        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(metadataDirectory: directory.appending(path: "metadata"),
                                     snapshotDirectory: directory.appending(path: "cache"))
        try store.rememberPublisher(publisher)
        let id = try store.saveLink(wrapper)
        let article = try XCTUnwrap(store.articles.first)
        let queue = CaptureQueue()
        queue.enqueue(article, in: store)
        try await wait("offline capture of the same article") { store.isCached(id) || !queue.states.keys.contains(id) }
        XCTAssertNil(queue.states[id])
        let snapshot = try XCTUnwrap(store.readSnapshot(for: id))
        XCTAssertEqual(snapshot.originalURL, browser.currentURL)
        XCTAssertEqual(snapshot.title, browser.currentTitle)
        let afterSave = try await fixtureHits(base)[path, default: 0]
        XCTAssertEqual(afterSave - afterOpen, 2, "Queued capture should make the same single retry as Open.")
    }

    @MainActor
    func testHTTP200SubscriptionTeaserCannotBecomeTheFirstOfflineCopy() async throws {
        let base = try await fixtureBase()
        let url = base.appending(path: "access/teaser")
        let (_, response) = try await URLSession.shared.data(from: url)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)

        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(metadataDirectory: directory.appending(path: "metadata"),
                                     snapshotDirectory: directory.appending(path: "cache"))
        let id = try store.saveLink(url)
        let article = try XCTUnwrap(store.articles.first)
        let queue = CaptureQueue()
        queue.enqueue(article, in: store)
        try await wait("the first capture to finish") {
            if case .failed = queue.states[id] { return true }
            return store.isCached(id)
        }
        guard case let .failed(message) = queue.states[id] else {
            return XCTFail("Expected the queue to reject the subscriber teaser.")
        }
        XCTAssertTrue(message.contains("subscription"))
        XCTAssertFalse(store.isCached(id))
        XCTAssertNil(try store.readSnapshot(for: id))
        XCTAssertEqual(store.articles.first?.title, article.title)
    }

    @MainActor
    func testLateSignInDialogBlocksCaptureEvenWithArticleProseBehindIt() async throws {
        let browser = try await loadAccessFixture("overlay")
        do {
            _ = try await browser.takeSnapshot(warmupLazyMedia: true)
            XCTFail("Expected capture to reject the blocking dialog.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Sign in on the website"))
        }
    }

    @MainActor
    func testEmbeddedRegistrationWallBlocksCaptureFromBrowser() async throws {
        for path in ["embedded-gate", "embedded-gateway"] {
            let browser = try await loadAccessFixture(path)
            do {
                _ = try await browser.takeSnapshot()
                XCTFail("Expected capture to reject the embedded registration wall at \(path).")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("Sign in on the website"))
            }
        }
    }

    @MainActor
    func testOptionalEmbeddedAccountOfferStillAllowsCapture() async throws {
        let browser = try await loadAccessFixture("embedded-offer")
        let snapshot = try await browser.takeSnapshot()
        let archived = try OfflineDocument(snapshot: snapshot)
        XCTAssertTrue(archived.markup.contains("The last light remains on."))
    }

    @MainActor
    func testVisiblePasswordFormBlocksCapture() async throws {
        let browser = try await loadAccessFixture("login")
        do {
            _ = try await browser.takeSnapshot()
            XCTFail("Expected capture to reject the sign-in form.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Sign in on the website"))
        }
    }

    @MainActor
    func testPublisherProseFooterAndHiddenGateStillAllowCapture() async throws {
        let browser = try await loadAccessFixture("editorial")
        let snapshot = try await browser.takeSnapshot()
        XCTAssertEqual(snapshot.title, "The Last Light at Harbor Point")
        let archived = try OfflineDocument(snapshot: snapshot)
        XCTAssertTrue(archived.markup.contains("The last light remains on."))
    }

    @MainActor
    func testNewsletterOfferInDialogStillAllowsCaptureOfShortArticle() async throws {
        let browser = try await loadAccessFixture("newsletter-offer")
        let snapshot = try await browser.takeSnapshot()
        let archived = try OfflineDocument(snapshot: snapshot)
        XCTAssertTrue(archived.markup.contains("The morning ferry was delayed by the fog"))
    }

    @MainActor
    private func loadAccessFixture(_ path: String) async throws -> CaptureBrowser {
        let base = try await fixtureBase()
        let url = base.appending(path: "access").appending(path: path)
        let browser = CaptureBrowser(dataStore: .nonPersistent())
        browser.webView.frame.size = CGSize(width: 393, height: 852)
        browser.navigate(to: url)
        try await wait("the access fixture to load") { !browser.isLoading && browser.currentURL == url }
        XCTAssertNil(browser.errorMessage)
        return browser
    }

    private func fixtureBase() async throws -> URL {
        let base = try XCTUnwrap(URL(string: "http://127.0.0.1:8765"))
        guard let (_, response) = try? await URLSession.shared.data(from: base.appending(path: "health")),
              (response as? HTTPURLResponse)?.statusCode == 200
        else { throw XCTSkip("Start Scripts/fixture_server.py to run the WebKit integration test.") }
        return base
    }

    @MainActor
    private func wait(_ description: String, until predicate: () async throws -> Bool) async throws {
        // A cold WebContent process can take the first eight seconds on CI.
        let deadline = ContinuousClock.now + .seconds(25)
        while ContinuousClock.now < deadline {
            if try await predicate() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("Timed out waiting for \(description).")
        throw CocoaError(.fileReadUnknown)
    }

    @MainActor
    private func javascript(_ script: String, in view: WKWebView) async throws -> Any? {
        try await view.evaluateJavaScript(script, in: nil, contentWorld: .defaultClient)
    }

    private func fixtureHits(_ base: URL) async throws -> [String: Int] {
        struct Hits: Decodable { let paths: [String: Int] }
        let (data, _) = try await URLSession.shared.data(from: base.appendingPathComponent("hits"))
        let paths = try JSONDecoder().decode(Hits.self, from: data).paths
        return paths.filter { !["/hits", "/health", "/reset"].contains($0.key) }
    }

    private func addingReplayCanaries(to snapshot: PageSnapshot, base: URL) throws -> PageSnapshot {
        let plist = try PropertyListSerialization.propertyList(from: snapshot.data, options: [], format: nil)
        var archive = try XCTUnwrap(plist as? [String: Any])
        var main = try XCTUnwrap(archive["WebMainResource"] as? [String: Any])
        let data = try XCTUnwrap(main["WebResourceData"] as? Data)
        let html = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(html.contains("</body>"))
        let content = """
            <img id="missing-eager" src="\(base)/canary.png?uncaptured">
            <img id="missing-lazy" loading="lazy" src="\(base)/canary.png?lazy">
            <iframe src="\(base)/canary?frame"></iframe>
            <script>document.body.dataset.replayScriptRan = 'yes'; fetch('/canary?script');</script>
            </body>
            """
        main["WebResourceData"] = Data(html.replacingOccurrences(of: "</body>", with: content).utf8)
        archive["WebMainResource"] = main
        let amended = try PropertyListSerialization.data(fromPropertyList: archive, format: .binary, options: 0)
        return PageSnapshot(data: amended, originalURL: snapshot.originalURL, title: snapshot.title, format: snapshot.format)
    }
}
