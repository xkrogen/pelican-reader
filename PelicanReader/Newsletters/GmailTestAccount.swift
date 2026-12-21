#if DEBUG
import UIKit

// Test responses enter through the real Gmail API decoder and library save path.
@MainActor
final class GmailTestAccount: GmailAuthorization {
    private var connected = ProcessInfo.processInfo.arguments.contains("-gmail-test-connected")
    private let identity = GmailCredentials(account: GmailAccount(id: "fixture-account", email: nil),
                                            accessToken: "fixture-token")

    let isConfigured = true
    var hasStoredSession: Bool { connected }

    func connect(presenting: UIViewController) async throws -> GmailCredentials {
        connected = true
        return identity
    }

    func credentials() async throws -> GmailCredentials? { connected ? identity : nil }
    func disconnect() async throws { signOut() }
    func signOut() { connected = false }

    static func service() -> GmailNewsletterService {
        GmailNewsletterService(authorization: Self(), client: GmailNewsletterClient { request in
            guard let url = request.url, url.host == "gmail.googleapis.com",
                  request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-token"
            else { throw URLError(.badURL) }
            let json: String
            switch url.path {
            case "/gmail/v1/users/me/labels":
                json = #"{"labels":[{"id":"Label_42","name":"fixture newsletters"}]}"#
            case "/gmail/v1/users/me/messages":
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                guard query?.contains(URLQueryItem(name: "labelIds", value: "Label_42")) == true
                else { throw URLError(.badURL) }
                json = #"{"messages":[{"id":"fixture-issue"}]}"#
            case "/gmail/v1/users/me/messages/fixture-issue":
                let paragraphs = (1...24).map { "<p>Dispatch \($0) from the harbor. Today the fishing boats returned before sunrise.</p>" }
                let html = "<p>A newsletter from the Gmail API fixture.</p>" + paragraphs.joined() + "<p>End of dispatches</p>"
                let body = Data(html.utf8).base64EncodedString()
                json = """
                {"id":"fixture-issue","payload":{"mimeType":"text/html",
                "headers":[{"name":"Subject","value":"From Gmail to Pelican"}],
                "body":{"data":"\(body)"}}}
                """
            default: throw URLError(.badURL)
            }
            guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            else { throw URLError(.badServerResponse) }
            return (Data(json.utf8), response)
        })
    }
}
#endif
