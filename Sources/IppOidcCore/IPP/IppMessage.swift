import Foundation

/// Decoded or outgoing IPP 2.0 message with attribute groups and optional trailing document bytes.
public struct IppMessage: Sendable, Equatable {
    public let versionMajor: UInt8
    public let versionMinor: UInt8
    public let code: UInt16
    public let requestId: Int32
    public let groups: [IppAttributeGroup]
    public let documentData: Data

    public init(
        versionMajor: UInt8 = IppProtocol.versionMajor,
        versionMinor: UInt8 = IppProtocol.versionMinor,
        code: UInt16,
        requestId: Int32,
        groups: [IppAttributeGroup],
        documentData: Data = Data()
    ) {
        self.versionMajor = versionMajor
        self.versionMinor = versionMinor
        self.code = code
        self.requestId = requestId
        self.groups = groups
        self.documentData = documentData
    }

    public var isSuccess: Bool {
        IppProtocol.isSuccess(code)
    }

    public var statusMessage: String? {
        group(IppProtocol.tagOperationAttributes)?.firstString("status-message")
    }

    public func group(_ tag: UInt8) -> IppAttributeGroup? {
        groups.first { $0.tag == tag }
    }

    public func groupsWithTag(_ tag: UInt8) -> [IppAttributeGroup] {
        groups.filter { $0.tag == tag }
    }
}

public struct IppAttributeGroup: Sendable, Equatable {
    public let tag: UInt8
    public let attributes: [IppAttribute]

    public init(tag: UInt8, attributes: [IppAttribute]) {
        self.tag = tag
        self.attributes = attributes
    }

    public func attribute(_ name: String) -> IppAttribute? {
        attributes.first { $0.name == name }
    }

    public func firstString(_ name: String) -> String? {
        attribute(name)?.values.first?.asString
    }

    public func strings(_ name: String) -> [String] {
        attribute(name)?.values.compactMap(\.asString) ?? []
    }

    public func firstInt(_ name: String) -> Int32? {
        attribute(name)?.values.first?.asInt
    }

    public func ints(_ name: String) -> [Int32] {
        attribute(name)?.values.compactMap(\.asInt) ?? []
    }

    public func firstBoolean(_ name: String) -> Bool? {
        attribute(name)?.values.first?.asBool
    }
}

public struct IppAttribute: Sendable, Equatable {
    public let name: String
    public let values: [IppValue]

    public init(name: String, values: [IppValue]) {
        self.name = name
        self.values = values
    }
}

public enum IppValue: Sendable, Equatable {
    case int(Int32, tag: UInt8 = IppProtocol.tagInteger)
    case bool(Bool)
    case text(String, tag: UInt8)
    case resolution(crossFeed: Int32, feed: Int32, units: UInt8)
    case range(lower: Int32, upper: Int32)
    case collection([IppAttribute])
    case outOfBand(tag: UInt8)
    case bytes(Data, tag: UInt8)

    public var asString: String? {
        if case .text(let value, _) = self { return value }
        return nil
    }

    public var asInt: Int32? {
        if case .int(let value, _) = self { return value }
        return nil
    }

    public var asBool: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }
}
