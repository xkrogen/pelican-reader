import Network
import SwiftUI
import WebKit

@MainActor
final class InteractiveOfflineReplay: NSObject, WKNavigationDelegate, WKUIDelegate {
    let webView: WKWebView
    var onLink: ((ReaderLink) -> Void)?
    var onReady: (() -> Void)?
    var onFailure: (() -> Void)?
    var onAnchor: (() -> Void)?

    private let server = OfflineLoopbackServer()
    private let originalURL: URL
    private var entryURL: URL?
    private var ruleIdentifier: String?
    private var pendingNavigation: WKNavigation?
    private var didStartDocument = false

    init(originalURL: URL) {
        self.originalURL = originalURL
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.allowsInlineMediaPlayback = true
        configuration.dataDetectorTypes = []
        configuration.userContentController.addUserScript(WKUserScript(
            source: Self.restrictDeviceAPIs,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true,
            in: .page
        ))
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsLinkPreview = false
    }

    func load(_ bundle: OfflinePageBundle) async throws {
        let entry = try await server.start(bundle)
        do {
            try Task.checkCancellation()
            guard entry.scheme == "http", entry.host() == "127.0.0.1",
                  let port = entry.port.flatMap(UInt16.init(exactly:)),
                  let localPort = NWEndpoint.Port(rawValue: port) else {
                throw URLError(.badURL)
            }
            // The asset server rejects proxy requests. Route other HTTP traffic
            // to that rejecting endpoint even if a content rule misses it.
            var proxy = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: localPort))
            proxy.excludedDomains = ["127.0.0.1"]
            proxy.allowFailover = false
            webView.configuration.websiteDataStore.proxyConfigurations = [proxy]

            let rules = """
            [
              {"trigger":{"url-filter":"^https?:"},"action":{"type":"block"}},
              {"trigger":{"url-filter":"^wss?:"},"action":{"type":"block"}},
              {"trigger":{"url-filter":"^ftp:"},"action":{"type":"block"}},
              {"trigger":{"url-filter":"^file:"},"action":{"type":"block"}},
              {"trigger":{"url-filter":"^http://127[.]0[.]0[.]1:\(port)/"},"action":{"type":"ignore-previous-rules"}}
            ]
            """
            let identifier = "pelican-interactive-\(UUID().uuidString)"
            ruleIdentifier = identifier
            guard let compiled = try await WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: identifier,
                encodedContentRuleList: rules
            ) else { throw CocoaError(.featureUnsupported) }
            try Task.checkCancellation()
            webView.configuration.userContentController.add(compiled)
            let mapping = try JSONEncoder().encode(bundle.imagePaths ?? [:])
            let script = WKUserScript(source: Self.replayLayout(String(decoding: mapping, as: UTF8.self)),
                                      injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient)
            webView.configuration.userContentController.addUserScript(script)
            entryURL = entry
            guard let navigation = webView.load(URLRequest(url: entry)) else {
                throw URLError(.cannotLoadFromNetwork)
            }
            pendingNavigation = navigation
        } catch {
            stop()
            throw error
        }
    }

    // Framework hydration can recreate both responsive images and live-only cookie panels.
    // Adjust the saved DOM locally without clicking a consent button or writing cookies.
    static func replayLayout(_ mapping: String) -> String {
        #"""
        (() => {
            const paths = new Map(Object.entries(\#(mapping)));
            const restore = image => {
                const path = paths.get(image.currentSrc || image.src);
                if (!path) return;
                image.closest("picture")?.querySelectorAll("source").forEach(source => source.removeAttribute("srcset"));
                image.removeAttribute("srcset");
                if (image.getAttribute("src") !== path) image.src = path;
            };
            const tidy = () => {
                for (const image of document.images) restore(image);
                for (const button of document.querySelectorAll("button")) {
                    if (!/^(accept all|reject all|reject non-essential|allow all)( cookies)?$/i.test(button.textContent.trim())) continue;
                    for (let panel = button.parentElement; panel && panel !== document.body; panel = panel.parentElement) {
                        if (getComputedStyle(panel).position !== "fixed" || !/cookies/i.test(panel.textContent)) continue;
                        if (!panel.querySelector("article,main")) panel.style.setProperty("display", "none", "important");
                        break;
                    }
                }
            };
            let scheduled = false;
            new MutationObserver(() => {
                if (scheduled) return;
                scheduled = true;
                requestAnimationFrame(() => { scheduled = false; tidy(); });
            }).observe(document.documentElement, {childList:true, subtree:true, attributes:true, attributeFilter:["src","srcset"]});
            document.addEventListener("error", event => {
                if (event.target instanceof HTMLImageElement) restore(event.target);
            }, true);
            tidy();
        })()
        """#
    }

    func stop() {
        entryURL = nil
        pendingNavigation = nil
        didStartDocument = false
        webView.stopLoading()
        // Keep installed rules on the view during teardown. Stopping a
        // navigation does not stop scripts that were already running.
        if let ruleIdentifier {
            self.ruleIdentifier = nil
            WKContentRuleListStore.default().removeContentRuleList(forIdentifier: ruleIdentifier) { _ in }
        }
        server.stop()
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        guard let entryURL, let url = action.request.url else {
            decisionHandler(.cancel)
            return
        }
        if action.targetFrame?.isMainFrame == true, action.navigationType == .other, !didStartDocument,
           url == entryURL {
            didStartDocument = true
            decisionHandler(.allow)
            return
        }
        if action.targetFrame?.isMainFrame == true, action.sourceFrame.isMainFrame,
           action.navigationType == .linkActivated, url.fragment != nil,
           url.deletingFragment == entryURL.deletingFragment {
            onAnchor?()
            decisionHandler(.allow)
            return
        }
        decisionHandler(.cancel)
        if action.sourceFrame.isMainFrame, action.navigationType == .linkActivated,
           let destination = originalLink(for: url, entry: entryURL) {
            // The caller shows its Save/Open/Share chooser. Page code cannot
            // itself save a link or open an online browser.
            Task { [weak self] in
                let headline = await ReaderLink.headline(for: url, in: webView)
                self?.onLink?(ReaderLink(url: destination, headline: headline))
            }
        }
    }

    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void
    ) {
        decisionHandler(.deny)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
        guard let navigation, navigation === pendingNavigation else { return }
        pendingNavigation = nil
        onReady?()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation?, withError error: Error) {
        fail(navigation)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation?, withError error: Error) {
        fail(navigation)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard entryURL != nil else { return }
        stop()
        onFailure?()
    }

    private func fail(_ navigation: WKNavigation?) {
        guard let navigation, navigation === pendingNavigation else { return }
        stop()
        onFailure?()
    }

    private func originalLink(for url: URL, entry: URL) -> URL? {
        guard var link = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        if link.scheme == entry.scheme, link.host == entry.host(), link.port == entry.port,
           let original = URLComponents(url: originalURL, resolvingAgainstBaseURL: false) {
            link.scheme = original.scheme
            link.host = original.host
            link.port = original.port
        } else if link.host == "127.0.0.1" || link.host == "localhost" || link.host == "::1" {
            return nil
        }
        return link.url.flatMap { LinkInput.parse($0.absoluteString) }
    }

    private static let restrictDeviceAPIs = """
        for (const name of ["RTCPeerConnection", "webkitRTCPeerConnection", "WebTransport"]) {
            Object.defineProperty(window, name, { value: undefined, configurable: false });
        }
        """
}

private extension URL {
    var deletingFragment: URL? {
        var components = URLComponents(url: self, resolvingAgainstBaseURL: false)
        components?.fragment = nil
        return components?.url
    }
}

struct InteractiveOfflineReader: UIViewRepresentable {
    let bundle: OfflinePageBundle
    let originalURL: URL
    var scrollInsets: UIEdgeInsets = .zero
    let onLink: (ReaderLink) -> Void
    let onReady: () -> Void
    let onFailure: () -> Void
    var onScroll: ((ReadingChrome) -> Void)? = nil
    var initialProgress: Double = 0
    var onProgress: ((Double) -> Void)? = nil

    @MainActor
    final class Coordinator {
        let replay: InteractiveOfflineReplay
        let scrollObserver = ReadingScrollObserver()
        var task: Task<Void, Never>?

        init(originalURL: URL) {
            replay = InteractiveOfflineReplay(originalURL: originalURL)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(originalURL: originalURL) }

    func makeUIView(context: Context) -> WKWebView {
        let coordinator = context.coordinator
        coordinator.scrollObserver.attach(to: coordinator.replay.webView.scrollView, insets: scrollInsets)
        coordinator.scrollObserver.beginDocument(at: initialProgress)
        coordinator.task = Task { [weak coordinator] in
            guard let replay = coordinator?.replay else { return }
            do {
                try await replay.load(bundle)
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled { replay.onFailure?() }
            }
        }
        return coordinator.replay.webView
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        let coordinator = context.coordinator
        let scrollView = view.scrollView
        coordinator.scrollObserver.onChange = onScroll
        coordinator.scrollObserver.onProgress = onProgress
        coordinator.scrollObserver.updateInsets(scrollInsets, in: scrollView)
        coordinator.replay.onLink = onLink
        coordinator.replay.onReady = { [weak coordinator, weak scrollView] in
            if let scrollView {
                coordinator?.scrollObserver.finishLoading(in: scrollView)
            }
            onReady()
        }
        coordinator.replay.onFailure = { [weak coordinator] in
            coordinator?.scrollObserver.endDocument()
            onFailure()
        }
        coordinator.replay.onAnchor = { [weak coordinator] in
            coordinator?.scrollObserver.cancelRestoration()
        }
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.task?.cancel()
        coordinator.scrollObserver.endDocument()
        coordinator.scrollObserver.onChange = nil
        coordinator.scrollObserver.onProgress = nil
        coordinator.replay.onLink = nil
        coordinator.replay.onReady = nil
        coordinator.replay.onFailure = nil
        coordinator.replay.onAnchor = nil
        coordinator.replay.stop()
    }
}
