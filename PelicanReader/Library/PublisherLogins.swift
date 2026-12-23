import Foundation
import SwiftUI
import WebKit

struct PublisherLogin: Codable, Equatable, Identifiable {
    let url: URL
    var metadata: Metadata?

    struct Metadata: Codable, Equatable {
        let title: String?
        let icon: Data?

        @MainActor
        static func fetch(for login: PublisherLogin) async -> Self? {
            // Only inspect the public homepage, never a signed-in page or identity provider.
            guard let page = await NewsletterImageRequest.pageHeadResponse(login.url),
                  !Task.isCancelled else { return nil }
            let title = LinkPreviewHeader.title(page.data)
            let icon = await SenderFavicon.fetch(domain: login.id, pageHead: { url in
                if url == login.url || url == page.url { return page }
                return await NewsletterImageRequest.pageHeadResponse(url)
            }, download: NewsletterImageRequest.download)
            return Self(title: title, icon: icon)
        }
    }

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

    private enum CodingKeys: String, CodingKey { case url, metadata }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedURL = try container.decode(URL.self, forKey: .url)
        guard let login = PublisherLogin(input: decodedURL.absoluteString), login.url == decodedURL else {
            throw DecodingError.dataCorruptedError(forKey: .url, in: container,
                                                   debugDescription: "Invalid publisher URL")
        }
        self = login
        metadata = try? container.decode(Metadata.self, forKey: .metadata)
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
            Text("Use Add Login to sign in on a publisher’s website. Pelican uses that browser session to open and save articles. Saved cookies don’t guarantee you’re still logged in. Removing a site doesn’t clear its cookies from the browser.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            ForEach(store.publisherLogins) { login in
                Button { openBrowser(login.url) } label: {
                    PublisherWebsiteRow(login: login, icon: store.sourceIcon(for: login),
                                        hasCookies: cookieDomains.contains(login.id))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(login.id)
                .swipeActions {
                    Button("Remove", role: .destructive) {
                        do { try store.removePublisher(login) }
                        catch { reportError(error) }
                    }
                }
            }
            Button(action: addLogin) {
                HStack(spacing: 12) {
                    Image(systemName: "plus").frame(width: 42)
                    Text("Add Login")
                }
            }
        } header: {
            Text("Publisher websites")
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
    let icon: Data?
    let hasCookies: Bool

    var body: some View {
        HStack(spacing: 12) {
            SourceBadge(source: login.metadata?.title ?? login.name, icon: icon)
            VStack(alignment: .leading, spacing: 5) {
                Text(login.metadata?.title ?? login.name).lineLimit(2)
                if login.metadata?.title != nil || hasCookies {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { details }
                            .fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: 4) { details }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .padding(.vertical, 2)
    }

    @ViewBuilder private var details: some View {
        if login.metadata?.title != nil { Text(login.name) }
        if hasCookies {
            HStack(spacing: 4) {
                Image(systemName: "checkmark.circle").accessibilityHidden(true)
                Text("Cookies saved")
            }
        }
    }
}
