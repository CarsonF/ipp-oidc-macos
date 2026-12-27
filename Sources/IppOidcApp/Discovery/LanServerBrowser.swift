import Foundation
import IppOidcCore
import Network

/// Browses `_ipp-oidc._tcp.` on the LAN via `NWBrowser` and emits servers with public HTTPS URLs.
@MainActor
final class LanServerBrowser: ObservableObject {
    @Published private(set) var servers: [DiscoveredPrintServer] = []

    private var browser: NWBrowser?
    private let queue = DispatchQueue(label: "family.full.ippoidc.lan-browser")

    func start() {
        guard browser == nil else { return }
        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(
            type: LanServerParser.serviceType,
            domain: "local."
        )
        let params = NWParameters.tcp
        params.includePeerToPeer = false

        let newBrowser = NWBrowser(for: descriptor, using: params)
        newBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            let parsed = Self.parseResults(results)
            Task { @MainActor in
                self?.servers = parsed
            }
        }
        newBrowser.start(queue: queue)
        browser = newBrowser
    }

    func stop() {
        browser?.cancel()
        browser = nil
    }

    //#region Helpers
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
