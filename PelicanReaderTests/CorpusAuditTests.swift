import WebKit
import XCTest
@testable import PelicanReader

// Opt-in only. Use a private temporary directory for the corpus and rendered strips.
@MainActor
final class CorpusAuditTests: XCTestCase {
    func testReplayCorpus() async throws {
        guard let path = ProcessInfo.processInfo.environment["PELICAN_AUDIT_DIR"] else { throw XCTSkip() }
        let root = URL(filePath: path, directoryHint: .isDirectory)
        let files = FileManager.default
        let inputs = root.appending(path: "inputs")
        let output = root.appending(path: "output")
        try files.createDirectory(at: output, withIntermediateDirectories: true)
        let paths = try files.contentsOfDirectory(at: inputs, includingPropertiesForKeys: nil)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        XCTAssertFalse(paths.isEmpty)
        for (index, file) in paths.enumerated() {
            let label = String(format: "%03d", index)
            do {
                let data = try Data(contentsOf: file)
                let snapshot: PageSnapshot
                if file.pathExtension == "url" {
                    let browser = CaptureBrowser()
                    browser.webView.frame.size = CGSize(width: 393, height: 750)
                    browser.navigate(to: try XCTUnwrap(URL(string: String(decoding: data, as: UTF8.self))))
                    try await wait { !browser.isLoading && browser.currentURL != nil }
                    try await Task.sleep(for: .seconds(2))
                    snapshot = try await browser.takeSnapshot(warmupLazyMedia: true)
                    try PropertyListEncoder().encode(snapshot).write(to: output.appending(path: label + ".plist"))
                } else if file.pathExtension == "json" {
                    let message = try JSONDecoder().decode(GmailMessage.self, from: data)
                    snapshot = try await NewsletterContent(message).makeOfflineNewsletter(accountID: "audit").snapshot
                    try PropertyListEncoder().encode(snapshot).write(to: output.appending(path: label + ".plist"))
                } else if file.pathExtension == "refresh" {
                    let legacy = try PropertyListDecoder().decode(PageSnapshot.self, from: data)
                    snapshot = try await NewsletterOfflineImages.capture(in: legacy)
                    try PropertyListEncoder().encode(snapshot).write(to: output.appending(path: label + ".plist"))
                } else {
                    snapshot = try PropertyListDecoder().decode(PageSnapshot.self, from: data)
                }
                try await inspect(snapshot, output: output, label: label)
            } catch {
                XCTFail("Corpus item \(label) failed: \(type(of: error)) \((error as? LocalizedError)?.errorDescription ?? "")")
            }
        }
    }

    private func wait(_ ready: () -> Bool) async throws {
        for _ in 0..<400 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw URLError(.timedOut)
    }

    private func inspect(_ snapshot: PageSnapshot, output: URL, label: String) async throws {
        let replay = OfflineReplay()
        let interactive = InteractiveOfflineReplay(originalURL: snapshot.originalURL)
        let web = snapshot.interactive == nil ? replay.webView : interactive.webView
        web.frame = CGRect(x: 0, y: 0, width: 393, height: 750)
        web.scrollView.contentInsetAdjustmentBehavior = .never
        let window = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first)
        window.addSubview(web)
        defer { web.removeFromSuperview(); replay.stopLoading(); interactive.stop() }
        var ready = false
        if let bundle = snapshot.interactive {
            interactive.onReady = { ready = true }
            try await interactive.load(bundle)
        } else {
            replay.onReady = { ready = true }
            try await replay.load(snapshot)
        }
        try await wait { ready }
        try await Task.sleep(for: .milliseconds(300))
        var y: CGFloat = 0
        var frames = [UIImage]()
        for _ in 0..<180 {
            web.scrollView.setContentOffset(CGPoint(x: 0, y: y), animated: false)
            try await Task.sleep(for: .milliseconds(80))
            let config = WKSnapshotConfiguration()
            config.snapshotWidth = 131
            let frame = try await web.takeSnapshot(configuration: config)
            frames.append(frame)
            let end = max(0, web.scrollView.contentSize.height - web.bounds.height)
            if y >= end { break }
            y = min(y + 700, end)
        }
        let metrics = try await web.evaluateJavaScript("""
        (() => {
            const imgs = [...document.images].filter(i=>i.width>3 && i.height>3 && i.getClientRects().length);
            return [innerWidth,document.documentElement.scrollWidth,document.body.innerText.length,
                    imgs.length,imgs.filter(i=>!i.naturalWidth).length,
                    document.querySelectorAll('article p').length];
        })()
        """, in: nil, contentWorld: .defaultClient) as? [Int]
        let values = try XCTUnwrap(metrics)
        let bottom = web.scrollView.contentSize.height - web.bounds.height
        XCTAssertGreaterThanOrEqual(web.scrollView.contentOffset.y + 2, bottom, label)
        XCTAssertGreaterThan(values[2], 0, label)
        print("AUDIT \(label) \(frames.count) \(values)")
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 132 * min(8, frames.count), height: 251 * ((frames.count + 7) / 8))
        let image = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.85) { _ in
            for (i, frame) in frames.enumerated() {
                frame.draw(in: CGRect(x: (i % 8) * 132, y: (i / 8) * 251, width: 131, height: 250))
            }
        }
        try image.write(to: output.appending(path: label + ".jpg"))
    }
}
