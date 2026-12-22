import Foundation
import Testing
import UIKit
@testable import PelicanReader

@MainActor
struct GmailNewsletterServiceTests {
    @Test func successfulFetchTimeIsScopedAndSurvivesRestart() async throws {
        let suite = "GmailNewsletterServiceTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let auth = TestGmailAuthorization(accountID: "timestamp-account")
        let client = GmailNewsletterClient(execute: newsletterPollResponse)
        let service = GmailNewsletterService(authorization: auth, client: client, defaults: defaults)
        await service.refresh(label: "newsletters", shouldImport: { _ in false }, save: { _ in })
        let date = try #require(service.lastSuccessfulFetch(label: "newsletters"))
        #expect(service.lastSuccessfulFetch(label: "other") == nil)
        auth.credentialError = URLError(.notConnectedToInternet)
        await service.refresh(label: "newsletters", shouldImport: { _ in false }, save: { _ in })
        #expect(service.lastSuccessfulFetch(label: "newsletters") == date)
        auth.credentialError = nil
        let restarted = GmailNewsletterService(authorization: auth, client: client, defaults: defaults)
        await restarted.refresh(label: "other", shouldImport: { _ in false }, save: { _ in })
        #expect(restarted.lastSuccessfulFetch(label: "newsletters") == date)
        let other = GmailNewsletterService(authorization: TestGmailAuthorization(accountID: "other-account"), client: client, defaults: defaults)
        await other.refresh(label: "other", shouldImport: { _ in false }, save: { _ in })
        #expect(other.lastSuccessfulFetch(label: "newsletters") == nil)
    }

    @Test func restoresSessionAndUsesRefreshedBearerToken() async throws {
        let auth = TestGmailAuthorization(accountID: "one", token: "refreshed")
        let service = GmailNewsletterService(authorization: auth, client: GmailNewsletterClient { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer refreshed")
            return try newsletterPollResponse(request)
        })
        var imported: [String] = []
        await service.refresh(label: "newsletters", shouldImport: { _ in true }) { imported.append($0.sourceID) }
        #expect(auth.credentialRequests == 1)
        #expect(service.account?.id == "one")
        #expect(imported == ["gmail:3:one:issue"])
    }

    @Test func pollingDeduplicatesPerAccountAcrossServiceRestart() async {
        let client = GmailNewsletterClient(execute: newsletterPollResponse)
        let firstAuth = TestGmailAuthorization(accountID: "one")
        let firstSession = GmailNewsletterService(authorization: firstAuth, client: client)
        var identities = Set<String>()
        func poll(_ service: GmailNewsletterService) async {
            await service.refresh(label: "newsletters", shouldImport: { !identities.contains($0) }) { item in
                #expect(identities.insert(item.sourceID).inserted)
            }
        }
        await poll(firstSession)
        await poll(GmailNewsletterService(authorization: firstAuth, client: client))
        await poll(GmailNewsletterService(authorization: TestGmailAuthorization(accountID: "two"), client: client))
        #expect(identities == ["gmail:3:one:issue", "gmail:3:two:issue"])
    }

    @Test func rehydratesOnlyFromTheOriginalAccountWithoutCheckingItsLabel() async throws {
        let auth = TestGmailAuthorization(accountID: "original")
        let service = GmailNewsletterService(authorization: auth, client: GmailNewsletterClient { request in
            let url = try #require(request.url)
            #expect(url.path == "/gmail/v1/users/me/messages/old-issue")
            return gmailMessageResponse(url)
        })
        await #expect(throws: GmailAuthorizationError.wrongAccount) {
            try await service.rehydrate(sourceID: "gmail:5:other:old-issue")
        }
        let result = try await service.rehydrate(sourceID: "gmail:8:original:old-issue")
        #expect(result.sourceID == "gmail:8:original:old-issue")
    }

    @Test func cancellingConsentDoesNotClearAStoredSessionOrShowFailure() async {
        let auth = TestGmailAuthorization(accountID: "one")
        auth.connectError = CancellationError()
        let service = GmailNewsletterService(authorization: auth, client: GmailNewsletterClient(execute: newsletterPollResponse))
        await service.refresh(label: "newsletters", shouldImport: { _ in false }, save: { _ in })
        let connected = await service.connect(presenting: UIViewController())
        #expect(!connected)
        #expect(service.account?.id == "one")
        #expect(service.hasStoredSession)
        #expect(service.statusMessage == nil)
        #expect(auth.signOutCount == 0)
    }

    @Test func offlinePollKeepsStoredSessionAndCanRetry() async {
        let auth = TestGmailAuthorization(accountID: "one")
        auth.credentialError = URLError(.notConnectedToInternet)
        let service = GmailNewsletterService(authorization: auth, client: GmailNewsletterClient(execute: newsletterPollResponse))
        var imported: [String] = []
        await service.refresh(label: "newsletters", shouldImport: { _ in true }) { imported.append($0.sourceID) }
        #expect(service.hasStoredSession)
        #expect(service.statusMessage?.contains("online") == true)
        #expect(imported.isEmpty)
        auth.credentialError = nil
        await service.refresh(label: "newsletters", shouldImport: { _ in true }) { imported.append($0.sourceID) }
        #expect(imported == ["gmail:3:one:issue"])
        #expect(auth.signOutCount == 0)
    }

    @Test func unauthorizedServerResponseSignsOutWithoutErasingTheLibrary() async {
        let auth = TestGmailAuthorization(accountID: "one")
        let service = GmailNewsletterService(authorization: auth, client: GmailNewsletterClient { request in
            gmailResponse(try #require(request.url), "{}", status: 401)
        })
        await service.refresh(label: "newsletters", shouldImport: { _ in true }) { _ in Issue.record("Unexpected import") }
        #expect(!service.hasStoredSession)
        #expect(service.account == nil)
        #expect(auth.signOutCount == 1)
        #expect(service.statusMessage?.contains("Reconnect") == true)
    }

    @Test func disconnectDuringMessageFetchPreventsStaleSave() async {
        let auth = TestGmailAuthorization(accountID: "one")
        let gate = GmailRequestGate()
        let service = GmailNewsletterService(authorization: auth, client: GmailNewsletterClient { request in
            let url = try #require(request.url)
            if url.lastPathComponent == "issue" { await gate.pause() }
            return try newsletterPollResponse(request)
        })
        let polling = Task {
            await service.refresh(label: "newsletters", shouldImport: { _ in true }) { _ in
                Issue.record("A disconnected session cannot save an in-flight result")
            }
        }
        await gate.waitUntilPaused()
        await service.disconnect()
        await gate.resume()
        await polling.value
        #expect(auth.disconnectCount == 1)
        #expect(!service.hasStoredSession)
        #expect(!service.isRefreshing)
        #expect(service.statusMessage == nil)
    }

    @Test func onlyMatchingOAuthClientAndCallbackSchemeEnableConnection() {
        let client = "123-abc.apps.googleusercontent.com"
        #expect(GoogleGmailAuthorization.validateClientID(client, registeredSchemes: ["com.googleusercontent.apps.123-abc"]) == client)
        #expect(GoogleGmailAuthorization.validateClientID(client, registeredSchemes: ["com.googleusercontent.apps.other"]) == nil)
        #expect(GoogleGmailAuthorization.validateClientID(".apps.googleusercontent.com", registeredSchemes: ["com.googleusercontent.apps."]) == nil)
    }

    @Test(arguments: [nil, "123-old.apps.googleusercontent.com"] as [String?])
    func unboundOAuthSessionRequiresReconnect(storedClientID: String?) async throws {
        let suite = "GmailNewsletterServiceTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(storedClientID, forKey: GoogleGmailAuthorization.storedClientIDKey)
        let authorization = GoogleGmailAuthorization(
            clientID: "123-new.apps.googleusercontent.com",
            registeredSchemes: ["com.googleusercontent.apps.123-new"],
            defaults: defaults,
            googleSignIn: { preconditionFailure("Silent restore must never reach the SDK") }
        )
        let client = GmailNewsletterClient(execute: { _ in
            preconditionFailure("An unbound Gmail session must never call the API")
        })
        let service = GmailNewsletterService(authorization: authorization, client: client)
        #expect(service.isConfigured)
        #expect(!service.hasStoredSession)
        await service.refresh(label: "newsletters", shouldImport: { _ in true }) { _ in
            Issue.record("An unbound Gmail session must never import a newsletter")
        }
        #expect(service.account == nil)
    }
}

private func newsletterPollResponse(_ request: URLRequest) throws -> (Data, URLResponse) {
    let url = try #require(request.url)
    switch url.lastPathComponent {
    case "labels": return gmailResponse(url, gmailLabelResponse)
    case "messages": return gmailResponse(url, #"{"messages":[{"id":"issue"}]}"#)
    default: return gmailMessageResponse(url)
    }
}

@MainActor
private final class TestGmailAuthorization: GmailAuthorization {
    let isConfigured = true
    var hasStoredSession = true
    var connectError: Error?
    var credentialError: Error?
    private let initial: GmailCredentials
    private(set) var credentialRequests = 0
    private(set) var disconnectCount = 0
    private(set) var signOutCount = 0

    init(accountID: String, token: String = "fixture") {
        initial = GmailCredentials(account: GmailAccount(id: accountID, email: nil), accessToken: token)
    }

    func connect(presenting: UIViewController) async throws -> GmailCredentials {
        if let connectError { throw connectError }
        hasStoredSession = true
        return initial
    }

    func credentials() async throws -> GmailCredentials? {
        credentialRequests += 1
        if let credentialError { throw credentialError }
        return hasStoredSession ? initial : nil
    }

    func disconnect() async throws {
        disconnectCount += 1
        signOut()
    }

    func signOut() {
        signOutCount += 1
        hasStoredSession = false
    }
}

private actor GmailRequestGate {
    private var operation: CheckedContinuation<Void, Never>?
    private var observer: CheckedContinuation<Void, Never>?

    func pause() async {
        await withCheckedContinuation {
            operation = $0
            observer?.resume()
            observer = nil
        }
    }

    func waitUntilPaused() async {
        guard operation == nil else { return }
        await withCheckedContinuation { observer = $0 }
    }

    func resume() {
        operation?.resume()
        operation = nil
    }
}
