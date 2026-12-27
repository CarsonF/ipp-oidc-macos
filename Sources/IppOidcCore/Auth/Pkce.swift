import Foundation

/// RFC 7636 PKCE (S256) request builder and OAuth redirect callback parser.
public enum Pkce {
    public static let defaultRedirectURI = "ippoidc://oauth/callback"

    public static func createAuthRequest(
        authorizationEndpoint: String,
        clientId: String,
        scopes: [String],
        redirectURI: String = defaultRedirectURI
    ) throws -> PkceAuthRequest {
        let codeVerifier = randomBase64URL(byteCount: 32)
        let codeChallenge = computeS256Challenge(codeVerifier: codeVerifier)
        let state = randomBase64URL(byteCount: 24)
        let authorizationURL = try buildAuthorizationURL(
            authorizationEndpoint: authorizationEndpoint,
            clientId: clientId,
            redirectURI: redirectURI,
            scopes: scopes,
            state: state,
            codeChallenge: codeChallenge
        )
        return PkceAuthRequest(
            authorizationURL: authorizationURL,
            state: state,
            codeVerifier: codeVerifier,
            codeChallenge: codeChallenge,
            redirectURI: redirectURI
        )
    }

    public static func computeS256Challenge(codeVerifier: String) -> String {
        let digest = Sha256.digest(Data(codeVerifier.utf8))
        return base64URLNoPad(digest)
    }

    public static func buildAuthorizationURL(
        authorizationEndpoint: String,
        clientId: String,
        redirectURI: String,
        scopes: [String],
        state: String,
        codeChallenge: String
    ) throws -> String {
        guard var components = URLComponents(string: authorizationEndpoint) else {
            throw OAuthDiscoveryError.invalidURL(authorizationEndpoint)
        }
        var items = components.queryItems ?? []
        items.append(contentsOf: [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "scope", value: scopes.joined(separator: " ")),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ])
        components.queryItems = items
        guard let url = components.url else {
            throw OAuthDiscoveryError.invalidURL(authorizationEndpoint)
        }
        return url.absoluteString
    }

    public static func parseCallbackURI(_ uriString: String) -> OAuthCallbackResult {
        guard let components = URLComponents(string: uriString) else {
            return .failure(
                error: "invalid_callback",
                description: "Malformed OAuth redirect URI"
            )
        }
        var params: [String: String] = [:]
        for item in components.queryItems ?? [] {
            params[item.name] = item.value ?? ""
        }
        if let error = params["error"], !error.isEmpty {
            return .failure(error: error, description: params["error_description"])
        }
        guard
            let code = params["code"], !code.isEmpty,
            let state = params["state"], !state.isEmpty
        else {
            return .failure(
                error: "invalid_callback",
                description: "Missing code or state parameter in redirect URI"
            )
        }
        return .success(code: code, state: state)
    }

    //#region Helpers
    private static func randomBase64URL(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        var rng = SystemRandomNumberGenerator()
        for idx in bytes.indices {
            bytes[idx] = UInt8.random(in: UInt8.min...UInt8.max, using: &rng)
        }
        return base64URLNoPad(Data(bytes))
    }

    private static func base64URLNoPad(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
    //#endregion
}

public struct PkceAuthRequest: Sendable, Equatable {
    public let authorizationURL: String
    public let state: String
    public let codeVerifier: String
    public let codeChallenge: String
    public let redirectURI: String
}

public enum OAuthCallbackResult: Sendable, Equatable {
    case success(code: String, state: String)
    case failure(error: String, description: String?)
}
