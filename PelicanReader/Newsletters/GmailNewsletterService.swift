import Observation
import UIKit

@MainActor
@Observable
final class GmailNewsletterService {
    private let authorization: any GmailAuthorization
    private let client: GmailNewsletterClient
    private let defaults: UserDefaults
    private struct CredentialRequest {
        let id = UUID()
        let task: Task<GmailCredentials?, Error>
    }
    @ObservationIgnored private var credentialRequest: CredentialRequest?
    @ObservationIgnored private var sessionRevision = 0

    private var refreshID: UUID?
    private(set) var account: GmailAccount?
    private(set) var hasStoredSession = false
    private(set) var isAuthorizing = false
    private(set) var statusMessage: String?
    var isConfigured: Bool { authorization.isConfigured }
    var isRefreshing: Bool { refreshID != nil }

    func lastSuccessfulFetch(label: String) -> Date? {
        guard let account else { return nil }
        return defaults.object(forKey: fetchKey(accountID: account.id, label: label)) as? Date
    }

    private func fetchKey(accountID: String, label: String) -> String {
        let identity = [accountID, label].map { Data($0.utf8).base64EncodedString() }.joined(separator: ".")
        return "gmail.lastSuccessfulFetch." + identity
    }

    convenience init() {
        self.init(authorization: GoogleGmailAuthorization(), client: GmailNewsletterClient())
    }

    init(authorization: any GmailAuthorization, client: GmailNewsletterClient, defaults: UserDefaults = .standard) {
        self.authorization = authorization
        self.client = client
        self.defaults = defaults
        hasStoredSession = authorization.hasStoredSession
    }

    @discardableResult
    func connect(presenting: UIViewController) async -> Bool {
        guard isConfigured, !isAuthorizing else { return false }
        isAuthorizing = true
        defer { isAuthorizing = false }
        statusMessage = nil
        sessionRevision += 1
        cancelRefresh()
        await finishCredentialRequest()
        do {
            let credentials = try await authorization.connect(presenting: presenting)
            account = credentials.account
            hasStoredSession = true
            return true
        } catch {
            record(error)
            return false
        }
    }

    func disconnect() async {
        guard isConfigured, !isAuthorizing else { return }
        isAuthorizing = true
        defer { isAuthorizing = false }
        sessionRevision += 1
        cancelRefresh()
        account = nil
        hasStoredSession = false
        statusMessage = nil
        await finishCredentialRequest()
        do {
            try await authorization.disconnect()
        } catch {
            statusMessage = "Gmail was disconnected on this device. To remove access from Google, use your Google Account settings."
        }
    }

    func cancelRefresh() {
        refreshID = nil
    }

    enum RefreshOutcome: Equatable {
        case success(GmailNewsletterClient.SyncResult)
        case failure
        case cancelled
        case unavailable
    }

    @discardableResult
    func refresh(
        label: String,
        historyDays: Int? = 7,
        shouldImport: (String) -> Bool,
        save: (ImportedNewsletter) throws -> Void
    ) async -> RefreshOutcome {
        guard isConfigured, !isAuthorizing, refreshID == nil else { return .unavailable }
        let id = UUID()
        refreshID = id
        defer { if refreshID == id { refreshID = nil } }
        statusMessage = nil

        func checkActive() throws {
            try Task.checkCancellation()
            guard refreshID == id else { throw CancellationError() }
        }

        do {
            let credentials = try await refreshedCredentials()
            try checkActive()
            guard let credentials else { return .unavailable }
            let result = try await client.sync(
                accessToken: credentials.accessToken,
                accountID: credentials.account.id,
                labelName: label,
                historyDays: historyDays,
                checkActive: checkActive,
                shouldImport: shouldImport,
                save: save
            )
            try checkActive()
            let saved = "Saved \(result.imported) \(result.imported == 1 ? "newsletter" : "newsletters")."
            if result.unavailable > 0 {
                statusMessage = "\(saved) Could not download \(result.unavailable)."
            } else {
                defaults.set(Date(), forKey: fetchKey(accountID: credentials.account.id, label: label))
                statusMessage = result.imported == 0 ? "Gmail is up to date." : saved
            }
            return .success(result)
        } catch {
            if refreshID != id || Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                return .cancelled
            }
            if refreshID == id { record(error) }
            return .failure
        }
    }

    func senderDomain(_ identity: GmailNewsletterID) async throws -> String? {
        let revision = sessionRevision
        guard !isAuthorizing, account?.id == identity.accountID,
              let credentials = try await refreshedCredentials(),
              credentials.account.id == identity.accountID else { throw GmailAuthorizationError.wrongAccount }
        let domain = try await client.senderDomain(identity, accessToken: credentials.accessToken)
        guard sessionRevision == revision else { throw CancellationError() }
        return domain
    }

    func rehydrate(sourceID: String) async throws -> ImportedNewsletter {
        guard let identity = GmailNewsletterID(sourceID: sourceID), identity.accountID != "synthetic" else {
            throw NewsletterImportError.missingBody
        }
        guard isConfigured else { throw GmailAuthorizationError.notConfigured }
        guard !isAuthorizing else { throw GmailAuthorizationError.notConnected }
        let revision = sessionRevision
        do {
            guard let credentials = try await refreshedCredentials() else { throw GmailAuthorizationError.notConnected }
            guard credentials.account.id == identity.accountID else { throw GmailAuthorizationError.wrongAccount }
            func checkActive() throws {
                try Task.checkCancellation()
                guard sessionRevision == revision else { throw CancellationError() }
            }
            let result = try await client.message(identity, accessToken: credentials.accessToken, checkActive: checkActive)
            try checkActive()
            return result
        } catch {
            if sessionRevision == revision, requiresSignIn(error) { record(error) }
            throw error
        }
    }

    static func handleOpenURL(_ url: URL) -> Bool {
        GoogleGmailAuthorization.handleOpenURL(url)
    }

    private func refreshedCredentials() async throws -> GmailCredentials? {
        try Task.checkCancellation()
        let revision = sessionRevision
        let request: CredentialRequest
        if let existing = credentialRequest {
            request = existing
        } else {
            request = CredentialRequest(task: Task { try await authorization.credentials() })
            credentialRequest = request
        }
        defer {
            if sessionRevision == revision, credentialRequest?.id == request.id { credentialRequest = nil }
        }
        let value = try await request.task.value
        try Task.checkCancellation()
        guard sessionRevision == revision else { throw CancellationError() }
        account = value?.account
        hasStoredSession = authorization.hasStoredSession
        return value
    }

    private func finishCredentialRequest() async {
        if let request = credentialRequest {
            _ = await request.task.result
            credentialRequest = nil
        }
    }

    private func requiresSignIn(_ error: Error) -> Bool {
        switch error {
        case GmailAuthorizationError.expired, GmailAuthorizationError.missingPermission,
             GmailNewsletterClient.Failure.httpStatus(401):
            true
        default:
            false
        }
    }

    private func record(_ error: Error) {
        if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { return }
        if requiresSignIn(error) {
            authorization.signOut()
            account = nil
            hasStoredSession = false
            sessionRevision += 1
            cancelRefresh()
        }
        if error is URLError {
            statusMessage = "Could not reach Gmail. Try again when you are online."
        } else if let error = error as? LocalizedError, let message = error.errorDescription {
            statusMessage = message
        } else {
            statusMessage = "Could not finish syncing Gmail. Try again."
        }
    }
}
