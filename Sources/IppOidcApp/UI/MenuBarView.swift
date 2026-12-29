import AppKit
import IppOidcCore
import SwiftUI

/// Menu-bar popover for one-tap LAN discovery, OIDC sign-in, printer status, and app settings.
struct MenuBarView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var lanBrowser: LanServerBrowser
    @ObservedObject var loginItem: LoginItemManager
    @ObservedObject var updater: UpdateController
    @State private var showAdvanced = false

    init(model: AppModel) {
        self.model = model
        self.lanBrowser = model.lanBrowser
        self.loginItem = model.loginItem
        self.updater = model.updater
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection

            if let errorMessage = model.errorMessage {
                banner(text: errorMessage, systemImage: "exclamationmark.triangle.fill", tint: .orange)
            } else if let statusMessage = model.statusMessage {
                HStack(spacing: 6) {
                    if model.isBusy || model.isSyncingPrinters {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if model.session.isSignedIn {
                signedInContent
            } else {
                signedOutContent
            }

            Divider()
            footerSection
        }
        .padding(14)
        .frame(width: 340)
    }

    //#region Header
    private var headerSection: some View {
        HStack(spacing: 10) {
            Image(systemName: "printer.filled.and.paper")
                .font(.title3)
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(Color(red: 0x1e / 255.0, green: 0x3a / 255.0, blue: 0x5f / 255.0))
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

            VStack(alignment: .leading, spacing: 1) {
                Text("IPP OIDC")
                    .font(.headline)
                Text(subtitleText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if model.session.isSignedIn {
                Button {
                    Task { await model.syncPrinters(silent: false) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .disabled(model.isSyncingPrinters)
                .help("Sync printers now")
            }
        }
    }

    private var subtitleText: String {
        if model.sessionExpiredAlert {
            return "Sign-in required"
        }
        if model.session.isSignedIn {
            return model.session.displayName
                ?? model.session.email
                ?? model.session.username
                ?? "Signed in"
        }
        return "Sign in to sync printers"
    }
    //#endregion

    //#region Signed-out view
    private var signedOutContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.sessionExpiredAlert && !model.session.serverURL.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    banner(
                        text: "Your session expired. Sign in again to keep printing.",
                        systemImage: "key.fill",
                        tint: .orange
                    )
                    Button {
                        Task { await model.signIn(serverURL: model.session.serverURL) }
                    } label: {
                        Text("Sign in again")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isBusy)
                }
            }

            if !lanBrowser.servers.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Discovered on local network")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            lanBrowser.restart()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.caption2)
                        }
                        .buttonStyle(.borderless)
                        .help("Rescan local network")
                    }

                    ForEach(lanBrowser.servers) { server in
                        Button {
                            Task {
                                await model.signIn(serverURL: server.url, serverName: server.name)
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "wifi")
                                    .foregroundStyle(.tint)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(server.name)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Text(server.url)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("Sign in")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.tint)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(Color.primary.opacity(0.05))
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(model.isBusy)
                    }
                }
            } else if lanBrowser.localNetworkDenied {
                VStack(alignment: .leading, spacing: 6) {
                    banner(
                        text: "Local network access is blocked. Allow IPP OIDC in "
                            + "System Settings > Privacy & Security > Local Network "
                            + "to auto-discover servers.",
                        systemImage: "wifi.exclamationmark",
                        tint: .orange
                    )
                    HStack(spacing: 10) {
                        Button("Open Local Network Settings…") {
                            lanBrowser.openLocalNetworkSettings()
                        }
                        .buttonStyle(.link)
                        .font(.caption)

                        Button("Retry") {
                            lanBrowser.restart()
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                    }
                }
            } else if let lanError = lanBrowser.lastError {
                HStack(spacing: 6) {
                    Text("Discovery error: \(lanError)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer()
                    Button("Retry") {
                        lanBrowser.restart()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption2)
                }
            } else if lanBrowser.isSearching {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("Searching local network…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Print server")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                TextField("https://print.example.com", text: $model.serverURLInput)
                    .textFieldStyle(.roundedBorder)
                    .disabled(model.isBusy)
                    .onSubmit {
                        Task { await model.signIn() }
                    }

                DisclosureGroup("Advanced", isExpanded: $showAdvanced) {
                    TextField("OAuth client_id (optional)", text: $model.manualClientIdInput)
                        .textFieldStyle(.roundedBorder)
                        .disabled(model.isBusy)
                        .padding(.top, 4)
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                Button {
                    Task { await model.signIn() }
                } label: {
                    Text(model.isBusy ? "Signing in…" : "Sign in with SSO")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isBusy || model.serverURLInput.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }
    //#endregion

    //#region Signed-in view
    private var signedInContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Circle()
                    .fill(model.proxyPort > 0 ? Color.green : Color.orange)
                    .frame(width: 7, height: 7)
                Text(model.session.serverName ?? model.session.serverURL)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(model.session.serverURL)
                Spacer()
                if model.proxyPort > 0 {
                    Text("Ready")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.green)
                }
            }

            if model.printers.isEmpty {
                Text(model.isSyncingPrinters ? "Loading printers…" : "No printers found on server.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(model.printers) { printer in
                            printerRow(printer)
                        }
                    }
                }
                .frame(maxHeight: 220)
            }
        }
    }

    private func printerRow(_ printer: CupsPrinterSummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(printer.displayName)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Spacer()
                Text(stateLabel(for: printer))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(stateColor(for: printer))
            }

            if !printer.alerts.isEmpty {
                HStack(spacing: 4) {
                    ForEach(printer.alerts.prefix(3)) { alert in
                        Text(alert.label)
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(alertColor(alert.severity).opacity(0.15))
                            .foregroundStyle(alertColor(alert.severity))
                            .clipShape(Capsule())
                    }
                }
            }

            if !printer.markers.isEmpty {
                VStack(spacing: 4) {
                    ForEach(printer.markers) { marker in
                        MarkerBarView(marker: marker)
                    }
                }
            }
        }
        .padding(9)
        .background(Color.primary.opacity(0.05))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func stateLabel(for printer: CupsPrinterSummary) -> String {
        if !printer.isAcceptingJobs { return "Paused" }
        switch printer.state {
        case IppProtocol.printerStateProcessing: return "Printing"
        case IppProtocol.printerStateStopped: return "Stopped"
        default: return "Ready"
        }
    }

    private func stateColor(for printer: CupsPrinterSummary) -> Color {
        if !printer.isAcceptingJobs || printer.state == IppProtocol.printerStateStopped {
            return .orange
        }
        if printer.state == IppProtocol.printerStateProcessing {
            return .blue
        }
        return .green
    }

    private func alertColor(_ severity: AlertSeverity) -> Color {
        switch severity {
        case .error: return .red
        case .warning: return .orange
        case .info: return .secondary
        }
    }
    //#endregion

    //#region Footer and helpers
    private var footerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            if loginItem.isSupported {
                Toggle(
                    "Launch at login",
                    isOn: Binding(
                        get: { loginItem.isEnabled },
                        set: { loginItem.setEnabled($0) }
                    )
                )
                .toggleStyle(.checkbox)
                .font(.caption)

                if loginItem.requiresApproval {
                    HStack(spacing: 4) {
                        Text("Requires approval in Login Items.")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                        Button("Open Settings…") {
                            loginItem.openSystemSettings()
                        }
                        .buttonStyle(.link)
                        .font(.caption2)
                    }
                } else if let loginError = loginItem.lastError {
                    Text(loginError)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack {
                if updater.isConfigured {
                    Button("Check for Updates…") {
                        updater.checkForUpdates()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .disabled(!updater.canCheckForUpdates)
                }

                Spacer()

                if model.session.isSignedIn {
                    Button("Sign Out") {
                        Task { await model.signOut() }
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .disabled(model.isBusy)
                }

                Button("Quit") {
                    model.shutdown()
                    NSApp.terminate(nil)
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }
        }
    }

    private func banner(text: String, systemImage: String, tint: Color) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
                .font(.caption)
            Text(text)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
    //#endregion
}
