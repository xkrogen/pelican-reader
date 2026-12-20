import AVFoundation
import XCTest
@testable import PelicanReader

final class OfflineVideoTests: XCTestCase {
    // Opt in for public publisher validation; the downloaded assets remain in a
    // temporary snapshot and are never added to the repository.
    @MainActor
    func testGitHubVideoCaptureAndOfflineReplay() async throws {
        guard ProcessInfo.processInfo.environment["PELICAN_LIVE_VIDEO_TEST"] == "1" else {
            throw XCTSkip("Set PELICAN_LIVE_VIDEO_TEST=1 for the public GitHub article check.")
        }
        let url = try XCTUnwrap(URL(string: "https://blog.github.com/engineering/architecture-optimization/the-bridge-to-agent-scale-git-infrastructure/"))
        let browser = CaptureBrowser(dataStore: .nonPersistent())
        browser.webView.frame.size = CGSize(width: 393, height: 852)
        browser.navigate(to: url)
        for _ in 0..<300 {
            if !browser.isLoading && browser.currentURL != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertNil(browser.errorMessage)
        let snapshot = try await browser.takeSnapshot()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try JSONEncoder().encode(snapshot).write(to: file, options: .atomic)
        let reopened = try JSONDecoder().decode(PageSnapshot.self, from: Data(contentsOf: file))
        let document = try OfflineDocument(snapshot: reopened)
        let videos = document.resources.filter { $0.value.mimeType == "video/mp4" }
        XCTAssertEqual(videos.count, 2, "Expected both complete MP4 resources in the reopened snapshot")
        let replay = OfflineReplay()
        replay.webView.frame.size = browser.webView.frame.size
        var ready = false
        replay.onReady = { ready = true }
        try await replay.load(reopened)
        for _ in 0..<300 {
            if ready { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(ready)
        let links = try await replay.webView.evaluateJavaScript(
            "Array.from(document.querySelectorAll('a')).filter(a => a.textContent.includes('Play saved video')).map(a => a.href)"
        ) as? [String]
        XCTAssertEqual(links?.count, 2)
        XCTAssertEqual(Set(links ?? []), Set(videos.keys))
        var selected: Data?
        replay.onVideo = { selected = $0 }
        _ = try await replay.webView.evaluateJavaScript(
            "Array.from(document.querySelectorAll('a')).find(a => a.textContent.includes('Play saved video')).click()"
        )
        for _ in 0..<50 {
            if selected != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(videos.values.contains { $0.data == selected }, "Tapping the saved video must use captured bytes")
        for resource in videos.values {
            let clip = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
            defer { try? FileManager.default.removeItem(at: clip) }
            try resource.data.write(to: clip, options: .atomic)
            let player = AVPlayer(url: clip)
            player.isMuted = true
            player.play()
            for _ in 0..<100 {
                if player.currentTime().seconds > 0.1 { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            XCTAssertGreaterThan(player.currentTime().seconds, 0.1, "Local video did not advance")
            let seeked = await player.seek(to: CMTime(seconds: 2, preferredTimescale: 600))
            XCTAssertTrue(seeked)
            XCTAssertGreaterThanOrEqual(player.currentTime().seconds, 1.8)
            player.pause()
        }
    }

}
