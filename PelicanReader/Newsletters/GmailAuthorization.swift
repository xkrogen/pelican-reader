import AppAuthCore
import GoogleSignIn
import UIKit

struct GmailAccount: Equatable, Sendable {
    let id: String
    let email: String?
}

struct GmailCredentials: Sendable {
    let account: GmailAccount
    let accessToken: String
}

enum GmailAuthorizationError: LocalizedError, Equatable {
    case notConfigured
    case notConnected
    case wrongAccount
    case missingPermission
    case expired
    case unavailable

    var errorDescription: String? {
        switch self {
        case .notConfigured: "This build needs a Google iOS OAuth client to connect Gmail."
        case .notConnected, .expired: "Connect Gmail in Settings to download newsletters."
        case .wrongAccount: "Connect the Gmail account that originally supplied this newsletter."
        case .missingPermission: "Connect Gmail again and allow read access to import newsletters."
        case .unavailable: "Could not connect to Google. Check your connection and try again."
        }
    }
}

@MainActor
protocol GmailAuthorization {
    var isConfigured: Bool { get }
    var hasStoredSession: Bool { get }
    func connect(presenting: UIViewController) async throws -> GmailCredentials
    func credentials() async throws -> GmailCredentials?
    func disconnect() async throws
    func signOut()
}

@MainActor
struct GoogleGmailAuthorization: GmailAuthorization {
    static let readOnlyScope = "https://www.googleapis.com/auth/gmail.readonly"
    private static let clientIDSuffix = ".apps.googleusercontent.com"
    private static let callbackPrefix = "com.googleusercontent.apps."
    static let storedClientIDKey = "gmail.authorizationClientID"
    private let clientID: String?
    private let defaults: UserDefaults
    private let googleSignIn: () -> GIDSignIn
    private var signIn: GIDSignIn { googleSignIn() }

    init(bundle: Bundle = .main) {
        let clientID = bundle.object(forInfoDictionaryKey: "GIDClientID") as? String
        let urlTypes = bundle.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]]
        let schemes = urlTypes?.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] } ?? []
        self.init(clientID: clientID, registeredSchemes: schemes)
    }

    init(
        clientID: String?, registeredSchemes: [String], defaults: UserDefaults = .standard,
        googleSignIn: @escaping () -> GIDSignIn = { .sharedInstance }
    ) {
        self.clientID = Self.validateClientID(clientID, registeredSchemes: registeredSchemes)
        self.defaults = defaults
        self.googleSignIn = googleSignIn
    }

    static func validateClientID(_ value: String?, registeredSchemes: [String]) -> String? {
        guard let value, value.hasSuffix(clientIDSuffix) else { return nil }
        let stem = value.dropLast(clientIDSuffix.count)
        guard !stem.isEmpty, stem.utf8.allSatisfy({
            (48...57).contains($0) || (97...122).contains($0) || $0 == 45
        }), registeredSchemes.contains(callbackPrefix + stem) else { return nil }
        return value
    }

    var isConfigured: Bool { clientID != nil }
    var hasStoredSession: Bool { hasMatchingClientBinding && signIn.hasPreviousSignIn() }

    // SDK restoration can refresh keychain credentials before it returns their client ID.
    private var hasMatchingClientBinding: Bool {
        guard let clientID else { return false }
        return defaults.string(forKey: Self.storedClientIDKey) == clientID
    }

    func connect(presenting: UIViewController) async throws -> GmailCredentials {
        guard let clientID else { throw GmailAuthorizationError.notConfigured }
        if !hasMatchingClientBinding { signOut() }
        signIn.configuration = GIDConfiguration(clientID: clientID)
        do {
            let result = try await signIn.signIn(
                withPresenting: presenting,
                hint: nil,
                additionalScopes: [Self.readOnlyScope]
            )
            let credentials = try credentials(for: result.user, clientID: clientID)
            defaults.set(clientID, forKey: Self.storedClientIDKey)
            return credentials
        } catch {
            throw Self.authorizationError(error)
        }
    }

    func credentials() async throws -> GmailCredentials? {
        guard let clientID else { return nil }
        do {
            guard let user = try await restoreUser(for: clientID) else { return nil }
            let current = try await user.refreshTokensIfNeeded()
            return try credentials(for: current, clientID: clientID)
        } catch let error as GIDSignInError where error.code == .hasNoAuthInKeychain {
            return nil
        } catch {
            throw Self.authorizationError(error)
        }
    }

    func disconnect() async throws {
        defer { signOut() }
        guard let clientID, try await restoreUser(for: clientID) != nil else { return }
        try await signIn.disconnect()
    }

    func signOut() {
        signIn.signOut()
        defaults.removeObject(forKey: Self.storedClientIDKey)
    }

    static func handleOpenURL(_ url: URL) -> Bool {
        let authorization = Self()
        guard let clientID = authorization.clientID,
              url.scheme == callbackPrefix + clientID.dropLast(clientIDSuffix.count) else { return false }
        return authorization.signIn.handle(url)
    }

    private func restoreUser(for clientID: String) async throws -> GIDGoogleUser? {
        guard hasMatchingClientBinding else { return nil }
        signIn.configuration = GIDConfiguration(clientID: clientID)
        let user: GIDGoogleUser
        if let currentUser = signIn.currentUser {
            user = currentUser
        } else {
            guard signIn.hasPreviousSignIn() else { return nil }
            user = try await signIn.restorePreviousSignIn()
        }
        guard user.configuration.clientID == clientID else { throw GmailAuthorizationError.expired }
        return user
    }

    private func credentials(for user: GIDGoogleUser, clientID: String) throws -> GmailCredentials {
        guard user.configuration.clientID == clientID else { throw GmailAuthorizationError.expired }
        guard user.grantedScopes?.contains(Self.readOnlyScope) == true else {
            throw GmailAuthorizationError.missingPermission
        }
        guard let id = user.userID, !id.isEmpty, !user.accessToken.tokenString.isEmpty else {
            throw GmailAuthorizationError.expired
        }
        return GmailCredentials(account: GmailAccount(id: id, email: user.profile?.email), accessToken: user.accessToken.tokenString)
    }

    private static func authorizationError(_ error: Error) -> Error {
        if let error = error as? GIDSignInError {
            switch error.code {
            case .canceled: return CancellationError()
            case .refreshTokenExpired: return GmailAuthorizationError.expired
            default: break
            }
        }
        let nsError = error as NSError
        if nsError.domain == OIDOAuthTokenErrorDomain, nsError.code == OIDErrorCodeOAuth.invalidGrant.rawValue {
            return GmailAuthorizationError.expired
        }
        if error is GmailAuthorizationError || error is CancellationError { return error }
        return GmailAuthorizationError.unavailable
    }
}
