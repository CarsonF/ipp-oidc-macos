import Foundation

/// Incremental HTTP/1.1 request parser and response serializer for the loopback IPP proxy.
public enum HttpWireCodec {
    public static let maxHeaderBytes = 64 * 1024
    public static let maxBodyBytes = 128 * 1024 * 1024

    public static func parseRequestHead(from buffer: Data) throws -> ParsedHTTPHead? {
        guard let delimiterRange = buffer.range(of: headerDelimiter) else {
            if buffer.count > maxHeaderBytes {
                throw HttpWireError.headersTooLarge
            }
            return nil
        }

        let headData = buffer.subdata(in: buffer.startIndex..<delimiterRange.lowerBound)
        guard let headString = String(data: headData, encoding: .utf8)
            ?? String(data: headData, encoding: .isoLatin1)
        else {
            throw HttpWireError.malformedRequest("Headers are not valid text")
        }

        let lines = headString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else {
            throw HttpWireError.malformedRequest("Empty request line")
        }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count == 3 else {
            throw HttpWireError.malformedRequest("Invalid request line: \(requestLine)")
        }

        let method = String(parts[0])
        let target = String(parts[1])
        let version = String(parts[2])

        var headers: [(String, String)] = []
        for line in lines.dropFirst() {
            guard !line.isEmpty else { continue }
            guard let colon = line.firstIndex(of: ":") else {
                throw HttpWireError.malformedRequest("Malformed header line: \(line)")
            }
            let name = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            headers.append((name, value))
        }

        let isChunked = headerValue(in: headers, named: "transfer-encoding")?
            .lowercased()
            .contains("chunked") ?? false
        let contentLength: Int?
        if let rawLength = headerValue(in: headers, named: "content-length") {
            guard let parsed = Int(rawLength), parsed >= 0 else {
                throw HttpWireError.malformedRequest("Invalid Content-Length: \(rawLength)")
            }
            if parsed > maxBodyBytes {
                throw HttpWireError.bodyTooLarge
            }
            contentLength = parsed
        } else {
            contentLength = nil
        }

        let expectsContinue = headerValue(in: headers, named: "expect")?
            .lowercased()
            .contains("100-continue") ?? false

        return ParsedHTTPHead(
            method: method,
            target: target,
            version: version,
            headers: headers,
            bodyStartOffset: delimiterRange.upperBound - buffer.startIndex,
            contentLength: contentLength,
            isChunked: isChunked,
            expectsContinue: expectsContinue
        )
    }

    /// Decodes a complete HTTP/1.1 chunked body, returning nil if more bytes are needed.
    public static func tryDecodeChunkedBody(from data: Data) throws -> Data? {
        var cursor = data.startIndex
        var decoded = Data()

        while true {
            guard let lineEnd = data.range(of: crlf, in: cursor..<data.endIndex) else {
                return nil
            }
            let sizeLineData = data.subdata(in: cursor..<lineEnd.lowerBound)
            guard let sizeLine = String(data: sizeLineData, encoding: .ascii) else {
                throw HttpWireError.malformedChunk("Non-ASCII chunk size line")
            }
            let sizeToken = sizeLine
                .split(separator: ";", maxSplits: 1)
                .first
                .map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
            guard let chunkSize = Int(sizeToken, radix: 16), chunkSize >= 0 else {
                throw HttpWireError.malformedChunk("Invalid chunk size: \(sizeLine)")
            }

            cursor = lineEnd.upperBound
            if chunkSize == 0 {
                // Consume optional trailer lines through the terminating blank CRLF.
                while true {
                    guard let trailerEnd = data.range(of: crlf, in: cursor..<data.endIndex) else {
                        return nil
                    }
                    if trailerEnd.lowerBound == cursor {
                        return decoded
                    }
                    cursor = trailerEnd.upperBound
                }
            }

            if decoded.count + chunkSize > maxBodyBytes {
                throw HttpWireError.bodyTooLarge
            }
            guard cursor + chunkSize + 2 <= data.endIndex else {
                return nil
            }
            decoded.append(data.subdata(in: cursor..<(cursor + chunkSize)))
            guard data[cursor + chunkSize] == 0x0D && data[cursor + chunkSize + 1] == 0x0A else {
                throw HttpWireError.malformedChunk("Missing CRLF after chunk payload")
            }
            cursor += chunkSize + 2
        }
    }

    public static func serializeContinueResponse() -> Data {
        Data("HTTP/1.1 100 Continue\r\n\r\n".utf8)
    }

    public static func serializeResponse(
        statusCode: Int,
        contentType: String? = nil,
        extraHeaders: [(String, String)] = [],
        body: Data = Data()
    ) -> Data {
        var lines = ["HTTP/1.1 \(statusCode) \(reasonPhrase(for: statusCode))"]
        if let contentType, !contentType.isEmpty {
            lines.append("Content-Type: \(contentType)")
        }
        for (name, value) in extraHeaders {
            lines.append("\(name): \(value)")
        }
        lines.append("Content-Length: \(body.count)")
        lines.append("Connection: close")
        lines.append("")
        lines.append("")
        var data = Data(lines.joined(separator: "\r\n").utf8)
        data.append(body)
        return data
    }

    //#region Helpers
    private static let crlf = Data([0x0D, 0x0A])
    private static let headerDelimiter = Data([0x0D, 0x0A, 0x0D, 0x0A])

    private static func headerValue(in headers: [(String, String)], named name: String) -> String? {
        let lower = name.lowercased()
        return headers.first { $0.0.lowercased() == lower }?.1
    }

    private static func reasonPhrase(for statusCode: Int) -> String {
        switch statusCode {
        case 200: return "OK"
        case 204: return "No Content"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 413: return "Payload Too Large"
        case 502: return "Bad Gateway"
        case 503: return "Service Unavailable"
        default: return "Status"
        }
    }
    //#endregion
}

public struct ParsedHTTPHead: Sendable, Equatable {
    public let method: String
    public let target: String
    public let version: String
    public let headers: [(String, String)]
    public let bodyStartOffset: Int
    public let contentLength: Int?
    public let isChunked: Bool
    public let expectsContinue: Bool

    public func headerValue(_ name: String) -> String? {
        let lower = name.lowercased()
        return headers.first { $0.0.lowercased() == lower }?.1
    }

    public static func == (lhs: ParsedHTTPHead, rhs: ParsedHTTPHead) -> Bool {
        lhs.method == rhs.method
            && lhs.target == rhs.target
            && lhs.version == rhs.version
            && lhs.bodyStartOffset == rhs.bodyStartOffset
            && lhs.contentLength == rhs.contentLength
            && lhs.isChunked == rhs.isChunked
            && lhs.expectsContinue == rhs.expectsContinue
            && lhs.headers.count == rhs.headers.count
            && zip(lhs.headers, rhs.headers).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
    }
}

public enum HttpWireError: Error, LocalizedError, Sendable, Equatable {
    case headersTooLarge
    case bodyTooLarge
    case malformedRequest(String)
    case malformedChunk(String)

    public var errorDescription: String? {
        switch self {
        case .headersTooLarge:
            return "HTTP headers exceed size limit"
        case .bodyTooLarge:
            return "HTTP body exceeds size limit"
        case .malformedRequest(let detail), .malformedChunk(let detail):
            return detail
        }
    }
}
