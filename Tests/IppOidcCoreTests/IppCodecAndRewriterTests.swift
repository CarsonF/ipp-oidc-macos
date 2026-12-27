import Foundation
import XCTest
@testable import IppOidcCore

final class IppCodecAndRewriterTests: XCTestCase {
    func testRoundTripCupsGetPrintersAndMarkers() throws {
        let response = IppMessage(
            code: IppProtocol.statusSuccessfulOK,
            requestId: 7,
            groups: [
                IppAttributeGroup(
                    tag: IppProtocol.tagOperationAttributes,
                    attributes: [
                        IppAttribute(
                            name: "attributes-charset",
                            values: [.text("utf-8", tag: IppProtocol.tagCharset)]
                        ),
                    ]
                ),
                IppAttributeGroup(
                    tag: IppProtocol.tagPrinterAttributes,
                    attributes: [
                        IppAttribute(
                            name: "printer-name",
                            values: [.text("Canon_MX490", tag: IppProtocol.tagNameWithoutLanguage)]
                        ),
                        IppAttribute(
                            name: "printer-info",
                            values: [.text("Canon MX490", tag: IppProtocol.tagTextWithoutLanguage)]
                        ),
                        IppAttribute(
                            name: "printer-uri-supported",
                            values: [.text("ipp://localhost/printers/Canon_MX490", tag: IppProtocol.tagURI)]
                        ),
                        IppAttribute(
                            name: "printer-state",
                            values: [.int(IppProtocol.printerStateIdle, tag: IppProtocol.tagEnum)]
                        ),
                        IppAttribute(
                            name: "printer-state-reasons",
                            values: [.text("marker-supply-low-warning", tag: IppProtocol.tagKeyword)]
                        ),
                        IppAttribute(
                            name: "marker-names",
                            values: [
                                .text("Black", tag: IppProtocol.tagNameWithoutLanguage),
                                .text("Color", tag: IppProtocol.tagNameWithoutLanguage),
                            ]
                        ),
                        IppAttribute(
                            name: "marker-levels",
                            values: [.int(20), .int(85)]
                        ),
                        IppAttribute(
                            name: "marker-low-levels",
                            values: [.int(25), .int(15)]
                        ),
                        IppAttribute(
                            name: "marker-colors",
                            values: [
                                .text("#000000", tag: IppProtocol.tagNameWithoutLanguage),
                                .text("#00FFFF#FF00FF#FFFF00", tag: IppProtocol.tagNameWithoutLanguage),
                            ]
                        ),
                    ]
                ),
            ]
        )

        let encoded = IppCodec.encode(response)
        let decoded = try IppCodec.decode(encoded)
        XCTAssertEqual(decoded, response)

        let printers = try IppOperations.parseCupsGetPrinters(decoded)
        XCTAssertEqual(printers.count, 1)
        let canon = try XCTUnwrap(printers.first)
        XCTAssertEqual(canon.queueName, "Canon_MX490")
        XCTAssertEqual(canon.displayName, "Canon MX490")
        XCTAssertEqual(canon.markers.count, 2)
        XCTAssertTrue(canon.markers[0].isLow)
        XCTAssertEqual(canon.markers[1].colorARGBValues, [0xFF00_FFFF, 0xFFFF_00FF, 0xFFFF_FF00])
        XCTAssertEqual(canon.alerts.map(\.label), ["Ink low"])
    }

    func testRewritesRequestAndResponseURIsWhilePreservingDocumentBytes() throws {
        let documentPayload = Data("%PDF-1.7\nhello world\n".utf8)
        let request = IppMessage(
            code: IppProtocol.opPrintJob,
            requestId: 42,
            groups: [
                IppAttributeGroup(
                    tag: IppProtocol.tagOperationAttributes,
                    attributes: [
                        IppAttribute(
                            name: "attributes-charset",
                            values: [.text("utf-8", tag: IppProtocol.tagCharset)]
                        ),
                        IppAttribute(
                            name: "printer-uri",
                            values: [
                                .text("ipp://127.0.0.1:19631/printers/Canon_MX490", tag: IppProtocol.tagURI),
                            ]
                        ),
                    ]
                ),
            ],
            documentData: documentPayload
        )

        let rawReq = IppCodec.encode(request)
        let rewrittenReq = IppUriRewriter.rewriteRequestToUpstream(rawReq, localPort: 19631)
        let decodedReq = try IppCodec.decode(rewrittenReq)
        XCTAssertEqual(
            decodedReq.group(IppProtocol.tagOperationAttributes)?.firstString("printer-uri"),
            "ipp://localhost/printers/Canon_MX490"
        )
        XCTAssertEqual(decodedReq.documentData, documentPayload)

        let response = IppMessage(
            code: IppProtocol.statusSuccessfulOK,
            requestId: 42,
            groups: [
                IppAttributeGroup(
                    tag: IppProtocol.tagJobAttributes,
                    attributes: [
                        IppAttribute(
                            name: "job-uri",
                            values: [.text("ipps://print.full.family/jobs/99", tag: IppProtocol.tagURI)]
                        ),
                        IppAttribute(
                            name: "printer-more-info",
                            values: [.text("https://print.full.family/printers/Canon_MX490", tag: IppProtocol.tagURI)]
                        ),
                    ]
                ),
            ]
        )

        let rewrittenResp = IppUriRewriter.rewriteResponseToLocal(
            IppCodec.encode(response),
            localPort: 19631,
            remoteHost: "print.full.family"
        )
        let decodedResp = try IppCodec.decode(rewrittenResp)
        XCTAssertEqual(
            decodedResp.group(IppProtocol.tagJobAttributes)?.firstString("job-uri"),
            "ipp://127.0.0.1:19631/jobs/99"
        )
        // Non-IPP web links stay untouched.
        XCTAssertEqual(
            decodedResp.group(IppProtocol.tagJobAttributes)?.firstString("printer-more-info"),
            "https://print.full.family/printers/Canon_MX490"
        )
    }
}
