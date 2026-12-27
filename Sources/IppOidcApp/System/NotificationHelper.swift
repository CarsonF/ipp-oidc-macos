import Foundation
import UserNotifications

/// Posts local macOS alerts when an OIDC session expires and requires sign-in.
final class NotificationHelper: Sendable {
    private static let authExpiredIdentifier = "ippoidc.auth.expired"

    private var isBundledApp: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    func requestAuthorizationIfNeeded() {
        guard isBundledApp else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func notifySignInRequired(serverURL: String?) {
        guard isBundledApp else { return }
        let content = UNMutableNotificationContent()
        content.title = "IPP OIDC sign-in required"
        if let host = serverURL.flatMap({ URLComponents(string: $0)?.host }) {
            content.body = "Your session for \(host) expired. Open IPP OIDC from the menu bar to sign in again."
        } else {
            content.body = "Your print session expired. Open IPP OIDC from the menu bar to sign in again."
        }
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: Self.authExpiredIdentifier,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    func clearSignInRequired() {
        guard isBundledApp else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(
            withIdentifiers: [Self.authExpiredIdentifier]
        )
    }
}
