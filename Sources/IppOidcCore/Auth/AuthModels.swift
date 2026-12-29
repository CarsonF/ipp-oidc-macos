import Foundation

/// Persisted OIDC session, pending PKCE state, and managed local CUPS queue metadata.
public struct StoredAuthState: Codable, Sendable, Equatable {
    public var serverURL: String
    public var serverName: String?
    public var clientId: String
    public var discovery: OAuthDiscoveryResult?
    public var tokens: TokenSet?
    public var pendingAuth: PendingPkceState?
    public var managedLocalQueues: [String]

    public init(
        serverURL: String = "",
        serverName: String? = nil,
        clientId: String = "",
        discovery: OAuthDiscoveryResult? = nil,
        tokens: TokenSet? = nil,
        pendingAuth: PendingPkceState? = nil,
        managedLocalQueues: [String] = []
    ) {
        self.serverURL = serverURL
        self.serverName = serverName
        self.clientId = clientId
        self.discovery = discovery
        self.tokens = tokens
        self.pendingAuth = pendingAuth
        self.managedLocalQueues = managedLocalQueues
    }
}

public struct TokenSet: Codable, Sendable, Equatable {
    public let accessToken: String
    public let refreshToken: String?
    public let idToken: String?
    public let expiresAtEpochSec: Int64
    public let obtainedAtEpochSec: Int64
    public let refreshExpiresAtEpochSec: Int64?
    public let username: String?
    public let email: String?
    public let displayName: String?

    public init(
        accessToken: String,
        refreshToken: String? = nil,
        idToken: String? = nil,
        expiresAtEpochSec: Int64,
        obtainedAtEpochSec: Int64 = 0,
        refreshExpiresAtEpochSec: Int64? = nil,
        username: String? = nil,
        email: String? = nil,
        displayName: String? = nil
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.idToken = idToken
        self.expiresAtEpochSec = expiresAtEpochSec
        self.obtainedAtEpochSec = obtainedAtEpochSec
        self.refreshExpiresAtEpochSec = refreshExpiresAtEpochSec
        self.username = username
        self.email = email
        self.displayName = displayName
    }
}

public struct PendingPkceState: Codable, Sendable, Equatable {
    public let state: String
    public let codeVerifier: String
    public let redirectURI: String
    public let clientId: String
    public let discovery: OAuthDiscoveryResult

    public init(
        state: String,
        codeVerifier: String,
        redirectURI: String,
        clientId: String,
        discovery: OAuthDiscoveryResult
    ) {
        self.state = state
        self.codeVerifier = codeVerifier
        self.redirectURI = redirectURI
        self.clientId = clientId
        self.discovery = discovery
    }
}

public struct AuthSessionState: Sendable, Equatable {
    public let serverURL: String
    public let serverName: String?
    public let clientId: String
    public let issuer: String?
    public let isSignedIn: Bool
    public let hasRefreshToken: Bool
    public let username: String?
    public let email: String?
    public let displayName: String?
    public let accessTokenExpiresAtEpochSec: Int64?
    public let lastTokenRefreshEpochSec: Int64?

    public init(
        serverURL: String = "",
        serverName: String? = nil,
        clientId: String = "",
        issuer: String? = nil,
        isSignedIn: Bool = false,
        hasRefreshToken: Bool = false,
        username: String? = nil,
        email: String? = nil,
        displayName: String? = nil,
        accessTokenExpiresAtEpochSec: Int64? = nil,
        lastTokenRefreshEpochSec: Int64? = nil
    ) {
        self.serverURL = serverURL
        self.serverName = serverName
        self.clientId = clientId
        self.issuer = issuer
        self.isSignedIn = isSignedIn
        self.hasRefreshToken = hasRefreshToken
        self.username = username
        self.email = email
        self.displayName = displayName
        self.accessTokenExpiresAtEpochSec = accessTokenExpiresAtEpochSec
        self.lastTokenRefreshEpochSec = lastTokenRefreshEpochSec
    }

    public static func from(_ stored: StoredAuthState?) -> AuthSessionState {
        guard let stored else { return AuthSessionState() }
        return AuthSessionState(
            serverURL: stored.serverURL,
            serverName: stored.serverName,
            clientId: stored.clientId,
            issuer: stored.discovery?.issuer,
            isSignedIn: stored.tokens != nullToken,
            hasRefreshToken: !(stored.tokens?.refreshToken ?? "").isEmpty,
            username: stored.tokens?.username,
            email: stored.tokens?.email,
            displayName: stored.tokens?.displayName,
            accessTokenExpiresAtEpochSec: stored.tokens?.expiresAtEpochSec,
            lastTokenRefreshEpochSec: stored.tokens.flatMap {
                $0.obtainedAtEpochSec > 0 ? $0.obtainedAtEpochSec : nil
            }
        )
    }

    private static let nullToken: TokenSet? = nil
}
