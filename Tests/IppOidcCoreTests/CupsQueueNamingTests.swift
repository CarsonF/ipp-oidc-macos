import XCTest
@testable import IppOidcCore

final class CupsQueueNamingTests: XCTestCase {
    func testSanitizesQueueNamesAndPrefixes() {
        XCTAssertEqual(
            CupsQueueNaming.localQueueName(forRemoteQueue: "Canon_MX490"),
            "IPPOIDC_Canon_MX490"
        )
        XCTAssertEqual(
            CupsQueueNaming.localQueueName(forRemoteQueue: "Office Color / 2nd Floor"),
            "IPPOIDC_Office_Color___2nd_Floor"
        )
        XCTAssertTrue(CupsQueueNaming.isManagedQueue("IPPOIDC_Canon_MX490"))
        XCTAssertFalse(CupsQueueNaming.isManagedQueue("Canon_MX490"))
    }

    func testBuildsLocalProxyURI() {
        XCTAssertEqual(
            CupsQueueNaming.localProxyURI(port: 19631, endpointPath: "/printers/Canon_MX490"),
            "ipp://127.0.0.1:19631/printers/Canon_MX490"
        )
        XCTAssertEqual(
            CupsQueueNaming.localProxyURI(port: 19631, endpointPath: "ipp/print"),
            "ipp://127.0.0.1:19631/ipp/print"
        )
    }

    func testResolvesLocationFallbackOrder() {
        XCTAssertEqual(
            CupsQueueNaming.resolvedLocation(
                printerLocation: "Office",
                serverName: "Full Cloud Printing",
                serverURL: "https://print.full.family"
            ),
            "Office"
        )
        XCTAssertEqual(
            CupsQueueNaming.resolvedLocation(
                printerLocation: "  ",
                serverName: "Full Cloud Printing",
                serverURL: "https://print.full.family"
            ),
            "Full Cloud Printing"
        )
        XCTAssertEqual(
            CupsQueueNaming.resolvedLocation(
                printerLocation: nil,
                serverName: nil,
                serverURL: "https://print.full.family"
            ),
            "print.full.family"
        )
        XCTAssertNil(
            CupsQueueNaming.resolvedLocation(
                printerLocation: nil,
                serverName: "",
                serverURL: nil
            )
        )
    }
}
