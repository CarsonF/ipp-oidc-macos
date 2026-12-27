import Foundation
import XCTest
@testable import IppOidcCore

final class AuthAndKeepaliveTests: XCTestCase {
    func testPkceMatchesRfc7636Vector() {
        // RFC 7636 Appendix B test vector.
        let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        let expected = "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
        XCTAssertEqual(Pkce.computeS256Challenge(codeVerifier: verifier), expected)
    }

    func testPkceParseCallbackSuccessAndError() {
        let ok = Pkce.parseCallbackURI("ippoidc://oauth/callback?code=abc123&state=xyz789")
        XCTAssertEqual(ok, .success(code: "abc123", state: "xyz789"))

        let err = Pkce.parseCallbackURI(
            "ippoidc://oauth/callback?error=access_denied&error_description=User%20cancelled"
        )
        XCTAssertEqual(err, .failure(error: "access_denied", description: "User cancelled"))
    }

    func testOAuthDiscoveryAndSignInRefreshLifecycle() async throws {
        let transport = MockHTTPTransport { request in
            switch request.url.absoluteString {
            case "https://print.full.family/.well-known/oauth-protected-resource":
                return HTTPTransportResponse(
                    statusCode: 200,
                    body: Data("""
                    {
                      "resource": "https://print.full.family",
                      "authorization_servers": ["https://auth.full.family/application/o/print-oidc/"],
                      "scopes_supported": ["openid", "profile", "email", "offline_access"],
                      "client_id": "print-oidc"
                    }
                    """.utf8)
                )
            case "https://auth.full.family/application/o/print-oidc/.well-known/openid-configuration":
                return HTTPTransportResponse(
                    statusCode: 200,
                    body: Data("""
                    {
                      "issuer": "https://auth.full.family/application/o/print-oidc/",
                      "authorization_endpoint": "https://auth.full.family/application/o/authorize/",
                      "token_endpoint": "https://auth.full.family/application/o/token/",
                      "revocation_endpoint": "https://auth.full.family/application/o/revoke/"
                    }
                    """.utf8)
                )
            case "https://auth.full.family/application/o/token/":
                let bodyText = String(data: request.body ?? Data(), encoding: .utf8) ?? ""
                if bodyText.contains("grant_type=authorization_code") {
                    return HTTPTransportResponse(
                        statusCode: 200,
                        body: Data("""
                        {
                          "access_token": "tok-1",
                          "refresh_token": "ref-1",
                          "expires_in": 300,
                          "refresh_expires_in": 86400
                        }
                        """.utf8)
                    )
                }
                return HTTPTransportResponse(
                    statusCode: 200,
                    body: Data("""
                    {
                      "access_token": "tok-2",
                      "refresh_token": "ref-2",
                      "expires_in": 600,
                      "refresh_expires_in": 86400
                    }
                    """.utf8)
                )
            default:
                return HTTPTransportResponse(statusCode: 404)
            }
        }

        let clock = MutableClock(now: 1_700_000_000)
        let storage = MemoryAuthStore()
        let manager = AuthManager(
            storage: storage,
            discovery: OAuthDiscovery(transport: transport),
            tokenClient: TokenClient(transport: transport, clockEpochSeconds: { clock.now }),
            clockEpochSeconds: { clock.now }
        )

        let authURLString = try await manager.beginSignIn(rawServerURL: "print.full.family")
        let authURL = try XCTUnwrap(URLComponents(string: authURLString))
        let state = try XCTUnwrap(authURL.queryItems?.first { $0.name == "state" }?.value)

        let tokens = try await manager.completeSignIn(
            callbackURI: "ippoidc://oauth/callback?code=code-1&state=\(state)"
        )
        XCTAssertEqual(tokens.accessToken, "tok-1")
        XCTAssertEqual(tokens.refreshExpiresAtEpochSec, 1_700_086_400)

        let cached = try await manager.getValidAccessToken(forceRefresh: false)
        XCTAssertEqual(cached, "tok-1")

        // Advance past access token expiry minus 60s leeway to trigger refresh.
        clock.now = 1_700_000_250
        let refreshed = try await manager.getValidAccessToken(forceRefresh: false)
        XCTAssertEqual(refreshed, "tok-2")
    }

    func testKeepaliveDelayCalculations() {
        let now: Int64 = 1_700_000_000
        let thirtyDays = TokenSet(
            accessToken: "a",
            refreshToken: "r",
            expiresAtEpochSec: now + 300,
            obtainedAtEpochSec: now,
            refreshExpiresAtEpochSec: now + 30 * 86_400
        )
        XCTAssertEqual(
            TokenKeepaliveRunner.computeNextDelaySeconds(tokens: thirtyDays, nowEpochSec: now),
            TokenKeepaliveRunner.maxDelaySeconds
        )

        let expiringSoon = TokenSet(
            accessToken: "a",
            refreshToken: "r",
            expiresAtEpochSec: now + 300,
            obtainedAtEpochSec: now,
            refreshExpiresAtEpochSec: now + 120
        )
        XCTAssertEqual(
            TokenKeepaliveRunner.computeNextDelaySeconds(
                tokens: expiringSoon,
                nowEpochSec: now,
                justRefreshed: false
            ),
            0
        )
        XCTAssertEqual(
            TokenKeepaliveRunner.computeNextDelaySeconds(
                tokens: expiringSoon,
                nowEpochSec: now,
                justRefreshed: true
            ),
            TokenKeepaliveRunner.minDelaySeconds
        )

        let opaque = TokenSet(
            accessToken: "a",
            refreshToken: "r",
            expiresAtEpochSec: now + 300,
            obtainedAtEpochSec: now - 2 * 86_400,
            refreshExpiresAtEpochSec: nil
        )
        XCTAssertEqual(
            TokenKeepaliveRunner.computeNextDelaySeconds(tokens: opaque, nowEpochSec: now),
            5 * 86_400
        )
    }

    func testFileAuthStoreRoundTripAndPermissions() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ipp-oidc-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("session.json")
        let store = FileAuthStore(fileURL: fileURL)
        let saved = StoredAuthState(
            serverURL: "https://print.full.family",
            clientId: "print-oidc",
            managedLocalQueues: ["IPPOIDC_Canon_MX490"]
        )
        try store.save(saved)
        XCTAssertEqual(store.load(), saved)

        let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(perms, 0o600)

        try store.clear()
        XCTAssertNil(store.load())
    }
}

//#region Test helpers
private final class MockHTTPTransport: HTTPTransport, @unchecked Sendable {
    private let handler: (HTTPTransportRequest) throws -> HTTPTransportResponse

    init(_ handler: @escaping (HTTPTransportRequest) throws -> HTTPTransportResponse) {
        self.handler = handler
    }

    func send(_ request: HTTPTransportRequest) async throws -> HTTPTransportResponse {
        try handler(request)
    }
}

private final class MemoryAuthStore: AuthStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var state: StoredAuthState?

    func load() -> StoredAuthState? {
        lock.lock()
        defer { lock.unlock() }
        return state
    }

    func save(_ state: StoredAuthState) throws {
        lock.lock()
        defer { lock.unlock() }
        self.state = state
    }

    func clear() throws {
        lock.lock()
        defer { lock.unlock() }
        state = nil
    }
}

private final class MutableClock: @unchecked Sendable {
    var now: Int64
    init(now: Int64) { self.now = now }
}
//#endregion
