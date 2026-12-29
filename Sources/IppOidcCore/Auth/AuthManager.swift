import Foundation

/// Coordinates OIDC discovery, PKCE sign-in, session persistence, and serialized token refreshes.
public actor AuthManager: AuthTokenProvider {
    private let storage: AuthStorage
    private let discovery: OAuthDiscovery
    private let tokenClient: TokenClient
    private let clockEpochSeconds: @Sendable () -> Int64
    private let refreshLeewaySeconds: Int64
    private var eventHandler: (@Sendable (AuthEvent) -> Void)?

    public init(
        storage: AuthStorage,
        discovery: OAuthDiscovery,
        tokenClient: TokenClient,
        clockEpochSeconds: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970) },
        refreshLeewaySeconds: Int64 = 60,
        eventHandler: (@Sendable (AuthEvent) -> Void)? = nil
    ) {
        self.storage = storage
        self.discovery = discovery
        self.tokenClient = tokenClient
        self.clockEpochSeconds = clockEpochSeconds
        self.refreshLeewaySeconds = refreshLeewaySeconds
        self.eventHandler = eventHandler
    }

    public func setEventHandler(_ handler: (@Sendable (AuthEvent) -> Void)?) {
        self.eventHandler = handler
    }

    public func currentSessionState() -> AuthSessionState {
        AuthSessionState.from(storage.load())
    }

    public func currentServerURL() -> String? {
        storage.load()?.serverURL.nilIfEmpty
    }

    public func currentServerName() -> String? {
        storage.load()?.serverName?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty
    }

    public func saveServerName(_ name: String?) throws {
        var state = storage.load() ?? StoredAuthState()
        let cleaned = name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        guard state.serverName != cleaned else { return }
        state.serverName = cleaned
        try storage.save(state)
        emit(.stateChanged(AuthSessionState.from(state)))
    }

    public func currentTokens() -> TokenSet? {
        storage.load()?.tokens
    }

    public func managedLocalQueues() -> [String] {
        storage.load()?.managedLocalQueues ?? []
    }

    public func saveManagedLocalQueues(_ queues: [String]) throws {
        var state = storage.load() ?? StoredAuthState()
        state.managedLocalQueues = Array(Set(queues)).sorted()
        try storage.save(state)
    }

    public func beginSignIn(
        rawServerURL: String,
        manualClientId: String? = nil,
        serverName: String? = nil,
        redirectURI: String = Pkce.defaultRedirectURI
    ) async throws -> String {
        let result = try await discovery.discover(rawServerURL: rawServerURL)
        let trimmedManual = manualClientId?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty
        guard let clientId = result.clientId ?? trimmedManual else {
            throw OAuthDiscoveryError.missingMetadata(
                "Server metadata did not include client_id; enter one under Advanced"
            )
        }

        let pkce = try Pkce.createAuthRequest(
            authorizationEndpoint: result.authorizationEndpoint,
            clientId: clientId,
            scopes: result.scopes,
            redirectURI: redirectURI
        )

        let existing = storage.load()
        let cleanedName = serverName?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let resolvedServerName: String?
        if let cleanedName {
            resolvedServerName = cleanedName
        } else if existing?.serverURL.caseInsensitiveCompare(result.serverURL) == .orderedSame {
            resolvedServerName = existing?.serverName
        } else {
            resolvedServerName = nil
        }

        let updated = StoredAuthState(
            serverURL: result.serverURL,
            serverName: resolvedServerName,
            clientId: clientId,
            discovery: existing?.discovery,
            tokens: existing?.tokens,
            pendingAuth: PendingPkceState(
                state: pkce.state,
                codeVerifier: pkce.codeVerifier,
                redirectURI: pkce.redirectURI,
                clientId: clientId,
                discovery: result
            ),
            managedLocalQueues: existing?.managedLocalQueues ?? []
        )
        try storage.save(updated)
        emit(.stateChanged(AuthSessionState.from(updated)))
        return pkce.authorizationURL
    }

    public func completeSignIn(callbackURI: String) async throws -> TokenSet {
        guard let stored = storage.load(), let pending = stored.pendingAuth else {
            throw OAuthTokenError(
                errorCode: "no_pending_auth",
                description: "No sign-in flow is in progress"
            )
        }

        switch Pkce.parseCallbackURI(callbackURI) {
        case .failure(let error, let description):
            try? clearPendingAuth(stored)
            throw OAuthTokenError(errorCode: error, description: description)

        case .success(let code, let state):
            guard state == pending.state else {
                try? clearPendingAuth(stored)
                throw OAuthTokenError(
                    errorCode: "state_mismatch",
                    description: "OAuth state parameter did not match"
                )
            }
            let tokens = try await tokenClient.exchangeAuthorizationCode(
                tokenEndpoint: pending.discovery.tokenEndpoint,
                clientId: pending.clientId,
                redirectURI: pending.redirectURI,
                code: code,
                codeVerifier: pending.codeVerifier
            )
            let next = StoredAuthState(
                serverURL: pending.discovery.serverURL,
                serverName: stored.serverName,
                clientId: pending.clientId,
                discovery: pending.discovery,
                tokens: tokens,
                pendingAuth: nil,
                managedLocalQueues: stored.managedLocalQueues
            )
            try storage.save(next)
            emit(.signedIn(tokens, AuthSessionState.from(next)))
            return tokens
        }
    }

    public func cancelPendingSignIn() {
        guard let stored = storage.load(), stored.pendingAuth != nil else { return }
        try? clearPendingAuth(stored)
    }

    public func getValidAccessToken(forceRefresh: Bool) async throws -> String {
        guard let stored = storage.load(), let tokens = stored.tokens else {
            throw IppAuthError.notSignedIn("Not signed in. Open IPP OIDC to sign in.")
        }
        guard let discoveryMeta = stored.discovery else {
            throw IppAuthError.notSignedIn("Missing OIDC configuration. Sign in again.")
        }

        let now = clockEpochSeconds()
        if !forceRefresh && (tokens.expiresAtEpochSec - now) > refreshLeewaySeconds {
            return tokens.accessToken
        }

        guard let refreshToken = tokens.refreshToken, !refreshToken.isEmpty else {
            expireStoredSession(stored)
            throw IppAuthError.sessionExpired(
                "Session expired and no refresh token is available. Sign in again."
            )
        }

        do {
            let refreshed = try await tokenClient.refreshAccessToken(
                tokenEndpoint: discoveryMeta.tokenEndpoint,
                clientId: stored.clientId,
                refreshToken: refreshToken,
                previousRefreshExpiresAtEpochSec: tokens.refreshExpiresAtEpochSec
            )
            var next = stored
            next.tokens = refreshed
            try storage.save(next)
            emit(.tokensRefreshed(refreshed, AuthSessionState.from(next)))
            return refreshed.accessToken
        } catch let tokenError as OAuthTokenError {
            if tokenError.isInvalidGrant {
                expireStoredSession(stored)
                throw IppAuthError.sessionExpired(
                    "Sign-in expired. Open IPP OIDC to sign in again."
                )
            }
            throw tokenError
        }
    }

    public func signOut() async {
        let stored = storage.load()
        if let revocationEndpoint = stored?.discovery?.revocationEndpoint,
           let clientId = stored?.clientId,
           !revocationEndpoint.isEmpty,
           !clientId.isEmpty
        {
            await tokenClient.revokeTokenBestEffort(
                revocationEndpoint: revocationEndpoint,
                clientId: clientId,
                token: stored?.tokens?.refreshToken ?? stored?.tokens?.accessToken
            )
        }

        let keptServer = stored?.serverURL ?? ""
        let keptName = stored?.serverName
        let keptQueues = stored?.managedLocalQueues ?? []
        if !keptServer.isEmpty {
            let next = StoredAuthState(
                serverURL: keptServer,
                serverName: keptName,
                managedLocalQueues: keptQueues
            )
            try? storage.save(next)
            emit(.signedOut(AuthSessionState.from(next)))
        } else {
            try? storage.clear()
            emit(.signedOut(AuthSessionState()))
        }
    }

    //#region Helpers
    private func expireStoredSession(_ stored: StoredAuthState) {
        var cleared = stored
        cleared.tokens = nil
        try? storage.save(cleared)
        emit(.sessionExpired(AuthSessionState.from(cleared)))
    }

    private func clearPendingAuth(_ stored: StoredAuthState) throws {
        var next = stored
        next.pendingAuth = nil
        try storage.save(next)
        emit(.stateChanged(AuthSessionState.from(next)))
    }

    private func emit(_ event: AuthEvent) {
        eventHandler?(event)
    }
    //#endregion
}

public protocol AuthTokenProvider: Sendable {
    func getValidAccessToken(forceRefresh: Bool) async throws -> String
}

public enum AuthEvent: Sendable, Equatable {
    case stateChanged(AuthSessionState)
    case signedIn(TokenSet, AuthSessionState)
    case tokensRefreshed(TokenSet, AuthSessionState)
    case sessionExpired(AuthSessionState)
    case signedOut(AuthSessionState)
}

public enum IppAuthError: Error, LocalizedError, Sendable, Equatable {
    case notSignedIn(String)
    case sessionExpired(String)
    case forbidden(String)

    public var errorDescription: String? {
        switch self {
        case .notSignedIn(let message),
             .sessionExpired(let message),
             .forbidden(let message):
            return message
        }
    }
}
