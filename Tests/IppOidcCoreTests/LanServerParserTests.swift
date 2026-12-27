import Foundation
import XCTest
@testable import IppOidcCore

final class LanServerParserTests: XCTestCase {
    func testAcceptsPublicHTTPSUrl() {
        let server = LanServerParser.parseDiscoveredServer(
            serviceName: "Full Cloud Printing",
            txtRecords: ["url": Data("https://print.full.family/".utf8)]
        )
        XCTAssertEqual(
            server,
            DiscoveredPrintServer(
                name: "Full Cloud Printing",
                url: "https://print.full.family",
                serviceName: "Full Cloud Printing"
            )
        )
    }

    func testRejectsHttpAndDotLocalHosts() {
        XCTAssertNil(
            LanServerParser.parseDiscoveredServer(
                serviceName: "Insecure",
                txtRecords: ["url": Data("http://print.full.family".utf8)]
            )
        )
        XCTAssertNil(
            LanServerParser.parseDiscoveredServer(
                serviceName: "Local",
                txtRecords: ["url": Data("https://bism.local".utf8)]
            )
        )
        XCTAssertNil(
            LanServerParser.parseDiscoveredServer(
                serviceName: "Bare",
                txtRecords: ["url": Data("print.full.family".utf8)]
            )
        )
    }

    func testMergeDeduplicatesCaseInsensitivelyAndSorts() {
        let a = DiscoveredPrintServer(name: "Zebra", url: "https://z.example.com")
        let b = DiscoveredPrintServer(name: "Alpha", url: "https://a.example.com")
        let updatedA = DiscoveredPrintServer(name: "Beta", url: "https://Z.example.com")

        let merged = LanServerParser.mergeDiscovered(existing: [a, b], incoming: updatedA)
        XCTAssertEqual(merged.map(\.name), ["Alpha", "Beta"])
    }
}
