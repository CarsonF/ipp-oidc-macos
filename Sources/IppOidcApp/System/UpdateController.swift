import Foundation
import Sparkle

/// Wraps Sparkle 2 automatic updates when running as a bundled `.app` with a configured feed URL.
@MainActor
final class UpdateController: ObservableObject {
    @Published private(set) var canCheckForUpdates = false

    private let updaterController: SPUStandardUpdaterController?
    private var observation: NSKeyValueObservation?

    var isConfigured: Bool {
        updaterController != nil
    }

    init() {
        let info = Bundle.main.infoDictionary ?? [:]
        let feedURL = (info["SUFeedURL"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let pubKey = (info["SUPublicEDKey"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isBundled = Bundle.main.bundleURL.pathExtension == "app"

        if isBundled && !feedURL.isEmpty && !pubKey.isEmpty {
            let controller = SPUStandardUpdaterController(
                startingUpdater: true,
                updaterDelegate: nil,
                userDriverDelegate: nil
            )
            self.updaterController = controller
            self.canCheckForUpdates = controller.updater.canCheckForUpdates
            self.observation = controller.updater.observe(\.canCheckForUpdates, options: [.new]) {
                [weak self] updater, _ in
                Task { @MainActor in
                    self?.canCheckForUpdates = updater.canCheckForUpdates
                }
            }
        } else {
            self.updaterController = nil
        }
    }

    func checkForUpdates() {
        updaterController?.checkForUpdates(nil)
    }
}
