import Combine
import SwiftUI
import WebKit

@MainActor
final class CaptureBrowser: NSObject, ObservableObject {
    // Login, capture and live Open share one persistent publisher session.
    private static let publisherStore = WKWebsiteDataStore.default()
    let webView: WKWebView
    @Published private(set) var isLoading = false
    @Published private(set) var currentURL: URL?
    @Published private(set) var errorMessage: String?

    private var activeNavigation: WKNavigation?
    private var completedNavigation: WKNavigation?
    private var capturing = false
    private var openedLink: (navigation: WKNavigation, url: URL, publishers: [PublisherLogin])?
    private var deniedDestination: URL?

    init(dataStore: WKWebsiteDataStore? = nil) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore ?? Self.publisherStore
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
    }

    func navigate(to url: URL, readerPublishers: [PublisherLogin]? = nil) {
        guard Self.isWebURL(url) else {
            errorMessage = "Enter an HTTP or HTTPS address."
            return
        }
        load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
        if let readerPublishers, let activeNavigation { openedLink = (activeNavigation, url, readerPublishers) }
    }

    static func canRetry(_ target: URL, publishers: [PublisherLogin]) -> Bool {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-enable-test-fixtures"),
           target.absoluteString.hasPrefix("http://127.0.0.1:8765/session/article?trial=") { return true }
        #endif
        guard target.scheme == "https", let host = target.host()?.lowercased(),
              NewsletterImageRequest.previewTarget(target) != nil else { return false }
        return publishers.contains { host == $0.id || host.hasSuffix("." + $0.id) }
    }

    func takeSnapshot(warmupLazyMedia: Bool = false) async throws -> PageSnapshot {
        guard !capturing else { throw CaptureError.captureInProgress }
        guard !isLoading, !webView.isLoading, let navigation = completedNavigation,
              let url = webView.url, Self.isWebURL(url)
        else { throw CaptureError.pageNotReady }

        capturing = true
        defer { capturing = false }

        // Decode the image candidates selected by the live viewport, including native lazy images.
        // A broken image or font must not make capture wait indefinitely.
        _ = try await webView.callAsyncJavaScript(
            """
            const wait = milliseconds => new Promise(resolve => setTimeout(resolve, milliseconds));
            if (warmupLazyMedia) {
                // Let the page register its lazy-loading observers after navigation.
                const deadline = performance.now() + 4000;
                await wait(900);
                const content = document.querySelector("article") ?? document.querySelector("main");
                const scroller = document.scrollingElement ?? document.documentElement;
                const startX = scrollX;
                const startY = scrollY;
                const contentTop = content ? startY + content.getBoundingClientRect().top : 0;
                scrollTo({ left: startX, top: contentTop, behavior: "instant" });
                await wait(120);
                // Overlap viewports so the page's normal scroll and intersection handlers can run.
                for (let step = 0; step < 24 && performance.now() < deadline; step++) {
                    const previousY = scrollY;
                    const bottom = content?.getBoundingClientRect().bottom ?? scroller.scrollHeight - previousY;
                    const remaining = bottom - innerHeight;
                    if (remaining < 1) break;
                    scrollBy({ top: Math.min(remaining, innerHeight * 0.8), behavior: "instant" });
                    await wait(120);
                    if (scrollY === previousY) break;
                }
                scrollTo({ left: startX, top: startY, behavior: "instant" });
                await wait(200);
            }
            const images = Array.from(document.images);
            for (const image of images) {
                if (image.loading === "lazy") image.loading = "eager";
            }
            await Promise.race([
                Promise.allSettled([
                    document.fonts.ready,
                    ...images.map(image => image.decode())
                ]),
                wait(3000)
            ]);
            """,
            arguments: ["warmupLazyMedia": warmupLazyMedia],
            in: nil,
            contentWorld: .defaultClient
        )
        try ensureUnchanged(navigation, url: url)
        let gate = try await CaptureAccessGate.detect(in: webView)
        try ensureUnchanged(navigation, url: url)
        switch gate {
        case .signIn: throw CaptureError.signInRequired
        case .subscription: throw CaptureError.subscriptionRequired
        case nil: break
        }

        let title = webView.title.flatMap { $0.isEmpty ? nil : $0 } ?? url.host() ?? url.absoluteString
        let readingMetadata = await PageReadingMetadata.capture(in: webView)
        try ensureUnchanged(navigation, url: url)
        let media = try? await captureVideoResources()
        try ensureUnchanged(navigation, url: url)
        let generatedStyles = try? await OfflineDocument.captureGeneratedStyles(in: webView)
        try ensureUnchanged(navigation, url: url)
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            webView.createWebArchiveData { continuation.resume(with: $0) }
        }
        try ensureUnchanged(navigation, url: url)
        guard !data.isEmpty else { throw CaptureError.emptyArchive }
        let enriched = Self.enrichingArchive(data, media: media ?? [], generatedStyles: generatedStyles ?? []) ?? data
        let snapshot = PageSnapshot(data: enriched, originalURL: url, title: title, format: .webArchive,
                                    readingMetadata: readingMetadata)
        guard let interactive = await OfflinePageCapture.capture(snapshot: snapshot, in: webView) else {
            try ensureUnchanged(navigation, url: url)
            return snapshot
        }
        try ensureUnchanged(navigation, url: url)
        return PageSnapshot(data: enriched, originalURL: url, title: title, format: .webArchive,
                            interactive: interactive, readingMetadata: readingMetadata)
    }

    // Capture only complete, same-origin files. Streaming enforces the limit even
    // when Content-Length is missing or wrong; failures leave the article intact.
    private func captureVideoResources() async throws -> [[String: String]] {
        let result = try await webView.callAsyncJavaScript(
            #"""
            const limit = 10 * 1024 * 1024;
            let remaining = 20 * 1024 * 1024;
            const deadline = performance.now() + 15000;
            const urls = [...new Set(Array.from(document.querySelectorAll("video[src], video source[src]"),
                element => element.src).filter(Boolean))];
            const captured = [];
            for (const source of urls.slice(0, 12)) {
                if (remaining <= 0 || performance.now() >= deadline) break;
                let url;
                try { url = new URL(source, document.baseURI); } catch { continue; }
                if (url.origin !== location.origin ||
                    !(url.protocol === "https:" || (url.protocol === "http:" &&
                        ["127.0.0.1", "localhost", "[::1]"].includes(url.hostname)))) continue;
                const controller = new AbortController();
                const timer = setTimeout(() => controller.abort(), Math.min(10000, deadline - performance.now()));
                try {
                    const response = await fetch(url.href, { signal: controller.signal, credentials: "omit", mode: "same-origin", redirect: "error" });
                    if (response.status !== 200 || new URL(response.url).origin !== location.origin || !response.body) continue;
                    const type = (response.headers.get("content-type") || "").split(";")[0].trim().toLowerCase();
                    if (type !== "video/mp4") continue;
                    const cap = Math.min(limit, remaining);
                    const declared = Number(response.headers.get("content-length"));
                    if (declared > cap) { controller.abort(); continue; }
                    const reader = response.body.getReader();
                    const chunks = [];
                    let size = 0, complete = false;
                    while (true) {
                        const part = await reader.read();
                        if (part.done) { complete = true; break; }
                        size += part.value.byteLength;
                        if (size > cap) { controller.abort(); break; }
                        chunks.push(part.value);
                    }
                    if (!complete || !size || (declared > 0 && declared !== size)) continue;
                    let binary = "";
                    for (const chunk of chunks) {
                        for (let i = 0; i < chunk.length; i += 32768)
                            binary += String.fromCharCode(...chunk.subarray(i, i + 32768));
                    }
                    captured.push({ url: url.href, type, data: btoa(binary) });
                    remaining -= size;
                } catch {} finally { clearTimeout(timer); controller.abort(); }
            }
            return captured;
            """#,
            arguments: [:], in: nil, contentWorld: .defaultClient
        )
        return result as? [[String: String]] ?? []
    }

    private static func enrichingArchive(_ data: Data, media: [[String: String]], generatedStyles: [String]) -> Data? {
        guard !media.isEmpty || !generatedStyles.isEmpty,
              var archive = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        if !generatedStyles.isEmpty {
            archive[OfflineDocument.generatedStylesKey] = generatedStyles
        }
        if !media.isEmpty {
            var resources = archive["WebSubresources"] as? [[String: Any]] ?? []
            for entry in media {
                guard let url = entry["url"], let type = entry["type"], let encoded = entry["data"],
                      let bytes = Data(base64Encoded: encoded), !bytes.isEmpty else { continue }
                resources.removeAll { ($0["WebResourceURL"] as? String) == url }
                resources.append(["WebResourceURL": url, "WebResourceMIMEType": type, "WebResourceData": bytes])
            }
            archive["WebSubresources"] = resources
        }
        return try? PropertyListSerialization.data(fromPropertyList: archive, format: .binary, options: 0)
    }

    private func load(_ request: URLRequest) {
        openedLink = nil
        deniedDestination = nil
        errorMessage = nil
        completedNavigation = nil
        isLoading = true
        activeNavigation = webView.load(request)
        if activeNavigation == nil {
            isLoading = false
            errorMessage = "The page could not be opened."
        }
    }

    private func ensureUnchanged(_ navigation: WKNavigation, url: URL) throws {
        try Task.checkCancellation()
        guard completedNavigation === navigation, webView.url == url, !webView.isLoading else {
            throw CaptureError.pageChanged
        }
    }

    private func recordFailure(_ error: Error, navigation: WKNavigation?) {
        guard let navigation, navigation === activeNavigation else { return }
        completedNavigation = nil
        activeNavigation = nil
        isLoading = false
        errorMessage = error.localizedDescription
    }

    private static func isWebURL(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased()
        return (scheme == "http" || scheme == "https") && url.host() != nil
    }

    private enum CaptureError: LocalizedError {
        case pageNotReady
        case pageChanged
        case captureInProgress
        case emptyArchive
        case signInRequired
        case subscriptionRequired

        var errorDescription: String? {
            switch self {
            case .pageNotReady: "Wait for a page to finish loading before saving it."
            case .pageChanged: "The page changed while it was being saved. Try again."
            case .captureInProgress: "A capture is already in progress."
            case .emptyArchive: "WebKit returned an empty archive."
            case .signInRequired: "Sign in on the website and open the article before saving it."
            case .subscriptionRequired: "This page requires a subscription. Open the article with your account before saving it."
            }
        }
    }
}

extension CaptureBrowser: WKNavigationDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = action.request.url else {
            decisionHandler(.cancel)
            return
        }
        if Self.isWebURL(url) || (action.targetFrame?.isMainFrame == false &&
                                ["about", "blob", "data"].contains(url.scheme)) {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation?) {
        activeNavigation = navigation
        completedNavigation = nil
        errorMessage = nil
        isLoading = true
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor response: WKNavigationResponse,
        decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void
    ) {
        if response.isForMainFrame, let response = response.response as? HTTPURLResponse,
           response.statusCode >= 400 {
            currentURL = response.url
            let status = response.statusCode
            // A cross-site redirect can arrive without the publisher's same-site session.
            // Only the initial reader GET may retry, after the destination has committed.
            if status == 401, let openedLink, openedLink.navigation === activeNavigation,
               let target = response.url, target.host() != openedLink.url.host(),
               Self.canRetry(target, publishers: openedLink.publishers) {
                deniedDestination = target
            }
            errorMessage = [401, 403].contains(status)
                ? "The website denied access (HTTP \(status)). Sign in and try again."
                : "The website returned HTTP \(status)."
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation?) {
        currentURL = webView.url
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
        guard let navigation, navigation === activeNavigation else { return }
        if let target = deniedDestination, target == webView.url, navigation === openedLink?.navigation {
            navigate(to: target)
            return
        }
        activeNavigation = nil
        completedNavigation = errorMessage == nil ? navigation : nil
        currentURL = webView.url
        isLoading = false
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation?, withError error: Error) {
        recordFailure(error, navigation: navigation)
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation?,
        withError error: Error
    ) {
        recordFailure(error, navigation: navigation)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        activeNavigation = nil
        completedNavigation = nil
        isLoading = false
        errorMessage = "The page stopped responding. Open it again to continue."
    }
}

extension CaptureBrowser: WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for action: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if action.targetFrame == nil, let url = action.request.url, Self.isWebURL(url) {
            // Keep ordinary new-tab links in the signed-in browser.
            load(action.request)
        }
        return nil
    }
}

struct LiveWebView: UIViewRepresentable {
    let browser: CaptureBrowser

    func makeUIView(context: Context) -> WKWebView { browser.webView }

    func updateUIView(_ webView: WKWebView, context: Context) {}
}
