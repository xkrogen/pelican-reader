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
    private let clientID: String?
    private var signIn: GIDSignIn { .sharedInstance }

    init(bundle: Bundle = .main) {
        let values = bundle.object(forInfoDictionaryKey: "GIDClientID") as? String
        let urlTypes = bundle.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]]
        let schemes = urlTypes?.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] } ?? []
        clientID = Self.validateClientID(values, registeredSchemes: schemes)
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
    var hasStoredSession: Bool { isConfigured && signIn.hasPreviousSignIn() }

    func connect(presenting: UIViewController) async throws -> GmailCredentials {
        guard let clientID else { throw GmailAuthorizationError.notConfigured }
        signIn.configuration = GIDConfiguration(clientID: clientID)
        do {
            let result = try await signIn.signIn(
                withPresenting: presenting,
                hint: nil,
                additionalScopes: [Self.readOnlyScope]
            )
            return try credentials(for: result.user)
        } catch {
            throw Self.authorizationError(error)
        }
    }

    func credentials() async throws -> GmailCredentials? {
        guard let clientID else { return nil }
        signIn.configuration = GIDConfiguration(clientID: clientID)
        do {
            let user: GIDGoogleUser
            if let currentUser = signIn.currentUser {
                user = currentUser
            } else {
                guard signIn.hasPreviousSignIn() else { return nil }
                user = try await signIn.restorePreviousSignIn()
            }
            // A previous installation may have been built with another Personal client.
            guard user.configuration.clientID == clientID else { throw GmailAuthorizationError.expired }
            let current = try await user.refreshTokensIfNeeded()
            return try credentials(for: current)
        } catch let error as GIDSignInError where error.code == .hasNoAuthInKeychain {
            return nil
        } catch {
            throw Self.authorizationError(error)
        }
    }

    func disconnect() async throws {
        defer { signOut() }
        try await signIn.disconnect()
    }

    func signOut() {
        signIn.signOut()
    }

    static func handleOpenURL(_ url: URL) -> Bool {
        let authorization = Self()
        guard let clientID = authorization.clientID,
              url.scheme == callbackPrefix + clientID.dropLast(clientIDSuffix.count) else { return false }
        return authorization.signIn.handle(url)
    }

    private func credentials(for user: GIDGoogleUser) throws -> GmailCredentials {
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
