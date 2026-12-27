import Foundation

/// Deterministic macOS CUPS queue naming so IPP OIDC manages only its own queues.
public enum CupsQueueNaming {
    public static let queuePrefix = "IPPOIDC_"

    /// Example: `"Canon_MX490"` -> `"IPPOIDC_Canon_MX490"`.
    public static func localQueueName(forRemoteQueue remoteQueue: String) -> String {
        let sanitized = remoteQueue
            .map { ch -> Character in
                if ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_" || ch == "-") {
                    return ch
                }
                return "_"
            }
        let cleaned = String(sanitized)
            .trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        let base = cleaned.isEmpty ? "Printer" : cleaned
        return "\(queuePrefix)\(base)"
    }

    public static func isManagedQueue(_ name: String) -> Bool {
        name.hasPrefix(queuePrefix)
    }

    public static func localProxyURI(port: UInt16, endpointPath: String) -> String {
        let trimmed = endpointPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedPath: String
        if trimmed.isEmpty || trimmed == "/" {
            normalizedPath = "/"
        } else {
            normalizedPath = "/" + trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        return "ipp://127.0.0.1:\(port)\(normalizedPath)"
    }
}
