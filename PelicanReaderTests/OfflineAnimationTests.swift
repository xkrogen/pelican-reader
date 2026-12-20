import XCTest
@testable import PelicanReader

final class OfflineAnimationTests: XCTestCase {
    @MainActor
    func testDeclarativeAnimationPlaysWithoutPublisherScripts() async throws {
        let url = try XCTUnwrap(URL(string: "https://example.test/diagram"))
        let snapshot = PageSnapshot(data: Data("""
        <!doctype html>
        <button aria-label="Play animation" aria-controls="diagram">Play</button>
        <div id="diagram">
            <svg width="180" height="60">
                <circle r="8">
                    <animateMotion path="M 10 10 L 150 10" dur="2s" repeatCount="indefinite"/>
                </circle>
            </svg>
        </div>
        <script>
            document.body.dataset.publisherScript = "ran";
        </script>
        """.utf8), originalURL: url, title: "Diagram", format: .html)
        try await verifyPlayback(of: snapshot)
    }

    @MainActor
    func testHabitatAnimationPlaysOffline() async throws {
        guard ProcessInfo.processInfo.environment["PELICAN_LIVE_ANIMATION_TEST"] == "1" else {
            throw XCTSkip("Set PELICAN_LIVE_ANIMATION_TEST=1 for the public OpenAI article check.")
        }
        let url = try XCTUnwrap(URL(string: "https://openai.com/index/scaling-storage-one-billion-users-part-two/"))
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
        try await verifyPlayback(of: reopened, near: "Online storage platform")
    }

    @MainActor
    private func verifyPlayback(of snapshot: PageSnapshot, near heading: String = "") async throws {
        let replay = OfflineReplay()
        replay.webView.frame.size = CGSize(width: 393, height: 852)
        var ready = false
        replay.onReady = { ready = true }
        try await replay.load(snapshot)
        for _ in 0..<150 {
            if ready { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(ready)
        let result = try await replay.webView.callAsyncJavaScript(
            """
            const buttons = [...document.querySelectorAll('button[aria-controls][aria-label="Play animation"]')];
            const button = buttons.find(node => {
                if (!heading) return true;
                return (node.closest("figure, section") || node.parentElement).textContent.includes(heading);
            });
            if (!button) return JSON.stringify({ error: "Animation control missing" });
            const panel = document.getElementById(button.getAttribute("aria-controls"));
            const svg = panel?.querySelector('animateMotion')?.ownerSVGElement;
            if (!svg) return JSON.stringify({ error: "Animated SVG missing" });
            button.scrollIntoView({block: "center"});
            const wait = ms => new Promise(resolve => setTimeout(resolve, ms));
            const positions = () => Array.from(panel.querySelectorAll("animateMotion"), motion => {
                const matrix = motion.parentElement.getCTM();
                return matrix ? [matrix.e, matrix.f] : null;
            });
            const still = positions();
            const initiallyPaused = svg.animationsPaused();
            const before = svg.getCurrentTime();
            button.click();
            await wait(650);
            const during = svg.getCurrentTime();
            const moved = positions().some((point, index) => point && still[index] &&
                Math.hypot(point[0] - still[index][0], point[1] - still[index][1]) > 0.2);
            const playLabel = button.getAttribute("aria-label");
            button.click();
            const pausedAt = svg.getCurrentTime();
            await wait(300);
            return JSON.stringify({
                initiallyPaused, advanced: during - before, moved, playLabel,
                paused: svg.animationsPaused(), pausedDelta: svg.getCurrentTime() - pausedAt,
                publisherScript: document.body.dataset.publisherScript ?? "",
                httpResources: performance.getEntriesByType("resource").filter(entry => /^https?:/.test(entry.name)).length,
            });
            """,
            arguments: ["heading": heading], in: nil, contentWorld: .defaultClient
        )
        let json = try XCTUnwrap(result as? String)
        let evidence = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        XCTAssertNil(evidence["error"], json)
        XCTAssertEqual(evidence["initiallyPaused"] as? Bool, true, json)
        XCTAssertGreaterThan(evidence["advanced"] as? Double ?? 0, 0.2, json)
        XCTAssertEqual(evidence["moved"] as? Bool, true, json)
        XCTAssertEqual(evidence["playLabel"] as? String, "Pause animation", json)
        XCTAssertEqual(evidence["paused"] as? Bool, true, json)
        XCTAssertLessThan(abs(evidence["pausedDelta"] as? Double ?? 1), 0.05, json)
        XCTAssertEqual(evidence["publisherScript"] as? String, "", json)
        XCTAssertEqual(evidence["httpResources"] as? Int, 0, json)
    }
}
