import Foundation
import ServiceManagement

/// Manages the macOS Login Item (`SMAppService.mainApp`) when running as a bundled `.app`.
@MainActor
final class LoginItemManager: ObservableObject {
    @Published private(set) var status: SMAppService.Status = .notRegistered
    @Published private(set) var lastError: String?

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

    init() {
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

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
