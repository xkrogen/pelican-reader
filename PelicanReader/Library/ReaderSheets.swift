import SwiftUI
import UIKit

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
}

struct BrowserSheet: View {
    let initialURL: URL?
    var readerPublishers: [PublisherLogin]?
    var onSnapshot: ((PageSnapshot, URL?) throws -> Void)?

    @Environment(\.dismiss) private var dismiss
    @StateObject private var browser = CaptureBrowser()
    @State private var address = ""
    @State private var initialPageURL: URL?
    @State private var isCapturing = false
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
            }
            .navigationTitle("Browser")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                if onSnapshot != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Save Offline", action: capture)
                            .accessibilityHint("Saves the current page for offline reading")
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

    private func capture() {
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
    @State private var savedLink = false
    @State private var saveError: String?
    @State private var chrome = ReadingChrome()
    @ScaledMetric(relativeTo: .headline) private var titleHeight: CGFloat = 48
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let titleMargin: CGFloat = 6
    private let controlHeight: CGFloat = 56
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
        .sheet(item: $link, onDismiss: {
            presentedDestination = nextDestination
            nextDestination = nil
        }) { selection in
            VStack(alignment: .leading, spacing: 12) {
                LinkPreviewHeader(url: selection.url, savedTitle: savedTitle(selection.url), isOnline: isOnline)
                HStack(spacing: 8) {
                    Button("Save", systemImage: "tray.and.arrow.down") {
                        do {
                            try onSaveLink(selection.url)
                            link = nil
                            savedLink = true
                        } catch {
                            link = nil
                            saveError = error.localizedDescription
                        }
                    }
                    Button("Open", systemImage: "safari") {
                        nextDestination = .browser(selection.url)
                        link = nil
                    }
                    Button("Share", systemImage: "square.and.arrow.up") {
                        nextDestination = .share(selection.url)
                        link = nil
                    }
                }
                .buttonStyle(.bordered)
                .labelStyle(.titleAndIcon)
            }
            .buttonStyle(.bordered)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
            .presentationDetents([.height(252), .medium, .large])
            .presentationDragIndicator(.visible)
        }
        .alert("Could not save link", isPresented: Binding(
            get: { saveError != nil }, set: { if !$0 { saveError = nil } }
        )) { Button("OK", role: .cancel) {} } message: { Text(saveError ?? "") }
        .overlay(alignment: .top) {
            if savedLink {
                Label("Link saved", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold)).padding()
                    .libraryGlass(Capsule()).padding(.top, 12)
                    .accessibilityElement(children: .combine)
                    .allowsHitTesting(false)
                    .task {
                        UIAccessibility.post(notification: .announcement, argument: "Link saved")
                        try? await Task.sleep(for: .seconds(3))
                        savedLink = false
                    }
            }
        }
        .sheet(item: $presentedDestination) { destination in
            switch destination {
            case let .browser(url):
                BrowserSheet(initialURL: url, readerPublishers: publishers)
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
                                     onScroll: updateChrome)
        } else {
            OfflineReaderView(snapshot: article.snapshot, scrollInsets: insets, onLink: selectLink,
                              onReady: onReady, onCorruptArchive: {
                                  damagedCopy = true
                                  chrome = ReadingChrome()
                                  onCorruptCopy()
                              }, onScroll: updateChrome)
        }
    }

    private var titleBar: some View {
        HStack(spacing: 8) {
            Button("Done") { dismiss() }
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44)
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
        HStack(spacing: 6) {
            readingButton("Close", icon: "xmark", identifier: "reader-close") {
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
                Menu {
                    Button(showStaticCopy ? "Interactive copy" : "Static copy") {
                        changeCopy(toStatic: !showStaticCopy)
                    }
                } label: {
                    Label("Reading options", systemImage: "ellipsis.circle")
                        .frame(width: 62, height: controlHeight)
                        .contentShape(Rectangle())
                }
            }
        }
        .buttonStyle(.plain)
        .labelStyle(.iconOnly)
        .font(.system(size: 22, weight: .semibold))
        .padding(.horizontal, 10)
        .padding(.vertical, controlPadding)
        .libraryGlass(Capsule())
        .padding(.bottom, controlMargin)
    }

    private func readingButton(_ title: String, icon: String, identifier: String,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .frame(width: 62, height: controlHeight)
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier(identifier)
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

private struct ActivitySheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
