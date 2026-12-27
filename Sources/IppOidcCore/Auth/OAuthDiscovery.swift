import Foundation

/// RFC 9728 OAuth Protected Resource + OIDC / RFC 8414 authorization server discovery.
public final class OAuthDiscovery: Sendable {
    public static let defaultScopes = ["openid", "profile", "email", "offline_access"]

    private let transport: HTTPTransport
    private let allowInsecureHTTP: Bool

    public init(transport: HTTPTransport, allowInsecureHTTP: Bool = false) {
        self.transport = transport
        self.allowInsecureHTTP = allowInsecureHTTP
    }

    public func discover(rawServerURL: String) async throws -> OAuthDiscoveryResult {
        let serverURL = try Self.normalizeServerURL(
            rawServerURL,
            allowInsecureHTTP: allowInsecureHTTP
        )
        let resourceMeta = try await fetchProtectedResourceMetadata(serverURL: serverURL)

        guard
            let issuer = resourceMeta.authorizationServers.first(where: {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            })
        else {
            throw OAuthDiscoveryError.missingMetadata(
                "Protected resource metadata for \(serverURL) has no authorization_servers"
            )
        }

        let oidcConfig = try await fetchOIDCConfiguration(issuer: issuer)
        let scopes = selectScopes(resourceMeta.scopesSupported)
        let clientId = resourceMeta.clientId?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty

        return OAuthDiscoveryResult(
            serverURL: serverURL,
            resource: resourceMeta.resource ?? serverURL,
            issuer: oidcConfig.issuer,
            authorizationEndpoint: oidcConfig.authorizationEndpoint,
            tokenEndpoint: oidcConfig.tokenEndpoint,
            revocationEndpoint: oidcConfig.revocationEndpoint,
            clientId: clientId,
            scopes: scopes
        )
    }

    public static func normalizeServerURL(
        _ raw: String,
        allowInsecureHTTP: Bool = false
    ) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw OAuthDiscoveryError.invalidURL("Server URL is required")
        }
        let withScheme = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard var components = URLComponents(string: withScheme),
              let scheme = components.scheme?.lowercased(),
              let host = components.host,
              !host.isEmpty
        else {
            throw OAuthDiscoveryError.invalidURL("Invalid server URL: \(raw)")
        }
        guard scheme == "https" || (allowInsecureHTTP && scheme == "http") else {
            throw OAuthDiscoveryError.invalidURL("Server URL must use https://")
        }
        components.scheme = scheme
        components.host = host.lowercased()
        components.query = nil
        components.fragment = nil
        if (scheme == "https" && components.port == 443)
            || (scheme == "http" && components.port == 80)
        {
            components.port = nil
        }
        guard let normalized = components.url?.absoluteString else {
            throw OAuthDiscoveryError.invalidURL("Invalid server URL: \(raw)")
        }
        return normalized.trimmingTrailingSlashes()
    }

    //#region Helpers
    private func fetchProtectedResourceMetadata(
        serverURL: String
    ) async throws -> ProtectedResourceMetadata {
        guard let parsed = URLComponents(string: serverURL),
              let scheme = parsed.scheme,
              let host = parsed.host
        else {
            throw OAuthDiscoveryError.invalidURL("Invalid server URL: \(serverURL)")
        }
        var origin = "\(scheme)://\(host)"
        if let port = parsed.port, !isDefaultPort(port, scheme: scheme) {
            origin += ":\(port)"
        }
        let path = parsed.percentEncodedPath.trimmingTrailingSlashes()
        let rootURL = "\(origin)/.well-known/oauth-protected-resource"
        if path.isEmpty {
            return try await fetchJSON(urlString: rootURL)
        }
        let scopedURL = "\(origin)/.well-known/oauth-protected-resource\(path)"
        do {
            return try await fetchJSON(urlString: scopedURL)
        } catch {
            return try await fetchJSON(urlString: rootURL)
        }
    }

    private func fetchOIDCConfiguration(issuer: String) async throws -> OIDCConfiguration {
        let trimmedIssuer = issuer.trimmingTrailingSlashes()
        let oidcURL = "\(trimmedIssuer)/.well-known/openid-configuration"
        do {
            return try await fetchJSON(urlString: oidcURL)
        } catch let oidcError {
            let rfc8414URL = "\(trimmedIssuer)/.well-known/oauth-authorization-server"
            do {
                return try await fetchJSON(urlString: rfc8414URL)
            } catch {
                throw OAuthDiscoveryError.httpFailure(
                    "Failed to fetch OIDC discovery from \(oidcURL): \(oidcError.localizedDescription)"
                )
            }
        }
    }

    private func fetchJSON<T: Decodable>(urlString: String) async throws -> T {
        guard let url = URL(string: urlString) else {
            throw OAuthDiscoveryError.invalidURL(urlString)
        }
        let response = try await transport.send(
            HTTPTransportRequest(method: "GET", url: url, headers: ["Accept": "application/json"])
        )
        guard (200..<300).contains(response.statusCode) else {
            throw OAuthDiscoveryError.httpFailure("HTTP \(response.statusCode) fetching \(urlString)")
        }
        do {
            return try JSONDecoder().decode(T.self, from: response.body)
        } catch {
            throw OAuthDiscoveryError.invalidJSON("Invalid JSON from \(urlString): \(error)")
        }
    }

    private func selectScopes(_ supported: [String]) -> [String] {
        guard !supported.isEmpty else { return Self.defaultScopes }
        let wanted = Self.defaultScopes.filter { supported.contains($0) }
        return wanted.isEmpty ? supported : wanted
    }

    private func isDefaultPort(_ port: Int, scheme: String) -> Bool {
        (scheme == "https" && port == 443) || (scheme == "http" && port == 80)
    }
    //#endregion
}

public struct OAuthDiscoveryResult: Codable, Sendable, Equatable {
    public let serverURL: String
    public let resource: String
    public let issuer: String
    public let authorizationEndpoint: String
    public let tokenEndpoint: String
    public let revocationEndpoint: String?
    public let clientId: String?
    public let scopes: [String]

    public init(
        serverURL: String,
        resource: String,
        issuer: String,
        authorizationEndpoint: String,
        tokenEndpoint: String,
        revocationEndpoint: String? = nil,
        clientId: String? = nil,
        scopes: [String] = OAuthDiscovery.defaultScopes
    ) {
        self.serverURL = serverURL
        self.resource = resource
        self.issuer = issuer
        self.authorizationEndpoint = authorizationEndpoint
        self.tokenEndpoint = tokenEndpoint
        self.revocationEndpoint = revocationEndpoint
        self.clientId = clientId
        self.scopes = scopes
    }
}

public enum OAuthDiscoveryError: Error, LocalizedError, Sendable {
    case invalidURL(String)
    case httpFailure(String)
    case invalidJSON(String)
    case missingMetadata(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let message),
             .httpFailure(let message),
             .invalidJSON(let message),
             .missingMetadata(let message):
            return message
        }
    }
}

//#region Private wire models and string helpers
private struct ProtectedResourceMetadata: Decodable {
    let resource: String?
    let authorizationServers: [String]
    let scopesSupported: [String]
    let clientId: String?

    enum CodingKeys: String, CodingKey {
        case resource
        case authorizationServers = "authorization_servers"
        case scopesSupported = "scopes_supported"
        case clientId = "client_id"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        resource = try container.decodeIfPresent(String.self, forKey: .resource)
        authorizationServers =
            try container.decodeIfPresent([String].self, forKey: .authorizationServers) ?? []
        scopesSupported =
            try container.decodeIfPresent([String].self, forKey: .scopesSupported) ?? []
        clientId = try container.decodeIfPresent(String.self, forKey: .clientId)
    }
}

private struct OIDCConfiguration: Decodable {
    let issuer: String
    let authorizationEndpoint: String
    let tokenEndpoint: String
    let revocationEndpoint: String?

    enum CodingKeys: String, CodingKey {
        case issuer
        case authorizationEndpoint = "authorization_endpoint"
        case tokenEndpoint = "token_endpoint"
        case revocationEndpoint = "revocation_endpoint"
    }
}

extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }

    func trimmingTrailingSlashes() -> String {
        var result = self
        while result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }
}
//#endregion
