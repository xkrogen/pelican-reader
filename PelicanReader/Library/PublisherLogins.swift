import Foundation
import SwiftUI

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
    let openBrowser: (URL?) -> Void
    let addLogin: () -> Void
    let reportError: (Error) -> Void

    var body: some View {
        Section {
            Button("Open browser", systemImage: "safari") { openBrowser(nil) }
            ForEach(store.publisherLogins) { login in
                Button(login.name, systemImage: "person.crop.circle") { openBrowser(login.url) }
                    .swipeActions {
                        Button("Remove", role: .destructive) {
                            do { try store.removePublisher(login) }
                            catch { reportError(error) }
                        }
                    }
            }
            Button("Add Login", systemImage: "plus", action: addLogin)
        } header: {
            Text("Websites")
        } footer: {
            Text("Removing a website removes it from this list. Its browser cookies and sign-in may remain.")
        }
    }
}
