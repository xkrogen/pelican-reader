import AVKit
import SwiftUI
import WebKit

enum OfflineReadingError: Error {
    case corruptArchive
}

@MainActor
final class OfflineReplay: NSObject, WKNavigationDelegate {
    let webView: WKWebView
    var onLink: ((URL) -> Void)?
    var onVideo: ((Data) -> Void)?
    var onReady: (() -> Void)?
    var onLoadError: (() -> Void)?

    private static let networkRules = """
        [
          {"trigger":{"url-filter":"^https?:"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^wss?:"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^ftp:"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^file:"},"action":{"type":"block"}}
        ]
        """
    private var rulesInstalled = false
    private var pendingDocumentURL: URL?
    private var activeNavigation: WKNavigation?
    private let source: OfflineReplayResources

    override init() {
        let source = OfflineReplayResources()
        self.source = source
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        OfflineSVGAnimation.install(in: configuration.userContentController)
        configuration.dataDetectorTypes = []
        for scheme in ["pelican-http", "pelican-https"] {
            configuration.setURLSchemeHandler(source, forURLScheme: scheme)
        }
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.allowsLinkPreview = false
    }

    func load(_ snapshot: PageSnapshot) async throws {
        if !rulesInstalled {
            guard let rules = try await WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: "pelican-offline-network-v1",
                encodedContentRuleList: Self.networkRules
            ) else { throw CocoaError(.featureUnsupported) }
            try Task.checkCancellation()
            webView.configuration.userContentController.add(rules)
            rulesInstalled = true
        }
        let document: OfflineDocument
        do {
            document = try OfflineDocument(snapshot: snapshot)
        } catch {
            throw OfflineReadingError.corruptArchive
        }
        let (markup, resources) = try await document.prepare(in: webView)
        try Task.checkCancellation()

        // WebKit's HTTP blocker runs before native archive substitution. Replay
        // through local URLs whose only source is this snapshot's captured bytes.
        let documentURL = URL(string: "pelican-https://archive.invalid/\(UUID().uuidString)")!
        var contents = resources
        contents[documentURL.absoluteString] = .init(data: markup, mimeType: "text/html", encoding: "UTF-8")
        source.resources = contents
        pendingDocumentURL = documentURL
        activeNavigation = webView.load(URLRequest(url: documentURL))
        guard activeNavigation != nil else {
            pendingDocumentURL = nil
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    func stopLoading() {
        pendingDocumentURL = nil
        activeNavigation = nil
        webView.stopLoading()
        source.resources = [:]
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        if action.targetFrame?.isMainFrame == true, action.navigationType == .other,
           let pendingDocumentURL, action.request.url == pendingDocumentURL {
            self.pendingDocumentURL = nil
            decisionHandler(.allow)
            return
        }

        decisionHandler(.cancel)
        if action.sourceFrame.isMainFrame, action.navigationType == .linkActivated,
           let url = action.request.url, let key = OfflineDocument.resourceKey(url),
           let resource = source.resources[key], resource.mimeType == "video/mp4" {
            onVideo?(resource.data)
            return
        }
        if action.sourceFrame.isMainFrame, action.navigationType == .linkActivated,
           let url = action.request.url,
           let scheme = url.scheme, ["http", "https"].contains(scheme.lowercased()), url.host() != nil {
            onLink?(url)
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation?) {
        pendingDocumentURL = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
        guard let navigation, navigation === activeNavigation else { return }
        activeNavigation = nil
        onReady?()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation?, withError error: Error) {
        fail(navigation, error: error)
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation?,
        withError error: Error
    ) {
        fail(navigation, error: error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        activeNavigation = nil
        pendingDocumentURL = nil
        onLoadError?()
    }

    private func fail(_ navigation: WKNavigation?, error: Error) {
        guard let navigation, navigation === activeNavigation else { return }
        activeNavigation = nil
        pendingDocumentURL = nil
        if (error as NSError).code != NSURLErrorCancelled { onLoadError?() }
    }
}

struct ReadingChrome: Equatable {
    var titleProgress: CGFloat = 0
    var controlsVisible = true
}

@MainActor
final class ReadingScrollObserver: NSObject, UIScrollViewDelegate {
    var onChange: ((ReadingChrome) -> Void)?
    private var chrome = ReadingChrome()
    private var directionAnchor: CGFloat = 0
    private var updatingInsets = false

    func attach(to scrollView: UIScrollView, insets: UIEdgeInsets) {
        scrollView.contentInsetAdjustmentBehavior = .never
        updateInsets(insets, in: scrollView)
        scrollView.delegate = self
    }

    // Insets clear the overlays at the two ends of the document. They stay
    // fixed as the chrome appears and disappears, so the viewport never jumps.
    func updateInsets(_ insets: UIEdgeInsets, in scrollView: UIScrollView) {
        guard scrollView.contentInset != insets else { return }
        let wasAtTop = scrollView.contentOffset.y <= -scrollView.contentInset.top + 1
        updatingInsets = true
        defer { updatingInsets = false }
        scrollView.contentInset = insets
        if wasAtTop {
            scrollView.contentOffset.y = -insets.top
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !updatingInsets else { return }
        let insets = scrollView.adjustedContentInset
        let range = max(0, scrollView.contentSize.height - scrollView.bounds.height + insets.top + insets.bottom)
        let offset = min(range, max(0, scrollView.contentOffset.y + insets.top))
        var next = chrome
        next.titleProgress = min(1, offset / max(1, insets.top))
        if offset <= 20 || offset >= range - 24 {
            next.controlsVisible = true
            directionAnchor = offset
        } else if chrome.controlsVisible {
            directionAnchor = min(directionAnchor, offset)
            if offset - directionAnchor >= 16 {
                next.controlsVisible = false
                directionAnchor = offset
            }
        } else {
            directionAnchor = max(directionAnchor, offset)
            if directionAnchor - offset >= 12 {
                next.controlsVisible = true
                directionAnchor = offset
            }
        }
        if next != chrome {
            chrome = next
            onChange?(next)
        }
    }
}

struct OfflineReaderView: UIViewRepresentable {
    let snapshot: PageSnapshot
    var scrollInsets: UIEdgeInsets = .zero
    let onLink: (URL) -> Void
    var onReady: (() -> Void)? = nil
    var onCorruptArchive: (() -> Void)? = nil
    var onScroll: ((ReadingChrome) -> Void)? = nil

    @MainActor
    final class Coordinator {
        let replay = OfflineReplay()
        let scrollObserver = ReadingScrollObserver()
        let errorLabel = UILabel()
        var snapshot: PageSnapshot?
        var loadTask: Task<Void, Never>?
        var videoFile: URL?
        var onCorruptArchive: (() -> Void)?

        deinit { if let videoFile { try? FileManager.default.removeItem(at: videoFile) } }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .systemBackground
        let coordinator = context.coordinator
        let webView = coordinator.replay.webView
        coordinator.scrollObserver.attach(to: webView.scrollView, insets: scrollInsets)
        let label = coordinator.errorLabel
        label.text = "This copy could not be opened offline."
        label.textAlignment = .center
        label.numberOfLines = 0
        label.isHidden = true

        for view in [webView, label] {
            view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: container.topAnchor),
                view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                view.bottomAnchor.constraint(equalTo: container.bottomAnchor)
            ])
        }
        coordinator.replay.onLoadError = { [weak coordinator, weak label, weak webView] in
            webView?.isHidden = true
            label?.isHidden = false
            coordinator?.scrollObserver.onChange?(ReadingChrome())
        }
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        let coordinator = context.coordinator
        coordinator.replay.onVideo = { [weak coordinator, weak container] data in
            guard let coordinator, let container else { return }
            do {
                let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
                try data.write(to: file, options: .atomic)
                if let old = coordinator.videoFile { try? FileManager.default.removeItem(at: old) }
                coordinator.videoFile = file
                let player = AVPlayerViewController()
                player.player = AVPlayer(url: file)
                var responder: UIResponder? = container
                while let next = responder, !(next is UIViewController) { responder = next.next }
                guard let presenter = responder as? UIViewController else { return }
                presenter.present(player, animated: true) { player.player?.play() }
            } catch {
                let alert = UIAlertController(title: "Video unavailable", message: "The saved video could not be opened.", preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "OK", style: .default))
                var responder: UIResponder? = container
                while let next = responder, !(next is UIViewController) { responder = next.next }
                (responder as? UIViewController)?.present(alert, animated: true)
            }
        }
        coordinator.scrollObserver.onChange = onScroll
        coordinator.scrollObserver.updateInsets(scrollInsets, in: coordinator.replay.webView.scrollView)
        coordinator.replay.onLink = onLink
        coordinator.replay.onReady = onReady
        coordinator.onCorruptArchive = onCorruptArchive
        guard coordinator.snapshot != snapshot else { return }
        coordinator.snapshot = snapshot
        coordinator.loadTask?.cancel()
        coordinator.replay.stopLoading()
        coordinator.errorLabel.isHidden = true
        coordinator.replay.webView.isHidden = false
        coordinator.loadTask = Task { [weak coordinator] in
            guard let replay = coordinator?.replay else { return }
            do {
                try await replay.load(snapshot)
            } catch is CancellationError {
                return
            } catch OfflineReadingError.corruptArchive {
                if !Task.isCancelled {
                    replay.onLoadError?()
                    coordinator?.onCorruptArchive?()
                }
            } catch {
                replay.onLoadError?()
            }
        }
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.loadTask?.cancel()
        coordinator.replay.stopLoading()
        coordinator.replay.onVideo = nil
        coordinator.replay.onLink = nil
        coordinator.replay.onReady = nil
        coordinator.onCorruptArchive = nil
        coordinator.scrollObserver.onChange = nil
    }
}
