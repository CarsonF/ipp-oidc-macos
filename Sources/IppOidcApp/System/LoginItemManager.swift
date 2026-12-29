import Foundation
import ServiceManagement

/// Manages a user LaunchAgent plist so Launch at Login survives ad-hoc signed updates without
/// duplicating entries in macOS Background Task Management.
@MainActor
final class LoginItemManager: ObservableObject {
    @Published private(set) var isEnabled = false
    @Published private(set) var lastError: String?

    private static let label = "family.full.ippoidc"
    private static let configuredDefaultsKey = "loginItemConfigured"

    var isSupported: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    var shouldAutoEnableOnSignIn: Bool {
        isSupported && !isEnabled && !UserDefaults.standard.bool(forKey: Self.configuredDefaultsKey)
    }

    private var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(Self.label).plist")
    }

    init() {
        migrateLegacyServiceIfNeeded()
        refresh()
    }

    func refresh() {
        guard isSupported else {
            isEnabled = false
            return
        }
        let exists = FileManager.default.fileExists(atPath: plistURL.path)
        isEnabled = exists
        if exists {
            updatePlistPathIfMoved()
        }
    }

    func setEnabled(_ enabled: Bool) {
        guard isSupported else { return }
        objectWillChange.send()
        lastError = nil
        UserDefaults.standard.set(true, forKey: Self.configuredDefaultsKey)

        // Remove any SMAppService registration for this build so it cannot duplicate the agent.
        try? SMAppService.mainApp.unregister()

        do {
            if enabled {
                try writeLaunchAgentPlist()
            } else if FileManager.default.fileExists(atPath: plistURL.path) {
                try FileManager.default.removeItem(at: plistURL)
            }
        } catch {
            lastError = error.localizedDescription
        }
        refresh()
    }

    //#region Helpers
    private func migrateLegacyServiceIfNeeded() {
        guard isSupported else { return }
        let legacyStatus = SMAppService.mainApp.status
        guard legacyStatus == .enabled || legacyStatus == .requiresApproval else { return }
        if legacyStatus == .enabled && !FileManager.default.fileExists(atPath: plistURL.path) {
            try? writeLaunchAgentPlist()
            UserDefaults.standard.set(true, forKey: Self.configuredDefaultsKey)
        }
        try? SMAppService.mainApp.unregister()
    }

    private func writeLaunchAgentPlist() throws {
        let dir = plistURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let bundleID = Bundle.main.bundleIdentifier ?? Self.label
        let plist: [String: Any] = [
            "Label": Self.label,
            "ProgramArguments": ["/usr/bin/open", "-g", "-a", Bundle.main.bundleURL.path],
            "RunAtLoad": true,
            "AssociatedBundleIdentifiers": [bundleID],
        ]
        let data = try PropertyListSerialization.data(
            fromPropertyList: plist,
            format: .xml,
            options: 0
        )
        try data.write(to: plistURL, options: .atomic)
    }

    private func updatePlistPathIfMoved() {
        guard
            let data = try? Data(contentsOf: plistURL),
            let dict = try? PropertyListSerialization.propertyList(
                from: data,
                options: [],
                format: nil
            ) as? [String: Any],
            let args = dict["ProgramArguments"] as? [String],
            args.last != Bundle.main.bundleURL.path
        else {
            return
        }
        try? writeLaunchAgentPlist()
    }
    //#endregion
}
