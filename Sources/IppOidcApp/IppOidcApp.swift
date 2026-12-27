import AppKit
import SwiftUI

/// Menu-bar entrypoint for IPP OIDC on macOS.
@main
struct IppOidcApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(model: model)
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

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
