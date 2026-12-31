import Foundation
import Testing
import UIKit
@testable import PelicanReader

@MainActor
struct GmailHistoryTests {
    @Test func historyQueriesPaginateAndSkipKnownMessages() async throws {
        var listQueries: [[URLQueryItem]] = []
        var downloaded: [String] = []
        let client = GmailNewsletterClient { request in
            let url = try #require(request.url)
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let json: String
            switch url.path {
            case "/gmail/v1/users/me/labels":
                json = #"{"labels":[{"id":"a","name":"first"},{"id":"b","name":"second"}]}"#
            case "/gmail/v1/users/me/messages":
                listQueries.append(query)
                if query.contains(URLQueryItem(name: "pageToken", value: "next")) {
                    json = #"{"messages":[{"id":"known"},{"id":"new"}]}"#
                } else {
                    json = #"{"messages":[{"id":"known"}],"nextPageToken":"next"}"#
                }
            default:
                downloaded.append(url.lastPathComponent)
                json = #"{"id":"new","payload":{"mimeType":"text/plain","body":{"data":"SGVsbG8"}}}"#
            }
            return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let now = Date(timeIntervalSince1970: 10_000_000)
        let result = try await client.sync(accessToken: "fixture", accountID: "account", labelName: "first", now: now,
                                           historyDays: nil, shouldImport: { !$0.hasSuffix(":known") }, save: { _ in })
        #expect(result.imported == 1)
        #expect(downloaded == ["new"])
        #expect(listQueries.count == 2)
        #expect(listQueries.allSatisfy { !$0.contains(where: { $0.name == "q" }) })
        #expect(listQueries.allSatisfy { $0.contains(URLQueryItem(name: "labelIds", value: "a")) })
        listQueries = []
        _ = try await client.sync(accessToken: "fixture", accountID: "account", labelName: "second", now: now,
                                  historyDays: 30, shouldImport: { _ in false }, save: { _ in })
        #expect(listQueries.allSatisfy { $0.contains(URLQueryItem(name: "q", value: "after:7408000")) })
        #expect(listQueries.allSatisfy { $0.contains(URLQueryItem(name: "labelIds", value: "b")) })
        await #expect(throws: GmailNewsletterClient.Failure.invalidHistoryDays) {
            try await client.sync(accessToken: "fixture", accountID: "account", labelName: "first",
                                  historyDays: 0, shouldImport: { _ in false }, save: { _ in })
        }
    }

    @Test func serviceReportsFailureAndCancellation() async {
        let auth = HistoryAuthorization()
        let failed = GmailNewsletterService(authorization: auth, client: GmailNewsletterClient { _ in
            throw URLError(.notConnectedToInternet)
        })
        let failure = await failed.refresh(label: "first", historyDays: nil, shouldImport: { _ in false }, save: { _ in })
        #expect(failure == .failure)
        #expect(failed.statusMessage != nil)
        let cancelled = GmailNewsletterService(authorization: auth, client: GmailNewsletterClient { _ in
            throw CancellationError()
        })
        let outcome = await cancelled.refresh(label: "first", shouldImport: { _ in false }, save: { _ in })
        #expect(outcome == .cancelled)
    }
}

@MainActor
private final class HistoryAuthorization: GmailAuthorization {
    let isConfigured = true
    var hasStoredSession = true
    private let identity = GmailCredentials(account: GmailAccount(id: "account", email: nil), accessToken: "fixture")
    func connect(presenting: UIViewController) async throws -> GmailCredentials { identity }
    func credentials() async throws -> GmailCredentials? { identity }
    func disconnect() async throws { hasStoredSession = false }
    func signOut() { hasStoredSession = false }
}
