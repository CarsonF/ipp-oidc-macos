import Foundation

/// OAuth 2.0 token endpoint client for PKCE code exchange, refresh, and revocation.
public final class TokenClient: Sendable {
    private let transport: HTTPTransport
    private let clockEpochSeconds: @Sendable () -> Int64

    public init(
        transport: HTTPTransport,
        clockEpochSeconds: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970) }
    ) {
        self.transport = transport
        self.clockEpochSeconds = clockEpochSeconds
    }

    public func exchangeAuthorizationCode(
        tokenEndpoint: String,
        clientId: String,
        redirectURI: String,
        code: String,
        codeVerifier: String
    ) async throws -> TokenSet {
        try await executeTokenRequest(
            tokenEndpoint: tokenEndpoint,
            formFields: [
                ("grant_type", "authorization_code"),
                ("client_id", clientId),
                ("redirect_uri", redirectURI),
                ("code", code),
                ("code_verifier", codeVerifier),
            ],
            previousRefreshToken: nil,
            previousRefreshExpiresAtEpochSec: nil
        )
    }

    public func refreshAccessToken(
        tokenEndpoint: String,
        clientId: String,
        refreshToken: String,
        previousRefreshExpiresAtEpochSec: Int64? = nil
    ) async throws -> TokenSet {
        try await executeTokenRequest(
            tokenEndpoint: tokenEndpoint,
            formFields: [
                ("grant_type", "refresh_token"),
                ("client_id", clientId),
                ("refresh_token", refreshToken),
            ],
            previousRefreshToken: refreshToken,
            previousRefreshExpiresAtEpochSec: previousRefreshExpiresAtEpochSec
        )
    }

    public func revokeTokenBestEffort(
        revocationEndpoint: String?,
        clientId: String,
        token: String?
    ) async {
        guard
            let endpoint = revocationEndpoint, !endpoint.isEmpty,
            let token, !token.isEmpty,
            let url = URL(string: endpoint)
        else {
            return
        }
        let body = encodeFormURLEncoded([
            ("client_id", clientId),
            ("token", token),
        ])
        _ = try? await transport.send(
            HTTPTransportRequest(
                method: "POST",
                url: url,
                headers: ["Content-Type": "application/x-www-form-urlencoded"],
                body: body
            )
        )
    }

    public func parseJWTClaims(_ jwt: String?) -> JWTIdentity? {
        guard let jwt, !jwt.isEmpty else { return nil }
        let parts = jwt.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return nil }
        guard let payloadData = decodeBase64URL(String(parts[1])) else { return nil }
        return try? JSONDecoder().decode(JWTIdentity.self, from: payloadData)
    }

    //#region Helpers
    private func executeTokenRequest(
        tokenEndpoint: String,
        formFields: [(String, String)],
        previousRefreshToken: String?,
        previousRefreshExpiresAtEpochSec: Int64?
    ) async throws -> TokenSet {
        guard let url = URL(string: tokenEndpoint) else {
            throw OAuthTokenError(errorCode: "invalid_endpoint", description: tokenEndpoint)
        }
        let now = clockEpochSeconds()
        let response = try await transport.send(
            HTTPTransportRequest(
                method: "POST",
                url: url,
                headers: [
                    "Accept": "application/json",
                    "Content-Type": "application/x-www-form-urlencoded",
                ],
                body: encodeFormURLEncoded(formFields)
            )
        )

        guard (200..<300).contains(response.statusCode) else {
            let parsedErr = try? JSONDecoder().decode(OAuthErrorPayload.self, from: response.body)
            let fallbackText = String(data: response.body, encoding: .utf8).map { String($0.prefix(200)) }
            throw OAuthTokenError(
                errorCode: parsedErr?.error ?? "http_\(response.statusCode)",
                description: parsedErr?.errorDescription ?? fallbackText,
                httpStatus: response.statusCode
            )
        }

        let payload: TokenResponsePayload
        do {
            payload = try JSONDecoder().decode(TokenResponsePayload.self, from: response.body)
        } catch {
            throw OAuthTokenError(
                errorCode: "invalid_response",
                description: "Malformed token JSON: \(error.localizedDescription)"
            )
        }

        let idClaims = parseJWTClaims(payload.idToken) ?? parseJWTClaims(payload.accessToken)
        let accessClaims = parseJWTClaims(payload.accessToken)
        let expiresAt: Int64
        if let expiresIn = payload.expiresIn {
            expiresAt = now + expiresIn
        } else if let exp = accessClaims?.exp {
            expiresAt = exp
        } else {
            expiresAt = now + 300
        }

        let effectiveRefreshToken = payload.refreshToken ?? previousRefreshToken
        let refreshExpiresAt = resolveRefreshExpiresAt(
            nowEpochSec: now,
            issuedRefreshToken: payload.refreshToken,
            effectiveRefreshToken: effectiveRefreshToken,
            refreshExpiresIn: payload.refreshExpiresIn,
            refreshTokenExpiresIn: payload.refreshTokenExpiresIn,
            previousRefreshExpiresAtEpochSec: previousRefreshExpiresAtEpochSec
        )

        return TokenSet(
            accessToken: payload.accessToken,
            refreshToken: effectiveRefreshToken,
            idToken: payload.idToken,
            expiresAtEpochSec: expiresAt,
            obtainedAtEpochSec: now,
            refreshExpiresAtEpochSec: refreshExpiresAt,
            username: idClaims?.preferredUsername ?? accessClaims?.preferredUsername,
            email: idClaims?.email ?? accessClaims?.email,
            displayName: idClaims?.name ?? accessClaims?.name
        )
    }

    private func resolveRefreshExpiresAt(
        nowEpochSec: Int64,
        issuedRefreshToken: String?,
        effectiveRefreshToken: String?,
        refreshExpiresIn: Int64?,
        refreshTokenExpiresIn: Int64?,
        previousRefreshExpiresAtEpochSec: Int64?
    ) -> Int64? {
        guard let effectiveRefreshToken, !effectiveRefreshToken.isEmpty else { return nil }
        if let hint = refreshExpiresIn, hint > 0 {
            return nowEpochSec + hint
        }
        if let hint = refreshTokenExpiresIn, hint > 0 {
            return nowEpochSec + hint
        }
        if let issuedRefreshToken {
            return parseJWTClaims(issuedRefreshToken)?.exp
        }
        return previousRefreshExpiresAtEpochSec ?? parseJWTClaims(effectiveRefreshToken)?.exp
    }

    private func encodeFormURLEncoded(_ pairs: [(String, String)]) -> Data {
        let encoded = pairs.map { "\(percentEncode($0.0))=\(percentEncode($0.1))" }
            .joined(separator: "&")
        return Data(encoded.utf8)
    }

    private func percentEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private func decodeBase64URL(_ segment: String) -> Data? {
        var base64 = segment
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder != 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: base64)
    }
    //#endregion
}

public struct JWTIdentity: Codable, Sendable, Equatable {
    public let preferredUsername: String?
    public let email: String?
    public let name: String?
    public let exp: Int64?

    enum CodingKeys: String, CodingKey {
        case preferredUsername = "preferred_username"
        case email
        case name
        case exp
    }
}

public struct OAuthTokenError: Error, LocalizedError, Sendable, Equatable {
    public let errorCode: String
    public let description: String?
    public let httpStatus: Int?

    public init(errorCode: String, description: String? = nil, httpStatus: Int? = nil) {
        self.errorCode = errorCode
        self.description = description
        self.httpStatus = httpStatus
    }

    public var isInvalidGrant: Bool {
        errorCode == "invalid_grant" || errorCode == "invalid_token"
    }

    public var errorDescription: String? {
        if let description, !description.isEmpty {
            return "\(errorCode): \(description)"
        }
        return errorCode
    }
}

//#region Private wire models
private struct TokenResponsePayload: Decodable {
    let accessToken: String
    let refreshToken: String?
    let idToken: String?
    let expiresIn: Int64?
    let refreshExpiresIn: Int64?
    let refreshTokenExpiresIn: Int64?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case idToken = "id_token"
        case expiresIn = "expires_in"
        case refreshExpiresIn = "refresh_expires_in"
        case refreshTokenExpiresIn = "refresh_token_expires_in"
    }
}

private struct OAuthErrorPayload: Decodable {
    let error: String
    let errorDescription: String?

    enum CodingKeys: String, CodingKey {
        case error
        case errorDescription = "error_description"
    }
}
//#endregion
