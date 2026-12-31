import SwiftUI
import UIKit
import WebKit
import Combine

struct BrowserRequest: Identifiable {
    let id = UUID()
    let url: URL?
    var articleID: UUID?
}

struct PublisherLoginSheet: View {
    let onFinish: (PublisherLogin) throws -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var browser = CaptureBrowser()
    @State private var selection = PublisherLoginSelection()
    @State private var address = ""
    @State private var errorMessage: String?
    @State private var askingForPublisher = false
    @State private var publisherAddress = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let publisher = selection.publisher {
                    HStack {
                        Text("Saving login for \(publisher.name)")
                        Spacer()
                        Button("Change") { askingForPublisher = true }
                    }
                    .font(.footnote).foregroundStyle(.secondary)
                    .padding(.horizontal).padding(.top, 8)
                }
                HStack {
                    TextField("Website URL", text: $address)
                        .accessibilityIdentifier("publisher-login-address")
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .submitLabel(.go)
                        .onSubmit(navigate)
                    Button("Go", action: navigate)
                        .accessibilityIdentifier("publisher-login-go")
                }
                .padding(.horizontal).padding(.vertical, 10)
                if let message = browser.errorMessage {
                    Text(message).font(.footnote).padding(.horizontal).padding(.bottom, 8)
                }
                if browser.isLoading { ProgressView().frame(maxWidth: .infinity) }
                Divider()
                LiveWebView(browser: browser)
            }
            .navigationTitle("Add Login")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Finish") {
                        guard let publisher = selection.publisher else {
                            askingForPublisher = true
                            return
                        }
                        do {
                            try onFinish(publisher)
                            dismiss()
                        } catch { errorMessage = error.localizedDescription }
                    }
                }
            }
            .onChange(of: browser.currentURL) { _, url in
                if let url {
                    address = url.absoluteString
                    selection.observe(url)
                }
            }
        }
        .alert("Add Login", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .alert("Publisher website", isPresented: $askingForPublisher) {
            TextField("example.com", text: $publisherAddress)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
            Button("Open website") {
                guard let url = selection.choose(publisherAddress) else {
                    errorMessage = "Enter a publisher website, such as example.com."
                    return
                }
                address = url.absoluteString
                browser.navigate(to: url)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Enter the publisher's website. Sign in there, then tap Finish.")
        }
    }

    private func navigate() {
        let text = address.contains("://") ? address : "https://" + address
        guard let url = LinkInput.parse(text) else {
            errorMessage = "Enter an HTTP or HTTPS address."
            return
        }
        selection.observe(url)
        browser.navigate(to: url)
    }
}

struct OpenArticle: Identifiable {
    let id: UUID
    let displayTitle: String
    let snapshot: PageSnapshot
    let archived: Bool
    let readingProgress: Double
}

private struct BrowserControls: View {
    @ObservedObject var browser: CaptureBrowser
    @State private var canGoBack = false
    @State private var canGoForward = false

    var body: some View {
        HStack(spacing: 6) {
            ActionIcon(title: "Back", symbol: "chevron.left") { browser.webView.goBack() }
                .disabled(!canGoBack)
            ActionIcon(title: "Forward", symbol: "chevron.right") { browser.webView.goForward() }
                .disabled(!canGoForward)
            ActionIcon(title: "Refresh", symbol: "arrow.clockwise") { browser.webView.reload() }
                .disabled(browser.isLoading || browser.webView.url == nil)
        }
        .padding(4)
        .libraryGlass(Capsule())
        .padding(12)
        .onReceive(browser.webView.publisher(for: \.canGoBack)) { canGoBack = $0 }
        .onReceive(browser.webView.publisher(for: \.canGoForward)) { canGoForward = $0 }
    }
}

struct BrowserSheet: View {
    let initialURL: URL?
    var readerPublishers: [PublisherLogin]?
    var onSavePage: ((URL) throws -> Void)?
    var onSnapshot: ((PageSnapshot, URL?) throws -> Void)?
    private let resumesPreview: Bool

    @Environment(\.dismiss) private var dismiss
    @StateObject private var browser: CaptureBrowser
    @State private var address = ""
    @State private var initialPageURL: URL?
    @State private var isCapturing = false
    @State private var savedPage: URL?
    @State private var errorMessage: String?

    init(initialURL: URL?, readerPublishers: [PublisherLogin]? = nil, preview: CaptureBrowser? = nil,
         onSavePage: ((URL) throws -> Void)? = nil, onSnapshot: ((PageSnapshot, URL?) throws -> Void)? = nil) {
        self.initialURL = initialURL
        self.readerPublishers = readerPublishers
        self.onSavePage = onSavePage
        self.onSnapshot = onSnapshot
        resumesPreview = preview != nil
        _browser = StateObject(wrappedValue: preview ?? CaptureBrowser())
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    TextField("Website URL", text: $address)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .submitLabel(.go)
                        .onSubmit(navigate)
                    Button("Go", action: navigate)
                }
                .padding(.horizontal)
                .padding(.vertical, 10)
                if let message = browser.errorMessage {
                    Text(message).font(.footnote).padding(.horizontal).padding(.bottom, 8)
                }
                if browser.isLoading || isCapturing { ProgressView().frame(maxWidth: .infinity) }
                Divider()
                LiveWebView(browser: browser)
                    .overlay(alignment: .bottomLeading) {
                        BrowserControls(browser: browser).disabled(isCapturing)
                    }
                    .overlay(alignment: .top) {
                        if let savedPage {
                            Label("Page saved", systemImage: "bookmark.fill")
                                .font(.subheadline.weight(.medium)).padding()
                                .libraryGlass(Capsule()).padding(.top, 12)
                                .allowsHitTesting(false)
                                .task(id: savedPage) {
                                    UIAccessibility.post(notification: .announcement, argument: "Page saved")
                                    try? await Task.sleep(for: .seconds(3))
                                    if !Task.isCancelled { self.savedPage = nil }
                                }
                        }
                    }
            }
            .navigationTitle("Browser")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                        .labelStyle(.iconOnly).actionHint("Done")
                }
                if onSavePage != nil || onSnapshot != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Save current page", systemImage: "bookmark", action: saveCurrentPage)
                            .labelStyle(.iconOnly).actionHint("Save current page")
                            .disabled(browser.isLoading || browser.currentURL == nil || isCapturing)
                    }
                }
            }
            .task {
                if resumesPreview {
                    address = (browser.webView.url ?? initialURL)?.absoluteString ?? ""
                    initialPageURL = browser.currentURL
                } else if let initialURL {
                    address = initialURL.absoluteString
                    browser.navigate(to: initialURL, readerPublishers: readerPublishers)
                }
            }
            .onReceive(browser.webView.publisher(for: \.url, options: [.new]).removeDuplicates()) { url in
                if let url { address = url.absoluteString }
                if savedPage != url { savedPage = nil }
            }
            .onChange(of: browser.currentURL) { _, url in
                if let url {
                    if initialURL != nil, initialPageURL == nil { initialPageURL = url }
                    address = url.absoluteString
                }
            }
        }
        .alert("Browser", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func navigate() {
        guard let url = LinkInput.parse(address) else {
            errorMessage = "Enter an HTTP or HTTPS address."
            return
        }
        browser.navigate(to: url)
    }

    private func saveCurrentPage() {
        if let onSavePage {
            // Read WebKit at tap time. The address field can contain an unsubmitted
            // edit, and a page can change its URL without a new navigation.
            guard !browser.webView.isLoading, let url = browser.webView.url else { return }
            do {
                try onSavePage(url)
                savedPage = url
            } catch { errorMessage = error.localizedDescription }
            return
        }
        guard let onSnapshot else { return }
        isCapturing = true
        Task {
            defer { isCapturing = false }
            do {
                try onSnapshot(await browser.takeSnapshot(), initialPageURL)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// Keep scroll samples out of SwiftUI state and coalesce library writes while moving.
@MainActor
private final class ReadingCheckpoint {
    private(set) var latest: Double?
    private var pending: Task<Void, Never>?
    private var deadline = ContinuousClock.now

    func record(_ progress: Double, save: @escaping (Double) -> Void) {
        latest = progress
        deadline = .now + .milliseconds(600)
        guard pending == nil else { return }
        pending = Task { [weak self] in
            while let deadline = self?.deadline, deadline > .now {
                do { try await Task.sleep(until: deadline, clock: .continuous) }
                catch { return }
            }
            if !Task.isCancelled { self?.flush(save) }
        }
    }

    func flush(_ save: (Double) -> Void) {
        guard let pending, let latest else { return }
        pending.cancel()
        self.pending = nil
        save(latest)
    }
}

struct ArticleSheet: View {
    private enum LinkDestination: Identifiable {
        case browser(URL, CaptureBrowser?)
        case share(URL)

        var id: String {
            switch self {
            case let .browser(url, _): "browser:\(url)"
            case let .share(url): "share:\(url)"
            }
        }
    }

    let article: OpenArticle
    let publishers: [PublisherLogin]
    let isOnline: Bool
    let savedTitle: (URL) -> String?
    let onReady: () -> Void
    let onProgress: (Double) -> Void
    let onSaveLink: (URL) throws -> Void
    let onCorruptCopy: () -> Void
    let onFetchCopy: () -> Void
    let onArchive: () -> Void
    let onMarkUnread: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var link: ReaderLink?
    @State private var nextDestination: LinkDestination?
    @State private var presentedDestination: LinkDestination?
    @State private var showStaticCopy = false
    @State private var damagedCopy = false
    @State private var linkNotice: String?
    @State private var saveError: String?
    @State private var chrome = ReadingChrome()
    @State private var checkpoint = ReadingCheckpoint()
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .headline) private var titleHeight: CGFloat = 48
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let titleMargin: CGFloat = 6
    private let controlHeight: CGFloat = 60
    private let controlPadding: CGFloat = 4
    private let controlMargin: CGFloat = 10

    private var titleClearance: CGFloat { titleHeight + titleMargin * 2 }
    private var controlClearance: CGFloat { controlHeight + controlPadding * 2 + controlMargin }
    private var titleProgress: CGFloat { voiceOverEnabled ? 0 : chrome.titleProgress }
    private var showsControls: Bool { voiceOverEnabled || chrome.controlsVisible }

    var body: some View {
        GeometryReader { geometry in
            let insets = UIEdgeInsets(top: titleClearance, left: 0,
                                      bottom: controlClearance + geometry.safeAreaInsets.bottom, right: 0)
            ZStack {
                reader(insets: insets)
                    .id(article.snapshot.mediaRemoved)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea(.container, edges: .bottom)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .overlay(alignment: .top) {
                titleBar
                    .offset(y: reduceMotion ? 0 : -titleProgress * titleClearance)
                    .opacity(1 - titleProgress)
                    .allowsHitTesting(titleProgress < 0.75)
                    .accessibilityHidden(titleProgress >= 0.75)
                    .clipped()
            }
            .overlay(alignment: .bottom) {
                readingControls
                    .offset(y: showsControls || reduceMotion ? 0 : controlClearance)
                    .opacity(showsControls ? 1 : 0)
                    .allowsHitTesting(showsControls)
                    .accessibilityHidden(!showsControls)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: showsControls)
            }
        }
        .onDisappear { checkpoint.flush(onProgress) }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { checkpoint.flush(onProgress) }
        }
        .sheet(item: $link, onDismiss: {
            presentedDestination = nextDestination
            nextDestination = nil
        }) { selection in
            ReaderLinkSheet(url: selection.url, headline: selection.headline, savedTitle: savedTitle(selection.url),
                            isOnline: isOnline, publishers: publishers) { destination in
                do {
                    try onSaveLink(destination)
                    linkNotice = "Link saved"
                } catch { saveError = error.localizedDescription }
                link = nil
            } open: { destination, preview in
                nextDestination = .browser(destination, preview)
                link = nil
            } copy: { destination in
                UIPasteboard.general.string = destination.absoluteString
                linkNotice = "Link copied"
                link = nil
            } share: { destination in
                nextDestination = .share(destination)
                link = nil
            }
        }
        .alert("Could not save link", isPresented: Binding(
            get: { saveError != nil }, set: { if !$0 { saveError = nil } }
        )) { Button("OK", role: .cancel) {} } message: { Text(saveError ?? "") }
        .overlay(alignment: .top) {
            if let notice = linkNotice {
                Label(notice, systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold)).padding()
                    .libraryGlass(Capsule()).padding(.top, 12)
                    .accessibilityElement(children: .combine)
                    .allowsHitTesting(false)
                    .task(id: notice) {
                        UIAccessibility.post(notification: .announcement, argument: notice)
                        try? await Task.sleep(for: .seconds(3))
                        if !Task.isCancelled { linkNotice = nil }
                    }
            }
        }
        .sheet(item: $presentedDestination) { destination in
            switch destination {
            case let .browser(url, preview):
                BrowserSheet(initialURL: url, readerPublishers: publishers, preview: preview, onSavePage: onSaveLink)
            case let .share(url):
                ActivitySheet(url: url)
            }
        }
    }

    @ViewBuilder
    private func reader(insets: UIEdgeInsets) -> some View {
        if damagedCopy {
            ContentUnavailableView {
                Label("Saved copy damaged", systemImage: "exclamationmark.triangle")
            } description: {
                Text("Fetch a fresh offline copy to read this article.")
            } actions: {
                Button("Fetch offline copy") {
                    onFetchCopy()
                    dismiss()
                }
            }
        } else if let bundle = article.snapshot.interactive, !showStaticCopy {
            InteractiveOfflineReader(bundle: bundle, originalURL: article.snapshot.originalURL,
                                     scrollInsets: insets, onLink: selectLink, onReady: onReady,
                                     onFailure: { changeCopy(toStatic: true) },
                                     onScroll: updateChrome,
                                     initialProgress: checkpoint.latest ?? article.readingProgress,
                                     onProgress: recordProgress)
        } else {
            OfflineReaderView(snapshot: article.snapshot, scrollInsets: insets, onLink: selectLink,
                              onReady: onReady, onCorruptArchive: {
                                  damagedCopy = true
                                  chrome = ReadingChrome()
                                  onCorruptCopy()
                              }, onScroll: updateChrome,
                              initialProgress: checkpoint.latest ?? article.readingProgress,
                              onProgress: recordProgress)
        }
    }

    private var titleBar: some View {
        HStack(spacing: 8) {
            Button("Done", systemImage: "checkmark") { dismiss() }
                .labelStyle(.iconOnly)
                .font(.title3.weight(.semibold))
                .frame(minWidth: 44, minHeight: 44)
                .actionHint("Done")
            Text(article.displayTitle)
                .font(.headline)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("reader-title")
        }
        .tint(.primary)
        .frame(height: titleHeight)
        .padding(.horizontal, 16)
        .libraryGlass(Capsule())
        .padding(.horizontal, 12)
        .padding(.vertical, titleMargin)
    }

    private var readingControls: some View {
        HStack(spacing: 12) {
            readingButton("Close reader", icon: "checkmark", identifier: "reader-close") {
                dismiss()
            }
            readingButton("Mark unread", icon: "envelope.badge", identifier: "reader-mark-unread") {
                onMarkUnread()
                dismiss()
            }
            readingButton(article.archived ? "Unarchive" : "Archive",
                          icon: article.archived ? "tray.and.arrow.up" : "archivebox",
                          identifier: "reader-archive") {
                onArchive()
                dismiss()
            }
            if article.snapshot.interactive != nil && !damagedCopy {
                ActionIcon(title: showStaticCopy ? "Interactive copy" : "Static copy",
                           symbol: showStaticCopy ? "play.rectangle" : "doc.richtext",
                           symbolSize: 27, targetSize: controlHeight) {
                    changeCopy(toStatic: !showStaticCopy)
                }
            }
        }
        .buttonStyle(.plain)
        .labelStyle(.iconOnly)
        .padding(.horizontal, 10)
        .padding(.vertical, controlPadding)
        .libraryGlass(Capsule())
        .padding(.bottom, controlMargin)
    }

    private func readingButton(_ title: String, icon: String, identifier: String,
                               action: @escaping () -> Void) -> some View {
        ActionIcon(title: title, symbol: icon, symbolSize: 27, targetSize: controlHeight, action: action)
            .accessibilityIdentifier(identifier)
    }

    private func recordProgress(_ progress: Double) {
        checkpoint.record(progress, save: onProgress)
    }

    private func updateChrome(_ chrome: ReadingChrome) {
        self.chrome = chrome
    }

    private func changeCopy(toStatic: Bool) {
        chrome = ReadingChrome()
        showStaticCopy = toStatic
    }

    private func selectLink(_ selection: ReaderLink) {
        link = selection
    }
}

private struct ReaderLinkSheet: View {
    let url: URL
    let headline: String?
    let savedTitle: String?
    let isOnline: Bool
    let publishers: [PublisherLogin]
    let save: (URL) -> Void
    let open: (URL, CaptureBrowser?) -> Void
    let copy: (URL) -> Void
    let share: (URL) -> Void

    @State private var detent: PresentationDetent = .height(244)
    @StateObject private var browser = CaptureBrowser(isPreview: true)
    @State private var startedPreview = false
    @State private var handedOff = false

    private var canPreview: Bool { NewsletterImageRequest.isLivePreviewEligible(url) }
    private var isExpanded: Bool { detent == .large }
    private var actionURL: URL { browser.previewActionURL ?? url }

    var body: some View {
        VStack(spacing: 16) {
            LinkPreviewHeader(url: actionURL,
                              savedTitle: actionURL == url ? savedTitle : nil,
                              headline: actionURL == url ? headline : nil, liveTitle: browser.currentTitle)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 18) {
                ActionIcon(title: "Save", symbol: "tray.and.arrow.down") { save(actionURL) }.libraryGlass(Circle())
                ActionIcon(title: "Open", symbol: "safari", action: openPage).libraryGlass(Circle())
                ActionIcon(title: "Copy", symbol: "doc.on.doc") { copy(actionURL) }.libraryGlass(Circle())
                ActionIcon(title: "Share", symbol: "square.and.arrow.up") { share(actionURL) }.libraryGlass(Circle())
            }
            .foregroundStyle(Color.accentColor)
            ZStack(alignment: .top) {
                if canPreview && isOnline {
                    ExpandedPage(browser: browser)
                        // Keep WebKit attached with a usable viewport while the sheet is collapsed.
                        .frame(height: isExpanded ? nil : 640)
                        .frame(height: isExpanded ? nil : 0, alignment: .top)
                        .clipped()
                        .opacity(isExpanded ? 1 : 0.01)
                        .allowsHitTesting(isExpanded)
                        .accessibilityHidden(!isExpanded)
                }
                if isExpanded {
                    if !canPreview {
                        ContentUnavailableView("Use Open to visit this link", systemImage: "hand.raised")
                    } else if !isOnline {
                        ContentUnavailableView("Preview unavailable offline", systemImage: "wifi.slash")
                    }
                } else {
                    Button("Swipe up to preview") { detent = .large }
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 20).padding(.top, 24)
        .frame(maxHeight: .infinity, alignment: .top)
        .presentationDetents([.height(244), .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .presentationContentInteraction(.scrolls)
        .task(id: isOnline) {
            guard canPreview, !handedOff else { return }
            if !isOnline {
                browser.suspendPreview()
                startedPreview = false
            } else if !startedPreview {
                browser.navigate(to: actionURL, readerPublishers: publishers)
                startedPreview = true
            }
        }
        .onDisappear {
            if !handedOff { browser.suspendPreview() }
        }
    }

    private func openPage() {
        guard isOnline, startedPreview, browser.errorMessage == nil, !browser.previewNavigationPending else {
            open(actionURL, nil)
            return
        }
        handedOff = true
        browser.openPreview()
        open(actionURL, browser)
    }
}

private struct ExpandedPage: View {
    @ObservedObject var browser: CaptureBrowser

    var body: some View {
        VStack(spacing: 6) {
            if let host = browser.currentURL?.host {
                Text(host).font(.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
            }
            if browser.isLoading { ProgressView() }
            if let error = browser.errorMessage { Text(error).font(.footnote) }
            LiveWebView(browser: browser)
                .clipShape(RoundedRectangle(cornerRadius: 15))
        }
    }
}

private struct ActivitySheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
