import Foundation

/// Builders and parsers for printer discovery, marker levels, and printer state alerts.
public enum IppOperations {
    public static func buildCupsGetPrinters(requestId: Int32) -> IppMessage {
        IppMessage(
            code: IppProtocol.opCupsGetPrinters,
            requestId: requestId,
            groups: [
                IppAttributeGroup(
                    tag: IppProtocol.tagOperationAttributes,
                    attributes: [
                        charsetAttr(),
                        languageAttr(),
                        keywordAttr("requested-attributes", printerSummaryAttributes),
                    ]
                ),
            ]
        )
    }

    public static func buildGetPrinterAttributes(requestId: Int32, printerURI: String) -> IppMessage {
        IppMessage(
            code: IppProtocol.opGetPrinterAttributes,
            requestId: requestId,
            groups: [
                IppAttributeGroup(
                    tag: IppProtocol.tagOperationAttributes,
                    attributes: [
                        charsetAttr(),
                        languageAttr(),
                        uriAttr("printer-uri", printerURI),
                        keywordAttr("requested-attributes", printerSummaryAttributes),
                    ]
                ),
            ]
        )
    }

    public static func parseCupsGetPrinters(_ response: IppMessage) throws -> [CupsPrinterSummary] {
        if response.code == IppProtocol.statusClientErrorNotFound {
            return []
        }
        try requireSuccess(response, operationName: "CUPS-Get-Printers")
        return response.groupsWithTag(IppProtocol.tagPrinterAttributes).compactMap { group in
            let uri = group.firstString("printer-uri-supported")
            guard let queueName = group.firstString("printer-name")
                ?? uri.flatMap(extractQueueNameFromURI)
            else {
                return nil
            }
            return buildSummary(
                group: group,
                queueName: queueName,
                endpointPath: "/printers/\(queueName)"
            )
        }
    }

    public static func parseSinglePrinter(
        _ response: IppMessage,
        fallbackQueueName: String,
        endpointPath: String
    ) throws -> CupsPrinterSummary {
        try requireSuccess(response, operationName: "Get-Printer-Attributes")
        guard let group = response.group(IppProtocol.tagPrinterAttributes) else {
            throw IppProtocolError(
                statusCode: response.code,
                message: "Missing printer attributes group"
            )
        }
        let resolvedName = group.firstString("printer-name")?.nilIfEmpty
            ?? group.firstString("printer-info")?.nilIfEmpty
            ?? fallbackQueueName
        return buildSummary(group: group, queueName: resolvedName, endpointPath: endpointPath)
    }

    public static func localEndpointURI(_ endpointPath: String) -> String {
        let clean = endpointPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return clean.isEmpty ? "ipp://localhost/" : "ipp://localhost/\(clean)"
    }

    public static func parseMarkerColors(_ raw: String?) -> [UInt32] {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              raw.caseInsensitiveCompare("none") != .orderedSame
        else {
            return []
        }
        var colors: [UInt32] = []
        let chars = Array(raw)
        var i = 0
        while i + 6 < chars.count {
            if chars[i] == "#" {
                let hex = String(chars[(i + 1)...(i + 6)])
                if let rgb = UInt32(hex, radix: 16) {
                    colors.append(0xFF00_0000 | rgb)
                    i += 7
                    continue
                }
            }
            i += 1
        }
        return colors
    }

    public static func parsePrinterMarkers(_ group: IppAttributeGroup) -> [PrinterMarker] {
        let names = group.strings("marker-names")
        let levels = group.ints("marker-levels")
        let lowLevels = group.ints("marker-low-levels")
        let highLevels = group.ints("marker-high-levels")
        let colors = group.strings("marker-colors")
        let types = group.strings("marker-types")

        let count = max(names.count, levels.count)
        guard count > 0 else { return [] }

        return (0..<count).map { idx in
            let name = idx < names.count
                ? (names[idx].trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "Supply \(idx + 1)")
                : "Supply \(idx + 1)"
            let level = idx < levels.count ? Int(levels[idx]) : -2
            let lowLevel = idx < lowLevels.count && lowLevels[idx] >= 0 ? Int(lowLevels[idx]) : nil
            let highLevel = idx < highLevels.count && highLevels[idx] > 0 ? Int(highLevels[idx]) : 100
            let colorValues = idx < colors.count ? parseMarkerColors(colors[idx]) : []
            let type = idx < types.count
                ? types[idx].trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                : nil
            return PrinterMarker(
                name: name,
                level: level,
                lowLevel: lowLevel,
                highLevel: highLevel,
                colorARGBValues: colorValues,
                type: type
            )
        }
    }

    public static func parsePrinterAlerts(_ reasons: [String]) -> [PrinterAlert] {
        var seen = Set<String>()
        var alerts: [PrinterAlert] = []
        for raw in reasons {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let (base, explicitSeverity) = splitReasonSuffix(trimmed.lowercased())
            guard base != "none" else { continue }
            let severity = explicitSeverity ?? defaultSeverityForReason(base)
            let label = friendlyReasonLabels[base] ?? formatFallbackReason(base)
            let dedupKey = "\(label)|\(severity.rawValue)"
            if seen.insert(dedupKey).inserted {
                alerts.append(PrinterAlert(rawReason: trimmed, label: label, severity: severity))
            }
        }
        return alerts.sorted { $0.severity.sortOrder < $1.severity.sortOrder }
    }

    //#region Helpers
    private static let printerSummaryAttributes = [
        "printer-name",
        "printer-uri-supported",
        "printer-info",
        "printer-location",
        "printer-make-and-model",
        "printer-state",
        "printer-state-reasons",
        "printer-is-accepting-jobs",
        "marker-names",
        "marker-levels",
        "marker-low-levels",
        "marker-high-levels",
        "marker-colors",
        "marker-types",
    ]

    private static func buildSummary(
        group: IppAttributeGroup,
        queueName: String,
        endpointPath: String
    ) -> CupsPrinterSummary {
        let stateReasons = group.strings("printer-state-reasons")
        return CupsPrinterSummary(
            queueName: queueName,
            displayName: group.firstString("printer-info")?.nilIfEmpty ?? queueName,
            location: group.firstString("printer-location")?.nilIfEmpty,
            makeAndModel: group.firstString("printer-make-and-model")?.nilIfEmpty,
            state: group.firstInt("printer-state") ?? IppProtocol.printerStateIdle,
            stateReasons: stateReasons,
            isAcceptingJobs: group.firstBoolean("printer-is-accepting-jobs") ?? true,
            markers: parsePrinterMarkers(group),
            alerts: parsePrinterAlerts(stateReasons),
            endpointPath: endpointPath
        )
    }

    private static func requireSuccess(_ response: IppMessage, operationName: String) throws {
        guard response.isSuccess else {
            let detail = response.statusMessage ?? "status 0x\(String(response.code, radix: 16))"
            throw IppProtocolError(
                statusCode: response.code,
                message: "\(operationName) failed: \(detail)"
            )
        }
    }

    private static func charsetAttr() -> IppAttribute {
        IppAttribute(name: "attributes-charset", values: [.text("utf-8", tag: IppProtocol.tagCharset)])
    }

    private static func languageAttr() -> IppAttribute {
        IppAttribute(
            name: "attributes-natural-language",
            values: [.text("en", tag: IppProtocol.tagNaturalLanguage)]
        )
    }

    private static func uriAttr(_ name: String, _ uri: String) -> IppAttribute {
        IppAttribute(name: name, values: [.text(uri, tag: IppProtocol.tagURI)])
    }

    private static func keywordAttr(_ name: String, _ values: [String]) -> IppAttribute {
        IppAttribute(name: name, values: values.map { .text($0, tag: IppProtocol.tagKeyword) })
    }

    private static func extractQueueNameFromURI(_ uri: String) -> String? {
        guard let path = URLComponents(string: uri)?.path else { return nil }
        let prefix = "/printers/"
        guard let range = path.range(of: prefix) else { return nil }
        return String(path[range.upperBound...])
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .nilIfEmpty
    }

    private static func splitReasonSuffix(_ reason: String) -> (String, AlertSeverity?) {
        if reason.hasSuffix("-error") {
            return (String(reason.dropLast("-error".count)), .error)
        }
        if reason.hasSuffix("-warning") {
            return (String(reason.dropLast("-warning".count)), .warning)
        }
        if reason.hasSuffix("-report") {
            return (String(reason.dropLast("-report".count)), .info)
        }
        return (reason, nil)
    }

    private static func defaultSeverityForReason(_ base: String) -> AlertSeverity {
        if errorReasons.contains(base) { return .error }
        if warningReasons.contains(base) { return .warning }
        return .info
    }

    private static func formatFallbackReason(_ base: String) -> String {
        let spaced = base.replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = spaced.first else { return spaced }
        return first.uppercased() + spaced.dropFirst()
    }

    private static let friendlyReasonLabels: [String: String] = [
        "marker-supply-low": "Ink low",
        "marker-supply-empty": "Ink empty",
        "toner-low": "Toner low",
        "toner-empty": "Toner empty",
        "media-low": "Paper low",
        "media-empty": "Out of paper",
        "media-needed": "Load paper",
        "media-jam": "Paper jam",
        "door-open": "Door open",
        "cover-open": "Cover open",
        "interlock-open": "Cover open",
        "offline": "Printer offline",
        "paused": "Printer paused",
        "moving-to-paused": "Pausing printer",
        "stopped-partly": "Printer stopped",
        "connecting-to-device": "Connecting to printer",
        "timed-out": "Printer timed out",
        "spool-area-full": "Printer memory full",
        "marker-waste-almost-full": "Waste ink almost full",
        "marker-waste-full": "Waste ink full",
    ]

    private static let errorReasons: Set<String> = [
        "marker-supply-empty",
        "toner-empty",
        "media-empty",
        "media-needed",
        "media-jam",
        "door-open",
        "cover-open",
        "interlock-open",
        "offline",
        "stopped-partly",
        "shutdown",
        "spool-area-full",
        "marker-waste-full",
    ]

    private static let warningReasons: Set<String> = [
        "marker-supply-low",
        "toner-low",
        "media-low",
        "paused",
        "moving-to-paused",
        "connecting-to-device",
        "timed-out",
        "marker-waste-almost-full",
    ]
    //#endregion
}

public struct CupsPrinterSummary: Sendable, Equatable, Identifiable {
    public var id: String { endpointPath }
    public let queueName: String
    public let displayName: String
    public let location: String?
    public let makeAndModel: String?
    public let state: Int32
    public let stateReasons: [String]
    public let isAcceptingJobs: Bool
    public let markers: [PrinterMarker]
    public let alerts: [PrinterAlert]
    public let endpointPath: String

    public init(
        queueName: String,
        displayName: String,
        location: String? = nil,
        makeAndModel: String? = nil,
        state: Int32 = IppProtocol.printerStateIdle,
        stateReasons: [String] = [],
        isAcceptingJobs: Bool = true,
        markers: [PrinterMarker] = [],
        alerts: [PrinterAlert] = [],
        endpointPath: String? = nil
    ) {
        self.queueName = queueName
        self.displayName = displayName
        self.location = location
        self.makeAndModel = makeAndModel
        self.state = state
        self.stateReasons = stateReasons
        self.isAcceptingJobs = isAcceptingJobs
        self.markers = markers
        self.alerts = alerts
        self.endpointPath = endpointPath ?? "/printers/\(queueName)"
    }
}

public struct PrinterMarker: Sendable, Equatable, Identifiable {
    public var id: String { "\(name)-\(type ?? "")-\(level)" }
    public let name: String
    public let level: Int
    public let lowLevel: Int?
    public let highLevel: Int
    public let colorARGBValues: [UInt32]
    public let type: String?

    public init(
        name: String,
        level: Int,
        lowLevel: Int? = nil,
        highLevel: Int = 100,
        colorARGBValues: [UInt32] = [],
        type: String? = nil
    ) {
        self.name = name
        self.level = level
        self.lowLevel = lowLevel
        self.highLevel = highLevel
        self.colorARGBValues = colorARGBValues
        self.type = type
    }

    public var isUnknown: Bool { level < 0 }

    public var percent: Int? {
        guard level >= 0, highLevel > 0 else { return nil }
        return min(max((level * 100) / highLevel, 0), 100)
    }

    public var isLow: Bool {
        guard !isUnknown, let lowLevel else { return false }
        return level <= lowLevel
    }
}

public enum AlertSeverity: String, Sendable, Equatable {
    case error
    case warning
    case info

    var sortOrder: Int {
        switch self {
        case .error: return 0
        case .warning: return 1
        case .info: return 2
        }
    }
}

public struct PrinterAlert: Sendable, Equatable, Identifiable {
    public var id: String { "\(rawReason)-\(severity.rawValue)" }
    public let rawReason: String
    public let label: String
    public let severity: AlertSeverity

    public init(rawReason: String, label: String, severity: AlertSeverity) {
        self.rawReason = rawReason
        self.label = label
        self.severity = severity
    }
}

public struct IppProtocolError: Error, LocalizedError, Sendable, Equatable {
    public let statusCode: UInt16
    public let message: String

    public init(statusCode: UInt16, message: String) {
        self.statusCode = statusCode
        self.message = message
    }

    public var errorDescription: String? { message }
}
