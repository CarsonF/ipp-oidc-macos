import Foundation

/// Computes dynamic keepalive delays from refresh token expiry and executes keepalive refreshes.
public struct TokenKeepaliveRunner: Sendable {
    public static let immediateThresholdSeconds: Int64 = 5 * 60
    public static let minDelaySeconds: Int64 = 60 * 60
    public static let maxDelaySeconds: Int64 = 14 * 86_400
    public static let fallbackDelaySeconds: Int64 = 7 * 86_400

    private let authManager: AuthManager

    public init(authManager: AuthManager) {
        self.authManager = authManager
    }

    public func run() async -> KeepaliveOutcome {
        guard let tokens = await authManager.currentTokens(),
              let refreshToken = tokens.refreshToken,
              !refreshToken.isEmpty
        else {
            return .skippedNotSignedIn
        }

        do {
            _ = try await authManager.getValidAccessToken(forceRefresh: true)
            return .refreshed
        } catch is IppAuthError {
            return .failedAuthExpired
        } catch let tokenErr as OAuthTokenError {
            return tokenErr.isInvalidGrant ? .failedAuthExpired : .retryTransient
        } catch {
            return .retryTransient
        }
    }

    /// Targets 50% of remaining refresh lifetime clamped to [1 hour, 14 days].
    public static func computeNextDelaySeconds(
        tokens: TokenSet,
        nowEpochSec: Int64,
        justRefreshed: Bool = false
    ) -> Int64? {
        guard let refreshToken = tokens.refreshToken, !refreshToken.isEmpty else {
            return nil
        }

        if let refreshExp = tokens.refreshExpiresAtEpochSec {
            let remaining = refreshExp - nowEpochSec
            if remaining <= immediateThresholdSeconds {
                return justRefreshed ? minDelaySeconds : 0
            }
            return min(max(remaining / 2, minDelaySeconds), maxDelaySeconds)
        }

        if !justRefreshed && tokens.obtainedAtEpochSec > 0 {
            let elapsed = max(nowEpochSec - tokens.obtainedAtEpochSec, 0)
            return max(fallbackDelaySeconds - elapsed, 0)
        }
        return fallbackDelaySeconds
    }
}

public enum KeepaliveOutcome: Sendable, Equatable {
    case skippedNotSignedIn
    case refreshed
    case retryTransient
    case failedAuthExpired
}
