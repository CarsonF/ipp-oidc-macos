import AppKit
import Combine
import Foundation
import IppOidcCore

/// Coordinates auth, LAN discovery, the loopback IPP proxy, CUPS queue sync, and token keepalive.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var session = AuthSessionState()
    @Published private(set) var printers: [CupsPrinterSummary] = []
    @Published private(set) var isBusy = false
    @Published private(set) var isSyncingPrinters = false
    @Published private(set) var sessionExpiredAlert = false
    @Published private(set) var statusMessage: String?
    @Published private(set) var errorMessage: String?
    @Published private(set) var proxyPort: UInt16 = 0
    @Published var serverURLInput = ""
    @Published var manualClientIdInput = ""
    @Published var isMenuBarInserted = true {
        didSet {
            guard isMenuBarInserted != oldValue else { return }
            UserDefaults.standard.set(isMenuBarInserted, forKey: Self.menuBarInsertedDefaultsKey)
        }
    }

    let lanBrowser = LanServerBrowser()
    let loginItem: LoginItemManager
    let updater: UpdateController

    private static let menuBarInsertedDefaultsKey = "isMenuBarInserted"

    private let transport: URLSessionHTTPTransport
    private let authManager: AuthManager
    private let ippClient: IppClient
    private let proxy: LoopbackIppProxy
    private let queueSyncer = CupsQueueSyncer()
    private let webAuth = WebAuthSession()
    private let notifications = NotificationHelper()
    private var keepaliveTask: Task<Void, Never>?
    private var serverNameLookupTask: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?
    private var reopenObserver: NSObjectProtocol?
    private var cancellables = Set<AnyCancellable>()
    private var isPopoverOpen = false

    init() {
        let store = FileAuthStore(fileURL: FileAuthStore.defaultURL())
        let transport = URLSessionHTTPTransport()
        let discovery = OAuthDiscovery(transport: transport)
        let tokenClient = TokenClient(transport: transport)
        let authManager = AuthManager(
            storage: store,
            discovery: discovery,
            tokenClient: tokenClient
        )
        let loginItem = LoginItemManager()
        self.loginItem = loginItem
        self.updater = UpdateController(onWillInstallUpdate: {
            loginItem.prepareForAppUpdate()
        })
        self.transport = transport
        self.authManager = authManager
        self.ippClient = IppClient(transport: transport, tokenProvider: authManager)
        self.proxy = LoopbackIppProxy(authManager: authManager, transport: transport)

        if UserDefaults.standard.object(forKey: Self.menuBarInsertedDefaultsKey) != nil {
            self.isMenuBarInserted = UserDefaults.standard.bool(
                forKey: Self.menuBarInsertedDefaultsKey
            )
        }

        // Forward nested ObservableObject changes so views observing AppModel stay in sync.
        lanBrowser.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        lanBrowser.$servers
            .sink { [weak self] servers in self?.handleDiscoveredServersUpdated(servers) }
            .store(in: &cancellables)
        loginItem.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        updater.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.handleSystemWake()
            }
        }
        reopenObserver = NotificationCenter.default.addObserver(
            forName: .ippOidcReopenRequested,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.showMenuBarIcon()
            }
        }

        Task {
            await bootstrap()
        }
    }

    deinit {
        keepaliveTask?.cancel()
        serverNameLookupTask?.cancel()
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        if let reopenObserver {
            NotificationCenter.default.removeObserver(reopenObserver)
        }
    }

    func showMenuBarIcon() {
        if !isMenuBarInserted {
            isMenuBarInserted = true
        }
    }

    func onPopoverOpened() {
        loginItem.refresh()
        let wasOpen = isPopoverOpen
        isPopoverOpen = true
        if !session.isSignedIn {
            lanBrowser.start()
        } else if !wasOpen {
            Task {
                await syncPrinters(silent: true)
            }
        }
    }

    func onPopoverClosed() {
        isPopoverOpen = false
        if serverNameLookupTask == nil {
            lanBrowser.stop()
        }
    }

    func signIn(
        serverURL overrideURL: String? = nil,
        serverName overrideName: String? = nil
    ) async {
        let targetURL = (overrideURL ?? serverURLInput)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetURL.isEmpty else {
            errorMessage = "Enter a print server HTTPS URL or pick a discovered server."
            return
        }

        let resolvedName = overrideName
            ?? matchingDiscoveredServer(for: targetURL, in: lanBrowser.servers)?.name

        serverURLInput = targetURL
        isBusy = true
        errorMessage = nil
        statusMessage = "Connecting to server…"
        defer { isBusy = false }

        do {
            let authURLString = try await authManager.beginSignIn(
                rawServerURL: targetURL,
                manualClientId: manualClientIdInput,
                serverName: resolvedName
            )
            guard let authURL = URL(string: authURLString) else {
                throw OAuthDiscoveryError.invalidURL(authURLString)
            }
            statusMessage = "Waiting for sign-in…"
            let callbackURL = try await webAuth.authenticate(authorizationURL: authURL)
            _ = try await authManager.completeSignIn(callbackURI: callbackURL.absoluteString)

            sessionExpiredAlert = false
            notifications.clearSignInRequired()
            lanBrowser.stop()
            try await ensureProxyRunning()
            await syncPrinters(silent: false)

            // Enable Launch at Login on first successful sign-in so background printing persists.
            if loginItem.shouldAutoEnableOnSignIn {
                loginItem.setEnabled(true)
            }
        } catch {
            await authManager.cancelPendingSignIn()
            statusMessage = nil
            if isUserCancelledAuth(error) {
                errorMessage = nil
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }

    func syncPrinters(silent: Bool = false) async {
        guard session.isSignedIn, let serverURL = await authManager.currentServerURL() else {
            return
        }
        guard !isSyncingPrinters else { return }

        isSyncingPrinters = true
        if !silent {
            errorMessage = nil
            statusMessage = "Syncing printers…"
        }
        defer { isSyncingPrinters = false }

        do {
            let port = try await ensureProxyRunning()
            let remotePrinters = try await ippClient.getPrinters(serverURL: serverURL)
            printers = remotePrinters

            let previouslyManaged = await authManager.managedLocalQueues()
            let serverName = await authManager.currentServerName()
            let syncedQueues = try await queueSyncer.sync(
                printers: remotePrinters,
                proxyPort: port,
                serverName: serverName,
                serverURL: serverURL,
                previouslyManaged: previouslyManaged
            )
            try await authManager.saveManagedLocalQueues(syncedQueues)

            if !silent {
                statusMessage = remotePrinters.isEmpty
                    ? "Connected (no printers found)"
                    : "Synced \(remotePrinters.count) \(remotePrinters.count == 1 ? "printer" : "printers")"
            } else {
                statusMessage = nil
            }
            errorMessage = nil
        } catch let authErr as IppAuthError {
            statusMessage = nil
            if case .sessionExpired = authErr {
                sessionExpiredAlert = true
            }
            errorMessage = authErr.localizedDescription
        } catch {
            statusMessage = nil
            if !silent {
                errorMessage = error.localizedDescription
            }
        }
    }

    func signOut() async {
        isBusy = true
        errorMessage = nil
        statusMessage = "Signing out…"
        defer {
            isBusy = false
            statusMessage = nil
        }

        keepaliveTask?.cancel()
        keepaliveTask = nil
        serverNameLookupTask?.cancel()
        serverNameLookupTask = nil

        let managed = await authManager.managedLocalQueues()
        await queueSyncer.removeAllManaged(previouslyManaged: managed)
        try? await authManager.saveManagedLocalQueues([])

        proxy.stop()
        proxyPort = 0
        printers = []
        sessionExpiredAlert = false
        notifications.clearSignInRequired()

        await authManager.signOut()
        lanBrowser.start()
    }

    func shutdown() {
        keepaliveTask?.cancel()
        serverNameLookupTask?.cancel()
        lanBrowser.stop()
        proxy.stop()
    }

    //#region Bootstrap and keepalive
    private func bootstrap() async {
        notifications.requestAuthorizationIfNeeded()

        await authManager.setEventHandler { [weak self] event in
            Task { @MainActor in
                self?.handleAuthEvent(event)
            }
        }

        let initial = await authManager.currentSessionState()
        session = initial
        if serverURLInput.isEmpty {
            serverURLInput = initial.serverURL
        }
        if manualClientIdInput.isEmpty {
            manualClientIdInput = initial.clientId
        }

        if initial.isSignedIn {
            do {
                _ = try await ensureProxyRunning()
            } catch {
                errorMessage = "Could not start local print proxy: \(error.localizedDescription)"
            }
            if let tokens = await authManager.currentTokens() {
                scheduleKeepalive(for: tokens, justRefreshed: false)
            }
            await syncPrinters(silent: true)
            scheduleServerNameLookupIfNeeded(for: initial.serverURL)
        } else if isPopoverOpen {
            lanBrowser.start()
        }
    }

    private func handleAuthEvent(_ event: AuthEvent) {
        switch event {
        case .stateChanged(let state):
            session = state

        case .signedIn(let tokens, let state):
            session = state
            sessionExpiredAlert = false
            notifications.clearSignInRequired()
            scheduleKeepalive(for: tokens, justRefreshed: true)

        case .tokensRefreshed(let tokens, let state):
            session = state
            sessionExpiredAlert = false
            notifications.clearSignInRequired()
            scheduleKeepalive(for: tokens, justRefreshed: true)

        case .sessionExpired(let state):
            session = state
            sessionExpiredAlert = true
            keepaliveTask?.cancel()
            showMenuBarIcon()
            notifications.notifySignInRequired(serverURL: state.serverURL)

        case .signedOut(let state):
            session = state
            sessionExpiredAlert = false
            keepaliveTask?.cancel()
        }
    }

    private func scheduleServerNameLookupIfNeeded(for serverURL: String) {
        guard !serverURL.isEmpty, session.serverName == nil else { return }
        serverNameLookupTask?.cancel()
        lanBrowser.start()
        serverNameLookupTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            self?.finishServerNameLookup()
        }
    }

    private func finishServerNameLookup() {
        serverNameLookupTask?.cancel()
        serverNameLookupTask = nil
        if session.isSignedIn {
            lanBrowser.stop()
        }
    }

    private func handleDiscoveredServersUpdated(_ servers: [DiscoveredPrintServer]) {
        guard session.isSignedIn, session.serverName == nil, !session.serverURL.isEmpty else {
            return
        }
        guard let matched = matchingDiscoveredServer(for: session.serverURL, in: servers) else {
            return
        }
        finishServerNameLookup()
        Task {
            try? await authManager.saveServerName(matched.name)
            await syncPrinters(silent: true)
        }
    }

    private func matchingDiscoveredServer(
        for rawURL: String,
        in servers: [DiscoveredPrintServer]
    ) -> DiscoveredPrintServer? {
        guard let normalized = try? OAuthDiscovery.normalizeServerURL(
            rawURL,
            allowInsecureHTTP: false
        ) else {
            return nil
        }
        return servers.first {
            $0.url.caseInsensitiveCompare(normalized) == .orderedSame
        }
    }

    private func scheduleKeepalive(for tokens: TokenSet, justRefreshed: Bool) {
        keepaliveTask?.cancel()
        let now = Int64(Date().timeIntervalSince1970)
        guard let delaySec = TokenKeepaliveRunner.computeNextDelaySeconds(
            tokens: tokens,
            nowEpochSec: now,
            justRefreshed: justRefreshed
        ) else {
            return
        }

        let manager = authManager
        keepaliveTask = Task { [weak self] in
            if delaySec > 0 {
                let clampedNanos = UInt64(min(delaySec, 86_400 * 30)) * 1_000_000_000
                try? await Task.sleep(nanoseconds: clampedNanos)
            }
            guard !Task.isCancelled else { return }
            let outcome = await TokenKeepaliveRunner(authManager: manager).run()
            if outcome == .retryTransient {
                try? await Task.sleep(nanoseconds: 15 * 60 * 1_000_000_000)
                guard !Task.isCancelled else { return }
                await self?.rescheduleKeepaliveFromCurrentTokens()
            }
        }
    }

    private func rescheduleKeepaliveFromCurrentTokens() async {
        guard let tokens = await authManager.currentTokens() else { return }
        scheduleKeepalive(for: tokens, justRefreshed: false)
    }

    private func handleSystemWake() async {
        guard session.isSignedIn else { return }
        _ = try? await ensureProxyRunning()
        if let tokens = await authManager.currentTokens() {
            scheduleKeepalive(for: tokens, justRefreshed: false)
        }
        await syncPrinters(silent: true)
    }

    @discardableResult
    private func ensureProxyRunning() async throws -> UInt16 {
        let port = try await proxy.start()
        proxyPort = port
        return port
    }

    private func isUserCancelledAuth(_ error: Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == "com.apple.AuthenticationServices.WebAuthenticationSession"
            && nsError.code == 1
    }
    //#endregion
}
