import WebKit
import XCTest
@testable import PelicanReader

final class InteractiveOfflineTests: XCTestCase {
    @MainActor
    func testSavedScriptsAndWorkerRunWithRequestsBlocked() async throws {
        let canaryServer = try XCTUnwrap(URL(string: "http://127.0.0.1:8765"))
        let health = try? await URLSession.shared.data(from: canaryServer.appending(path: "health"))
        guard (health?.1 as? HTTPURLResponse)?.statusCode == 200 else {
            throw XCTSkip("Start Scripts/fixture_server.py for the reachable network canary.")
        }
        let canary = canaryServer.appending(path: "canary.png")
        _ = try await URLSession.shared.data(from: canary)
        let before = try await hits(on: canaryServer)
        XCTAssertGreaterThan(before, 0)

        let bundle = OfflinePageBundle(entryPath: "/article", resources: [
            "/article": OfflinePageResource(data: Data("""
                <!doctype html><body data-worker="pending">
                <script src="/main.js"></script>
                <img src="\(canary.absoluteString)?image" alt="">
                </body>
                """.utf8), mimeType: "text/html"),
            "/main.js": OfflinePageResource(data: Data("""
                const worker = new Worker(new URL("/worker.js", location.origin));
                worker.onmessage = event => document.body.dataset.worker = event.data;
                fetch("/worker.js").then(() => document.body.dataset.fetch = "unexpected",
                    () => document.body.dataset.fetch = "blocked");
                """.utf8), mimeType: "text/javascript"),
            "/worker.js": OfflinePageResource(data: Data("""
                fetch("\(canary.absoluteString)?worker").then(() => postMessage("unexpected"),
                    () => postMessage("ran-offline"));
                """.utf8), mimeType: "text/javascript")
        ])
        let site = try XCTUnwrap(URL(string: "https://example.test/article"))
        let replay = try await open(bundle, originalURL: site)
        defer { replay.stop() }
        var state: String?
        for _ in 0..<50 {
            state = try await script("document.body.dataset.worker", in: replay) as? String
            if state != "pending" { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(state, "ran-offline")
        let blocked = try await script("document.body.dataset.fetch", in: replay) as? String
        XCTAssertEqual(blocked, "blocked")
        let peerConnection = try await replay.webView.evaluateJavaScript(
            "typeof window.RTCPeerConnection", in: nil, contentWorld: .page
        ) as? String
        XCTAssertEqual(peerConnection, "undefined")
        let after = try await hits(on: canaryServer)
        XCTAssertEqual(after, before, "The reachable canary should see only the positive control.")
    }

    @MainActor
    func testOpenAIGitSimulationUsesCapturedWorker() async throws {
        guard ProcessInfo.processInfo.environment["PELICAN_LIVE_GIT_JS_TEST"] == "1" else {
            throw XCTSkip("Enable PELICAN_LIVE_GIT_JS_TEST for the public Git simulation check.")
        }
        let url = try XCTUnwrap(URL(string: "https://openai.com/index/scaling-git-at-openai/"))
        let browser = CaptureBrowser(dataStore: .nonPersistent())
        browser.webView.frame.size = CGSize(width: 393, height: 852)
        browser.navigate(to: url)
        for _ in 0..<250 {
            if !browser.isLoading && browser.currentURL != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertNil(browser.errorMessage)
        let snapshot = try await browser.takeSnapshot()
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try PropertyListEncoder().encode(snapshot).write(to: file, options: .atomic)
        let reopened = try PropertyListDecoder().decode(PageSnapshot.self, from: Data(contentsOf: file))
        let bundle = try XCTUnwrap(reopened.interactive, "The public article should have an interactive copy.")
        let replay = try await open(bundle, originalURL: url, attach: true)
        defer {
            replay.stop()
            replay.webView.removeFromSuperview()
        }
        try await Task.sleep(for: .seconds(2))
        let result = try await replay.webView.callAsyncJavaScript(
            #"""
            const button = document.querySelector("[data-figure-content] button[aria-label='Play animation']");
            if (!button) return JSON.stringify({ error: "Simulation control missing" });
            const wrapper = button.closest("[data-figure-content]");
            wrapper.scrollIntoView({block:"center"});
            const cards = [...wrapper.querySelectorAll("section[data-state][aria-label]")];
            const counts = () => cards.map(card => {
                const text = card.innerText.split("\n").find(line => line.includes("pushes acknowledged")) ?? "";
                return Number(text.trim().split("/")[0].replace(/[^0-9]/g, ""));
            });
            const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
            button.click();
            for (let attempt = 0; attempt < 30 && !counts().every(count => count > 0); attempt++) {
                await sleep(200);
            }
            const running = counts();
            const label = button.getAttribute("aria-label");
            button.click();
            await sleep(200);
            const paused = counts();
            const pausedLabel = button.getAttribute("aria-label");
            await sleep(400);
            const held = counts();
            const reset = [...wrapper.querySelectorAll("button")].find(node => node.textContent.trim() === "Reset");
            reset?.click();
            await sleep(180);
            return JSON.stringify({ running, paused, held, reset: counts(), label, pausedLabel,
                errors: globalThis.pelicanProbeErrors?.slice(0, 12) ?? [],
                scripts: performance.getEntriesByType("resource").filter(x => x.name.endsWith(".js")).length,
            });
            """#,
            arguments: [:], in: nil, contentWorld: .page
        )
        let evidence = try XCTUnwrap(result as? String)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(evidence.utf8)) as? [String: Any])
        let running = json["running"] as? [Int] ?? []
        XCTAssertEqual(running.count, 3, evidence)
        XCTAssertTrue(running.allSatisfy { $0 > 0 }, evidence)
        XCTAssertEqual(json["label"] as? String, "Pause animation", evidence)
        XCTAssertEqual(json["pausedLabel"] as? String, "Play animation", evidence)
        XCTAssertEqual(json["held"] as? [Int], json["paused"] as? [Int], evidence)
        XCTAssertEqual(json["reset"] as? [Int], [0, 0, 0], evidence)
    }

    @MainActor
    private func open(_ bundle: OfflinePageBundle, originalURL: URL, attach: Bool = false) async throws -> InteractiveOfflineReplay {
        let replay = InteractiveOfflineReplay(originalURL: originalURL)
        replay.webView.frame.size = CGSize(width: 393, height: 852)
        if attach {
            let window = try XCTUnwrap(UIApplication.shared.connectedScenes
                .compactMap { ($0 as? UIWindowScene)?.keyWindow }.first)
            window.addSubview(replay.webView)
            let observe = #"""
            globalThis.pelicanProbeErrors = [];
            window.addEventListener("error", event => {
                const source = event.target?.src;
                pelicanProbeErrors.push(event.message || (source ? new URL(source).pathname : "resource load error"));
            }, true);
            window.addEventListener("unhandledrejection", event => pelicanProbeErrors.push(String(event.reason)));
            """#
            replay.webView.configuration.userContentController.addUserScript(WKUserScript(
                source: observe, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page
            ))
        }
        var ready = false
        var failed = false
        replay.onReady = { ready = true }
        replay.onFailure = { failed = true }
        do {
            try await replay.load(bundle)
        } catch {
            replay.stop()
            replay.webView.removeFromSuperview()
            throw error
        }
        for _ in 0..<200 {
            if ready { return replay }
            if failed { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        replay.stop()
        replay.webView.removeFromSuperview()
        throw URLError(failed ? .cannotLoadFromNetwork : .timedOut)
    }

    @MainActor
    private func script(_ expression: String, in replay: InteractiveOfflineReplay) async throws -> Any? {
        try await replay.webView.evaluateJavaScript(expression, in: nil, contentWorld: .defaultClient)
    }

    private func hits(on server: URL) async throws -> Int {
        struct Counts: Decodable { let paths: [String: Int] }
        let (data, _) = try await URLSession.shared.data(from: server.appending(path: "hits"))
        return try JSONDecoder().decode(Counts.self, from: data).paths["/canary.png", default: 0]
    }
}
