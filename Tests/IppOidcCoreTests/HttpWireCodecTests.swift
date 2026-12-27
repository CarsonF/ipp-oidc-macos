import Foundation
import XCTest
@testable import IppOidcCore

final class HttpWireCodecTests: XCTestCase {
    func testParsesHeadersAndExpectContinue() throws {
        let raw = Data(
            "POST /printers/Canon_MX490 HTTP/1.1\r\nHost: 127.0.0.1:19631\r\nContent-Type: application/ipp\r\nExpect: 100-continue\r\nTransfer-Encoding: chunked\r\n\r\n"
                .utf8
        )
        let head = try XCTUnwrap(try HttpWireCodec.parseRequestHead(from: raw))
        XCTAssertEqual(head.method, "POST")
        XCTAssertEqual(head.target, "/printers/Canon_MX490")
        XCTAssertTrue(head.isChunked)
        XCTAssertTrue(head.expectsContinue)
        XCTAssertEqual(head.headerValue("content-type"), "application/ipp")
        XCTAssertEqual(head.bodyStartOffset, raw.count)
    }

    func testDecodesChunkedBodyIncludingPartialAndTrailers() throws {
        let partial = Data("5\r\nhello\r\n6\r\n wo".utf8)
        XCTAssertNil(try HttpWireCodec.tryDecodeChunkedBody(from: partial))

        let complete = Data("5;ext=1\r\nhello\r\n6\r\n world\r\n0\r\nX-Trailer: ok\r\n\r\n".utf8)
        let decoded = try XCTUnwrap(try HttpWireCodec.tryDecodeChunkedBody(from: complete))
        XCTAssertEqual(String(data: decoded, encoding: .utf8), "hello world")
    }

    func testSerializesResponseWithContentLengthAndClose() {
        let body = Data([0x02, 0x00, 0x00, 0x00])
        let wire = HttpWireCodec.serializeResponse(
            statusCode: 200,
            contentType: IppProtocol.contentType,
            body: body
        )
        let text = String(data: wire.prefix(wire.count - body.count), encoding: .utf8) ?? ""
        XCTAssertTrue(text.contains("HTTP/1.1 200 OK\r\n"))
        XCTAssertTrue(text.contains("Content-Type: application/ipp\r\n"))
        XCTAssertTrue(text.contains("Content-Length: 4\r\n"))
        XCTAssertTrue(text.contains("Connection: close\r\n\r\n"))
        XCTAssertEqual(Data(wire.suffix(4)), body)
    }
}
