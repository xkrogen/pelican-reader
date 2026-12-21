import Foundation
import SwiftUI
import WebKit

struct PublisherLogin: Codable, Equatable, Identifiable {
    let url: URL

    var id: String {
        let host = url.host()!.lowercased()
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    var name: String { id }

    init?(input: String) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = text.contains("://") ? text : "https://" + text
        guard let parsed = LinkInput.parse(address), let host = parsed.host()?.lowercased(),
              host.contains("."), !host.hasSuffix("."),
              parsed.port == nil,
              let origin = URL(string: "https://\(host)/") else { return nil }
        url = origin
    }

    private enum CodingKeys: String, CodingKey { case url }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedURL = try container.decode(URL.self, forKey: .url)
        guard let login = PublisherLogin(input: decodedURL.absoluteString), login.url == decodedURL else {
            throw DecodingError.dataCorruptedError(forKey: .url, in: container,
                                                   debugDescription: "Invalid publisher URL")
        }
        self = login
    }
}

struct PublisherLoginSelection {
    private(set) var publisher: PublisherLogin?

    mutating func observe(_ url: URL?) {
        guard publisher == nil, let url else { return }
        publisher = PublisherLogin(input: url.absoluteString)
    }

    mutating func choose(_ input: String) -> URL? {
        guard let login = PublisherLogin(input: input) else { return nil }
        publisher = login
        return login.url
    }
}

struct PublisherWebsitesSection: View {
    let store: LibraryStore
    var refreshToken = false
    let openBrowser: (URL?) -> Void
    let addLogin: () -> Void
    let reportError: (Error) -> Void
    @Environment(\.scenePhase) private var scenePhase

    @State private var cookieDomains: Set<String> = []

    var body: some View {
        Section {
            Button("Open browser", systemImage: "safari") { openBrowser(nil) }
            ForEach(store.publisherLogins) { login in
                Button { openBrowser(login.url) } label: {
                    PublisherWebsiteRow(login: login, hasCookies: cookieDomains.contains(login.id))
                }
                .accessibilityIdentifier(login.id)
                .swipeActions {
                    Button("Remove", role: .destructive) {
                        do { try store.removePublisher(login) }
                        catch { reportError(error) }
                    }
                }
            }
            Button("Add Login", systemImage: "plus", action: addLogin)
        } header: {
            Text("Publisher websites")
        } footer: {
            Text("Use Add Login to sign in on a publisher’s website. Pelican uses that browser session to open and save articles. Status reflects the last page you visited. Cookies alone can’t confirm access. Removing a site leaves its cookies in the browser.")
        }
        .task { await refreshCookies() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refreshCookies() } }
        }
        .onChange(of: refreshToken) { _, showing in
            if !showing { Task { await refreshCookies() } }
        }
    }

    private func refreshCookies() async {
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        cookieDomains = Set(store.publisherLogins.compactMap { login in
            cookies.contains { cookie in
                let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                return login.id == domain || login.id.hasSuffix("." + domain) || domain.hasSuffix("." + login.id)
            } ? login.id : nil
        })
    }
}

private struct PublisherWebsiteRow: View {
    let login: PublisherLogin
    let hasCookies: Bool
    @State private var icon: UIImage?
    @State private var title: String?

    var body: some View {
        HStack(spacing: 12) {
            if let icon {
                Image(uiImage: icon).resizable().scaledToFit().frame(width: 28, height: 28)
                    .padding(4).background(.white, in: RoundedRectangle(cornerRadius: 9))
            } else {
                Image(systemName: "globe").frame(width: 24, height: 24)
            }
            VStack(alignment: .leading) {
                Text(title ?? login.name).lineLimit(2)
                if title != nil { Text(login.name).font(.caption).foregroundStyle(.secondary) }
                Group {
                    switch PublisherSessionEvidence.shared.signals[login.id] {
                    case .signedIn:
                        Label("Sign-in detected", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    case .signInRequired:
                        Label("Sign-in required", systemImage: "xmark.circle.fill").foregroundStyle(.orange)
                    case nil:
                        Label(hasCookies ? "Cookies saved · Sign-in unknown" : "Sign-in unknown",
                              systemImage: "questionmark.circle").foregroundStyle(.secondary)
                    }
                }
                .font(.caption).labelStyle(.titleAndIcon)
            }
        }
        .padding(.vertical, 4)
        .task(id: login.id) {
            async let imageData = SenderFavicon.fetch(domain: login.id)
            async let head = NewsletterImageRequest.pageHeadResponse(login.url)
            if let response = await head { title = LinkPreviewHeader.title(response.data) }
            if let data = await imageData { icon = UIImage(data: data) }
        }
    }
}

/// Only observe a page the reader chose to load. A cookie alone cannot prove access.
@MainActor @Observable
final class PublisherSessionEvidence {
    static let shared = PublisherSessionEvidence()
    enum Signal { case signedIn, signInRequired }
    private(set) var signals: [String: Signal] = [:]

    func inspect(_ browser: CaptureBrowser) async {
        let view = browser.webView
        guard !browser.isLoading, let url = view.url,
              let site = PublisherLogin(input: url.absoluteString) else { return }
        let script = #"""
        const visible = el => el.getClientRects().length && getComputedStyle(el).visibility === "visible";
        const actions = [...document.querySelectorAll('a,button,[role=button]')].filter(visible);
        if (actions.some(el => /^(log\s*out|sign\s*out)$/i.test((el.innerText || el.getAttribute('aria-label') || '').trim()))) return "in";
        if ([...document.querySelectorAll('input[type=password]')].some(el => visible(el) && el.autocomplete === 'current-password')) return "out";
        return "";
        """#
        let result = try? await view.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .defaultClient) as? String
        var signal: Signal?
        if result == "in" { signal = .signedIn }
        else if result == "out" { signal = .signInRequired }
        else if (try? await CaptureAccessGate.detect(in: view)) == .signIn { signal = .signInRequired }
        guard !Task.isCancelled, view.url == url else { return }
        signals[site.id] = signal
    }
}
