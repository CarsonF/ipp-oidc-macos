import AppKit
import Foundation
import IppOidcCore
import Network

/// Browses `_ipp-oidc._tcp.` on the LAN via `NWBrowser` and emits servers with public HTTPS URLs.
@MainActor
final class LanServerBrowser: ObservableObject {
    @Published private(set) var servers: [DiscoveredPrintServer] = []
    @Published private(set) var isSearching = false
    @Published private(set) var localNetworkDenied = false
    @Published private(set) var lastError: String?

    private var browser: NWBrowser?
    private var generation: UInt64 = 0

    func start() {
        guard browser == nil else { return }
        generation &+= 1
        let currentGeneration = generation
        localNetworkDenied = false
        lastError = nil
        isSearching = true

        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(
            type: LanServerParser.serviceType,
            domain: nil
        )
        let params = NWParameters()
        params.includePeerToPeer = false

        let newBrowser = NWBrowser(for: descriptor, using: params)
        newBrowser.stateUpdateHandler = { [weak self] state in
            let update = Self.classifyState(state)
            Task { @MainActor in
                guard let self, self.generation == currentGeneration, let update else { return }
                self.applyStateUpdate(update)
            }
        }
        newBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            let parsed = Self.parseResults(results)
            Task { @MainActor in
                guard let self, self.generation == currentGeneration else { return }
                self.servers = parsed
                if !parsed.isEmpty {
                    self.localNetworkDenied = false
                    self.lastError = nil
                }
            }
        }
        browser = newBrowser
        newBrowser.start(queue: .main)
    }

    func stop() {
        generation &+= 1
        browser?.cancel()
        browser = nil
        servers = []
        isSearching = false
        localNetworkDenied = false
        lastError = nil
    }

    func restart() {
        stop()
        start()
    }

    func openLocalNetworkSettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork"
        ) else {
            return
        }
        _ = NSWorkspace.shared.open(url)
    }

    //#region Helpers
    private enum BrowserStateUpdate: Sendable {
        case ready
        case waiting(message: String, isPolicyDenied: Bool)
        case failed(message: String, isPolicyDenied: Bool)
        case cancelled
    }

    private func applyStateUpdate(_ update: BrowserStateUpdate) {
        switch update {
        case .ready:
            isSearching = true
            localNetworkDenied = false
            lastError = nil

        case .waiting(let message, let isPolicyDenied):
            isSearching = false
            localNetworkDenied = isPolicyDenied
            lastError = isPolicyDenied ? nil : message

        case .failed(let message, let isPolicyDenied):
            browser?.cancel()
            browser = nil
            isSearching = false
            localNetworkDenied = isPolicyDenied
            lastError = isPolicyDenied ? nil : message

        case .cancelled:
            isSearching = false
        }
    }

    nonisolated private static func isPolicyDenied(_ error: NWError) -> Bool {
        // kDNSServiceErr_PolicyDenied (-65570) indicates macOS blocked Local Network access.
        if case .dns(let code) = error, code == -65570 {
            return true
        }
        return false
    }

    nonisolated private static func classifyState(
        _ state: NWBrowser.State
    ) -> BrowserStateUpdate? {
        switch state {
        case .setup:
            return nil
        case .ready:
            return .ready
        case .waiting(let error):
            return .waiting(
                message: error.localizedDescription,
                isPolicyDenied: isPolicyDenied(error)
            )
        case .failed(let error):
            return .failed(
                message: error.localizedDescription,
                isPolicyDenied: isPolicyDenied(error)
            )
        case .cancelled:
            return .cancelled
        @unknown default:
            return nil
        }
    }

    nonisolated private static func parseResults(
        _ results: Set<NWBrowser.Result>
    ) -> [DiscoveredPrintServer] {
        var discovered: [DiscoveredPrintServer] = []
        for result in results {
            guard case .service(let name, _, _, _) = result.endpoint else { continue }
            guard case .bonjour(let txtRecord) = result.metadata else { continue }
            var txtMap: [String: Data] = [:]
            for (key, value) in txtRecord.dictionary {
                txtMap[key] = Data(value.utf8)
            }
            if let server = LanServerParser.parseDiscoveredServer(
                serviceName: name,
                txtRecords: txtMap
            ) {
                discovered = LanServerParser.mergeDiscovered(existing: discovered, incoming: server)
            }
        }
        return discovered
    }
    //#endregion
}
