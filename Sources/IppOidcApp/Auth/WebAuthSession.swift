import AppKit
import AuthenticationServices
import Foundation

/// Runs OAuth 2.0 Authorization Code + PKCE login in `ASWebAuthenticationSession`.
/// Shares Safari cookies and passkeys (`prefersEphemeralWebBrowserSession = false`).
@MainActor
final class WebAuthSession: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var activeSession: ASWebAuthenticationSession?

    func authenticate(authorizationURL: URL, callbackScheme: String = "ippoidc") async throws -> URL {
        NSApp.activate(ignoringOtherApps: true)
        return try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: authorizationURL,
                callbackURLScheme: callbackScheme
            ) { [weak self] callbackURL, error in
                Task { @MainActor in
                    self?.activeSession = nil
                    if let callbackURL {
                        continuation.resume(returning: callbackURL)
                    } else if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(throwing: WebAuthSessionError.missingCallback)
                    }
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.activeSession = session
            if !session.start() {
                self.activeSession = nil
                continuation.resume(throwing: WebAuthSessionError.failedToStart)
            }
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
    }
}

enum WebAuthSessionError: Error, LocalizedError {
    case failedToStart
    case missingCallback

    var errorDescription: String? {
        switch self {
        case .failedToStart:
            return "Could not open the browser sign-in window"
        case .missingCallback:
            return "Sign-in finished without returning an OAuth callback URL"
        }
    }
}
