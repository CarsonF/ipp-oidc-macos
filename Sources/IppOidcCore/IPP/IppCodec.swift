import Foundation

/// Binary IPP 2.0 encoder and decoder.
public enum IppCodec {
    public static func encode(_ message: IppMessage) -> Data {
        var out = Data()
        out.append(message.versionMajor)
        out.append(message.versionMinor)
        appendUInt16BE(&out, message.code)
        appendInt32BE(&out, message.requestId)
        for group in message.groups {
            out.append(group.tag)
            for attr in group.attributes {
                writeAttribute(&out, name: attr.name, values: attr.values)
            }
        }
        out.append(IppProtocol.tagEndOfAttributes)
        if !message.documentData.isEmpty {
            out.append(message.documentData)
        }
        return out
    }

    public static func decode(_ data: Data) throws -> IppMessage {
        var reader = ByteReader(data)
        let versionMajor = try reader.readByte()
        let versionMinor = try reader.readByte()
        let code = try reader.readUInt16BE()
        let requestId = try reader.readInt32BE()

        var groups: [IppAttributeGroup] = []
        var currentGroupTag: UInt8?
        var currentAttrs: [(String, [IppValue])] = []

        func flushGroup() {
            guard let tag = currentGroupTag else { return }
            groups.append(
                IppAttributeGroup(
                    tag: tag,
                    attributes: currentAttrs.map { IppAttribute(name: $0.0, values: $0.1) }
                )
            )
            currentAttrs = []
        }

        while true {
            let tag = try reader.readByte()
            if tag == IppProtocol.tagEndOfAttributes {
                flushGroup()
                break
            }
            if tag < 0x10 {
                flushGroup()
                currentGroupTag = tag
                continue
            }
            guard currentGroupTag != nil else {
                throw IppCodecError.malformed(
                    "Attribute tag 0x\(String(tag, radix: 16)) before group delimiter"
                )
            }
            let name = try reader.readLengthPrefixedString()
            let value = try readValue(&reader, tag: tag)
            if !name.isEmpty {
                currentAttrs.append((name, [value]))
            } else {
                guard !currentAttrs.isEmpty else {
                    throw IppCodecError.malformed("Continuation value without preceding attribute")
                }
                currentAttrs[currentAttrs.count - 1].1.append(value)
            }
        }

        return IppMessage(
            versionMajor: versionMajor,
            versionMinor: versionMinor,
            code: code,
            requestId: requestId,
            groups: groups,
            documentData: reader.readRemaining()
        )
    }

    //#region Encoding helpers
    private static func writeAttribute(_ out: inout Data, name: String, values: [IppValue]) {
        guard !values.isEmpty else { return }
        for (idx, value) in values.enumerated() {
            writeValueItem(&out, name: idx == 0 ? name : "", value: value)
        }
    }

    private static func writeValueItem(_ out: inout Data, name: String, value: IppValue) {
        switch value {
        case .collection(let members):
            out.append(IppProtocol.tagBegCollection)
            writeLengthPrefixedString(&out, name)
            appendUInt16BE(&out, 0)
            for member in members {
                out.append(IppProtocol.tagMemberAttrName)
                appendUInt16BE(&out, 0)
                writeLengthPrefixedString(&out, member.name)
                for memberValue in member.values {
                    writeValueItem(&out, name: "", value: memberValue)
                }
            }
            out.append(IppProtocol.tagEndCollection)
            appendUInt16BE(&out, 0)
            appendUInt16BE(&out, 0)

        case .int(let intVal, let tag):
            out.append(tag)
            writeLengthPrefixedString(&out, name)
            appendUInt16BE(&out, 4)
            appendInt32BE(&out, intVal)

        case .bool(let boolVal):
            out.append(IppProtocol.tagBoolean)
            writeLengthPrefixedString(&out, name)
            appendUInt16BE(&out, 1)
            out.append(boolVal ? 1 : 0)

        case .text(let textVal, let tag):
            let bytes = Data(textVal.utf8)
            out.append(tag)
            writeLengthPrefixedString(&out, name)
            appendUInt16BE(&out, UInt16(bytes.count))
            out.append(bytes)

        case .resolution(let crossFeed, let feed, let units):
            out.append(IppProtocol.tagResolution)
            writeLengthPrefixedString(&out, name)
            appendUInt16BE(&out, 9)
            appendInt32BE(&out, crossFeed)
            appendInt32BE(&out, feed)
            out.append(units)

        case .range(let lower, let upper):
            out.append(IppProtocol.tagRangeOfInteger)
            writeLengthPrefixedString(&out, name)
            appendUInt16BE(&out, 8)
            appendInt32BE(&out, lower)
            appendInt32BE(&out, upper)

        case .outOfBand(let tag):
            out.append(tag)
            writeLengthPrefixedString(&out, name)
            appendUInt16BE(&out, 0)

        case .bytes(let raw, let tag):
            out.append(tag)
            writeLengthPrefixedString(&out, name)
            appendUInt16BE(&out, UInt16(raw.count))
            out.append(raw)
        }
    }

    private static func writeLengthPrefixedString(_ out: inout Data, _ text: String) {
        let bytes = Data(text.utf8)
        appendUInt16BE(&out, UInt16(bytes.count))
        out.append(bytes)
    }

    private static func appendUInt16BE(_ out: inout Data, _ value: UInt16) {
        out.append(UInt8((value >> 8) & 0xff))
        out.append(UInt8(value & 0xff))
    }

    private static func appendInt32BE(_ out: inout Data, _ value: Int32) {
        let unsigned = UInt32(bitPattern: value)
        out.append(UInt8((unsigned >> 24) & 0xff))
        out.append(UInt8((unsigned >> 16) & 0xff))
        out.append(UInt8((unsigned >> 8) & 0xff))
        out.append(UInt8(unsigned & 0xff))
    }
    //#endregion

    //#region Decoding helpers
    private static func readValue(_ reader: inout ByteReader, tag: UInt8) throws -> IppValue {
        let raw = try reader.readLengthPrefixedBytes()
        switch tag {
        case 0x10...0x1F:
            return .outOfBand(tag: tag)

        case IppProtocol.tagInteger, IppProtocol.tagEnum:
            guard raw.count == 4 else {
                throw IppCodecError.malformed("Expected 4 bytes for int/enum, got \(raw.count)")
            }
            return .int(readInt32BE(raw, offset: 0), tag: tag)

        case IppProtocol.tagBoolean:
            guard raw.count == 1 else {
                throw IppCodecError.malformed("Expected 1 byte for boolean, got \(raw.count)")
            }
            return .bool(raw[raw.startIndex] != 0)

        case IppProtocol.tagResolution:
            guard raw.count == 9 else {
                throw IppCodecError.malformed("Expected 9 bytes for resolution, got \(raw.count)")
            }
            return .resolution(
                crossFeed: readInt32BE(raw, offset: 0),
                feed: readInt32BE(raw, offset: 4),
                units: raw[raw.startIndex + 8]
            )

        case IppProtocol.tagRangeOfInteger:
            guard raw.count == 8 else {
                throw IppCodecError.malformed("Expected 8 bytes for range, got \(raw.count)")
            }
            return .range(
                lower: readInt32BE(raw, offset: 0),
                upper: readInt32BE(raw, offset: 4)
            )

        case IppProtocol.tagBegCollection:
            return try readCollection(&reader)

        case IppProtocol.tagTextWithLanguage, IppProtocol.tagNameWithLanguage:
            return .text(extractWithLanguageText(raw), tag: tag)

        case IppProtocol.tagTextWithoutLanguage,
             IppProtocol.tagNameWithoutLanguage,
             IppProtocol.tagKeyword,
             IppProtocol.tagURI,
             IppProtocol.tagURIScheme,
             IppProtocol.tagCharset,
             IppProtocol.tagNaturalLanguage,
             IppProtocol.tagMimeMediaType:
            return .text(String(decoding: raw, as: UTF8.self), tag: tag)

        default:
            return .bytes(raw, tag: tag)
        }
    }

    private static func readCollection(_ reader: inout ByteReader) throws -> IppValue {
        var members: [(String, [IppValue])] = []
        while true {
            let tag = try reader.readByte()
            let name = try reader.readLengthPrefixedString()
            if tag == IppProtocol.tagEndCollection {
                _ = try reader.readLengthPrefixedBytes()
                break
            }
            if tag == IppProtocol.tagMemberAttrName {
                let memberName = String(decoding: try reader.readLengthPrefixedBytes(), as: UTF8.self)
                members.append((memberName, []))
            } else {
                let memberValue = try readValue(&reader, tag: tag)
                guard !members.isEmpty else {
                    throw IppCodecError.malformed(
                        "Collection value (name='\(name)') before memberAttrName"
                    )
                }
                members[members.count - 1].1.append(memberValue)
            }
        }
        return .collection(members.map { IppAttribute(name: $0.0, values: $0.1) })
    }

    private static func extractWithLanguageText(_ raw: Data) -> String {
        guard raw.count >= 4 else { return String(decoding: raw, as: UTF8.self) }
        let base = raw.startIndex
        let langLen = (Int(raw[base]) << 8) | Int(raw[base + 1])
        let textLenOffset = 2 + langLen
        guard textLenOffset + 2 <= raw.count else { return String(decoding: raw, as: UTF8.self) }
        let textLen = (Int(raw[base + textLenOffset]) << 8) | Int(raw[base + textLenOffset + 1])
        let textStart = textLenOffset + 2
        guard textStart + textLen <= raw.count else { return String(decoding: raw, as: UTF8.self) }
        return String(decoding: raw[(base + textStart)..<(base + textStart + textLen)], as: UTF8.self)
    }

    private static func readInt32BE(_ data: Data, offset: Int) -> Int32 {
        let base = data.startIndex + offset
        let value = (UInt32(data[base]) << 24)
            | (UInt32(data[base + 1]) << 16)
            | (UInt32(data[base + 2]) << 8)
            | UInt32(data[base + 3])
        return Int32(bitPattern: value)
    }

    private struct ByteReader {
        let data: Data
        var index: Data.Index

        init(_ data: Data) {
            self.data = data
            self.index = data.startIndex
        }

        mutating func readByte() throws -> UInt8 {
            guard index < data.endIndex else { throw IppCodecError.unexpectedEOF }
            let byte = data[index]
            index = data.index(after: index)
            return byte
        }

        mutating func readUInt16BE() throws -> UInt16 {
            let hi = try readByte()
            let lo = try readByte()
            return (UInt16(hi) << 8) | UInt16(lo)
        }

        mutating func readInt32BE() throws -> Int32 {
            let b0 = UInt32(try readByte())
            let b1 = UInt32(try readByte())
            let b2 = UInt32(try readByte())
            let b3 = UInt32(try readByte())
            return Int32(bitPattern: (b0 << 24) | (b1 << 16) | (b2 << 8) | b3)
        }

        mutating func readLengthPrefixedBytes() throws -> Data {
            let length = Int(try readUInt16BE())
            guard let end = data.index(index, offsetBy: length, limitedBy: data.endIndex) else {
                throw IppCodecError.unexpectedEOF
            }
            let slice = data[index..<end]
            index = end
            return Data(slice)
        }

        mutating func readLengthPrefixedString() throws -> String {
            String(decoding: try readLengthPrefixedBytes(), as: UTF8.self)
        }

        mutating func readRemaining() -> Data {
            let remaining = Data(data[index..<data.endIndex])
            index = data.endIndex
            return remaining
        }
    }
    //#endregion
}

public enum IppCodecError: Error, LocalizedError, Sendable, Equatable {
    case unexpectedEOF
    case malformed(String)

    public var errorDescription: String? {
        switch self {
        case .unexpectedEOF:
            return "Unexpected end of IPP stream"
        case .malformed(let detail):
            return detail
        }
    }
}
