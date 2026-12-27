import Foundation

/// Pure DNS-SD TXT parsing, HTTPS validation, and deduplication for `_ipp-oidc._tcp.` records.
public enum LanServerParser {
    public static let serviceType = "_ipp-oidc._tcp"
    private static let txtKeyURL = "url"

    public static func parseDiscoveredServer(
        serviceName: String,
        txtRecords: [String: Data]
    ) -> DiscoveredPrintServer? {
        guard
            let entry = txtRecords.first(where: { $0.key.caseInsensitiveCompare(txtKeyURL) == .orderedSame }),
            let rawURL = String(data: entry.value, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
            !rawURL.isEmpty
        else {
            return nil
        }

        // Enforce explicit https:// so TXT entries cannot fall back to insecure or implicit schemes.
        guard rawURL.lowercased().hasPrefix("https://") else { return nil }
        guard let normalizedURL = try? OAuthDiscovery.normalizeServerURL(
            rawURL,
            allowInsecureHTTP: false
        ) else {
            return nil
        }

        guard let host = URLComponents(string: normalizedURL)?.host?.lowercased(), !host.isEmpty else {
            return nil
        }
        // Never select mDNS .local addresses; printing must keep working off home Wi-Fi.
        if host == "local" || host.hasSuffix(".local") {
            return nil
        }

        let cleanServiceName = serviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = cleanServiceName.isEmpty ? host : cleanServiceName
        return DiscoveredPrintServer(
            name: displayName,
            url: normalizedURL,
            serviceName: cleanServiceName
        )
    }

    public static func mergeDiscovered(
        existing: [DiscoveredPrintServer],
        incoming: DiscoveredPrintServer
    ) -> [DiscoveredPrintServer] {
        var byURL: [String: DiscoveredPrintServer] = [:]
        for item in existing {
            byURL[item.url.lowercased()] = item
        }
        byURL[incoming.url.lowercased()] = incoming
        return byURL.values.sorted { lhs, rhs in
            let nameCmp = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if nameCmp != .orderedSame {
                return nameCmp == .orderedAscending
            }
            return lhs.url.lowercased() < rhs.url.lowercased()
        }
    }

    public static func removeByServiceName(
        existing: [DiscoveredPrintServer],
        serviceName: String
    ) -> [DiscoveredPrintServer] {
        let target = serviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        return existing.filter { $0.serviceName != target }
    }
}

public struct DiscoveredPrintServer: Sendable, Equatable, Identifiable {
    public var id: String { url.lowercased() }
    public let name: String
    public let url: String
    public let serviceName: String

    public init(name: String, url: String, serviceName: String? = nil) {
        self.name = name
        self.url = url
        self.serviceName = serviceName ?? name
    }
}
