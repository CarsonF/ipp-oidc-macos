import AppKit
import SwiftUI

/// Menu-bar entrypoint for IPP OIDC on macOS.
@main
struct IppOidcApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra(isInserted: menuBarInsertedBinding) {
            MenuBarView(model: model)
                .background(
                    WindowVisibilityObserver(
                        onOpen: { model.onPopoverOpened() },
                        onClose: { model.onPopoverClosed() }
                    )
                )
                .onAppear {
                    model.onPopoverOpened()
                }
                .onDisappear {
                    model.onPopoverClosed()
                }
        } label: {
            Image(systemName: menuBarSymbolName)
                .symbolRenderingMode(.hierarchical)
        }
        .menuBarExtraStyle(.window)
    }

    private var menuBarInsertedBinding: Binding<Bool> {
        Binding(
            get: { model.isMenuBarInserted },
            set: { newValue in
                if model.isMenuBarInserted != newValue {
                    model.isMenuBarInserted = newValue
                }
            }
        )
    }

    private var menuBarSymbolName: String {
        if model.sessionExpiredAlert {
            return "exclamationmark.triangle.fill"
        }
        return model.session.isSignedIn ? "printer.filled.and.paper" : "printer"
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Keep the app strictly in the menu bar without a Dock icon.
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        NotificationCenter.default.post(name: .ippOidcReopenRequested, object: nil)
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

extension Notification.Name {
    static let ippOidcReopenRequested = Notification.Name("family.full.ippoidc.reopenRequested")
}

//#region Popover visibility bridge
private struct WindowVisibilityObserver: NSViewRepresentable {
    let onOpen: @MainActor () -> Void
    let onClose: @MainActor () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onOpen: onOpen, onClose: onClose)
    }

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        let coordinator = context.coordinator
        view.onWindowChanged = { [weak coordinator] window in
            coordinator?.attach(to: window)
        }
        return view
    }

    func updateNSView(_ nsView: ObserverView, context: Context) {
        context.coordinator.onOpen = onOpen
        context.coordinator.onClose = onClose
        context.coordinator.attach(to: nsView.window)
    }

    static func dismantleNSView(_ nsView: ObserverView, coordinator: Coordinator) {
        nsView.onWindowChanged = nil
        coordinator.detach()
    }

    @MainActor
    final class Coordinator {
        var onOpen: @MainActor () -> Void
        var onClose: @MainActor () -> Void

        private weak var observedWindow: NSWindow?
        private var observers: [NSObjectProtocol] = []

        init(onOpen: @escaping @MainActor () -> Void, onClose: @escaping @MainActor () -> Void) {
            self.onOpen = onOpen
            self.onClose = onClose
        }

        deinit {
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
        }

        func attach(to window: NSWindow?) {
            guard observedWindow !== window else { return }
            detach()
            guard let window else {
                onClose()
                return
            }
            observedWindow = window
            let center = NotificationCenter.default
            observers = [
                center.addObserver(
                    forName: NSWindow.didBecomeKeyNotification,
                    object: window,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in
                        self?.onOpen()
                    }
                },
                center.addObserver(
                    forName: NSWindow.didResignKeyNotification,
                    object: window,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in
                        self?.onClose()
                    }
                },
            ]
            if window.isKeyWindow || window.isVisible {
                onOpen()
            }
        }

        func detach() {
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
            observers.removeAll()
            observedWindow = nil
        }
    }

    final class ObserverView: NSView {
        var onWindowChanged: (@MainActor (NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindowChanged?(window)
        }
    }
}
//#endregion
