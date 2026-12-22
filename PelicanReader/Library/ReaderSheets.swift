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
                    .task(id: browser.isLoading) {
                        if !browser.isLoading { await PublisherSessionEvidence.shared.inspect(browser) }
                    }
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

    @Environment(\.dismiss) private var dismiss
    @StateObject private var browser = CaptureBrowser()
    @State private var address = ""
    @State private var initialPageURL: URL?
    @State private var isCapturing = false
    @State private var savedPage: URL?
    @State private var errorMessage: String?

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
                    .task(id: browser.isLoading) {
                        if !browser.isLoading { await PublisherSessionEvidence.shared.inspect(browser) }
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
                if let initialURL {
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
    private struct SelectedLink: Identifiable {
        let url: URL
        var id: URL { url }
    }

    private enum LinkDestination: Identifiable {
        case browser(URL)
        case share(URL)

        var id: String {
            switch self {
            case let .browser(url): "browser:\(url)"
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
    @State private var link: SelectedLink?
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
            ReaderLinkSheet(url: selection.url, savedTitle: savedTitle(selection.url),
                            isOnline: isOnline, publishers: publishers) {
                do {
                    try onSaveLink(selection.url)
                    linkNotice = "Link saved"
                } catch { saveError = error.localizedDescription }
                link = nil
            } open: { destination in
                nextDestination = .browser(destination)
                link = nil
            } copy: {
                UIPasteboard.general.string = selection.url.absoluteString
                linkNotice = "Link copied"
                link = nil
            } share: {
                nextDestination = .share(selection.url)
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
            case let .browser(url):
                BrowserSheet(initialURL: url, readerPublishers: publishers, onSavePage: onSaveLink)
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

    private func selectLink(_ url: URL) {
        link = SelectedLink(url: url)
    }
}

private struct ReaderLinkSheet: View {
    let url: URL
    let savedTitle: String?
    let isOnline: Bool
    let publishers: [PublisherLogin]
    let save: () -> Void
    let open: (URL) -> Void
    let copy: () -> Void
    let share: () -> Void

    @State private var detent: PresentationDetent = .height(244)
    @State private var liveTitle: String?
    @State private var publisherURL: URL?

    var body: some View {
        VStack(spacing: 16) {
            LinkPreviewHeader(url: url, savedTitle: savedTitle, isOnline: isOnline, liveTitle: liveTitle) { destination in
                // Enter a known publisher directly so its cookies apply to the first request.
                if destination.host != url.host, destination.scheme == "https",
                   CaptureBrowser.canRetry(destination, publishers: publishers) {
                    publisherURL = destination
                }
            }
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 18) {
                ActionIcon(title: "Save", symbol: "tray.and.arrow.down", action: save).libraryGlass(Circle())
                ActionIcon(title: "Open", symbol: "safari") { open(publisherURL ?? url) }.libraryGlass(Circle())
                ActionIcon(title: "Copy", symbol: "doc.on.doc", action: copy).libraryGlass(Circle())
                ActionIcon(title: "Share", symbol: "square.and.arrow.up", action: share).libraryGlass(Circle())
            }
            .foregroundStyle(Color.accentColor)
            if detent == .large {
                if !NewsletterImageRequest.isLivePreviewEligible(url) {
                    ContentUnavailableView("Use Open to visit this link", systemImage: "hand.raised")
                } else if isOnline {
                    ExpandedPage(url: publisherURL ?? url, publishers: publishers, liveTitle: $liveTitle)
                } else {
                    ContentUnavailableView("Preview unavailable offline", systemImage: "wifi.slash")
                }
            } else {
                Button("Swipe up to preview") { detent = .large }
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 20).padding(.top, 24)
        .frame(maxHeight: .infinity, alignment: .top)
        .presentationDetents([.height(244), .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .presentationContentInteraction(.scrolls)
    }
}

private struct ExpandedPage: View {
    let url: URL
    let publishers: [PublisherLogin]
    @Binding var liveTitle: String?
    @StateObject private var browser = CaptureBrowser()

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
        .task { browser.navigate(to: url, readerPublishers: publishers) }
        .onChange(of: browser.currentTitle) { _, title in
            if liveTitle == nil, let title { liveTitle = title }
        }
        .onDisappear { browser.webView.stopLoading() }
    }
}

private struct ActivitySheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
