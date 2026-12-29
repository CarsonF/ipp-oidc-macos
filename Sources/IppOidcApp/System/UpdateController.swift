import AppKit
import Foundation
import Sparkle

/// Wraps Sparkle 2 automatic updates when running as a bundled `.app` with a configured feed URL.
@MainActor
final class UpdateController: ObservableObject {
    @Published private(set) var canCheckForUpdates = false

    private let updaterController: SPUStandardUpdaterController?
    private let delegate: SparkleUpdateDelegate?
    private var observation: NSKeyValueObservation?

    var isConfigured: Bool {
        updaterController != nil
    }

    init(onWillInstallUpdate: @escaping @MainActor @Sendable () -> Void = {}) {
        let info = Bundle.main.infoDictionary ?? [:]
        let feedURL = (info["SUFeedURL"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let pubKey = (info["SUPublicEDKey"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isBundled = Bundle.main.bundleURL.pathExtension == "app"

        if isBundled && !feedURL.isEmpty && !pubKey.isEmpty {
            let updateDelegate = SparkleUpdateDelegate(onWillInstall: onWillInstallUpdate)
            let controller = SPUStandardUpdaterController(
                startingUpdater: true,
                updaterDelegate: updateDelegate,
                userDriverDelegate: nil
            )
            self.delegate = updateDelegate
            self.updaterController = controller
            self.canCheckForUpdates = controller.updater.canCheckForUpdates
            self.observation = controller.updater.observe(\.canCheckForUpdates, options: [.new]) {
                [weak self] updater, _ in
                Task { @MainActor in
                    self?.canCheckForUpdates = updater.canCheckForUpdates
                }
            }
        } else {
            self.delegate = nil
            self.updaterController = nil
        }
    }

    func checkForUpdates() {
        updaterController?.checkForUpdates(nil)
    }
}

//#region Sparkle delegate
private final class SparkleUpdateDelegate: NSObject, SPUUpdaterDelegate {
    private let onWillInstall: @MainActor @Sendable () -> Void
    private var hasPendingInstallOnQuit = false

    init(onWillInstall: @escaping @MainActor @Sendable () -> Void) {
        self.onWillInstall = onWillInstall
        super.init()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWillTerminate),
            name: NSApplication.willTerminateNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        invokeOnWillInstall()
    }

    func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        invokeOnWillInstall()
    }

    func updater(
        _ updater: SPUUpdater,
        willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
    ) -> Bool {
        hasPendingInstallOnQuit = true
        return false
    }

    @objc private func handleWillTerminate() {
        guard hasPendingInstallOnQuit else { return }
        invokeOnWillInstall()
    }

    private func invokeOnWillInstall() {
        let handler = onWillInstall
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                handler()
            }
        } else {
            DispatchQueue.main.sync {
                MainActor.assumeIsolated {
                    handler()
                }
            }
        }
    }
}
//#endregion
