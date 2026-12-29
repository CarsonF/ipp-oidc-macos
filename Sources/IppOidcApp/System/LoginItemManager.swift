import Foundation
import ServiceManagement

/// Manages the macOS Login Item (`SMAppService.mainApp`) and hands off registration across
/// ad-hoc signed Sparkle updates so System Settings never accumulates duplicate entries.
@MainActor
final class LoginItemManager: ObservableObject {
    @Published private(set) var status: SMAppService.Status = .notRegistered
    @Published private(set) var lastError: String?

    private static let reRegisterAfterUpdateKey = "reRegisterLoginItemAfterUpdate"
    private static let legacyLaunchAgentFilename = "family.full.ippoidc.plist"

    var isSupported: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    var isEnabled: Bool {
        status == .enabled
    }

    var requiresApproval: Bool {
        status == .requiresApproval
    }

    var shouldAutoEnableOnSignIn: Bool {
        isSupported && status == .notRegistered
    }

    private var legacyLaunchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent(Self.legacyLaunchAgentFilename)
    }

    init() {
        restoreLoginItemAfterUpdateOrMigration()
        refresh()
    }

    func refresh() {
        guard isSupported else {
            status = .notRegistered
            return
        }
        status = SMAppService.mainApp.status
    }

    func setEnabled(_ enabled: Bool) {
        guard isSupported else { return }
        objectWillChange.send()
        lastError = nil
        removeLegacyLaunchAgentIfPresent()

        if enabled && status == .requiresApproval {
            openSystemSettings()
            refresh()
            return
        }

        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            lastError = error.localizedDescription
        }
        refresh()
        if enabled && status == .requiresApproval {
            lastError = nil
        }
    }

    /// Unregisters this build's cdhash-bound login item right before Sparkle swaps the bundle,
    /// flagging the updated build to re-register cleanly on relaunch.
    func prepareForAppUpdate() {
        guard isSupported else { return }
        let current = SMAppService.mainApp.status
        guard current == .enabled || current == .requiresApproval else { return }
        UserDefaults.standard.set(true, forKey: Self.reRegisterAfterUpdateKey)
        UserDefaults.standard.synchronize()
        try? SMAppService.mainApp.unregister()
        refresh()
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    //#region Helpers
    private func restoreLoginItemAfterUpdateOrMigration() {
        guard isSupported else { return }
        var shouldRegister = false

        if removeLegacyLaunchAgentIfPresent() {
            shouldRegister = true
        }
        if UserDefaults.standard.bool(forKey: Self.reRegisterAfterUpdateKey) {
            UserDefaults.standard.removeObject(forKey: Self.reRegisterAfterUpdateKey)
            shouldRegister = true
        }

        if shouldRegister && SMAppService.mainApp.status != .enabled {
            try? SMAppService.mainApp.register()
        }
    }

    @discardableResult
    private func removeLegacyLaunchAgentIfPresent() -> Bool {
        let path = legacyLaunchAgentURL.path
        guard FileManager.default.fileExists(atPath: path) else { return false }
        try? FileManager.default.removeItem(at: legacyLaunchAgentURL)
        return true
    }
    //#endregion
}
