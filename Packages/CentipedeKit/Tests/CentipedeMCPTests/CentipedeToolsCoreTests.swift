import Foundation
import XCTest
import MCP
import CentipedeCore
import CentipedeHub
import CentipedeHubClient
@testable import CentipedeTools
@testable import CentipedeMCP

final class CentipedeToolsCoreTests: XCTestCase {
    private let dir = URL(fileURLWithPath: "/tmp/centipede-tools-test")

    func test_jsonValueNumberAccessors() {
        XCTAssertEqual(JSONValue.number(50).intValue, 50)
        XCTAssertNil(JSONValue.number(50.5).intValue)
        XCTAssertEqual(JSONValue.number(-3.5).doubleValue, -3.5)
    }

    func test_normalizeUnwrapsBothForms() {
        XCTAssertEqual(normalize(HubError(.notFound, "x"))?.message, "x")
        XCTAssertEqual(normalize(HubClientError.hub(HubError(.notFound, "x")))?.message, "x")
        XCTAssertNil(normalize(HubClientError.notRunning))
    }

    func test_failureMessageMatchesMCP() {
        let forms: [(HubError) -> Error] = [{ $0 }, { HubClientError.hub($0) }]
        for wrap in forms {
            XCTAssertEqual(
                failureMessage(wrap(HubError(.notFound, "HQPlayer isn't configured (no host)")), prefix: nil, configDir: dir),
                "HQPlayer not configured. Set host in \(dir.path)/hqplayer.json.")
            XCTAssertEqual(
                failureMessage(wrap(HubError(.notFound, "no zones available")), prefix: nil, configDir: dir),
                "No zone available. Use select_zone or list_zones first.")
            XCTAssertEqual(
                failureMessage(wrap(HubError(.upstreamError, "Search failed: boom")), prefix: "Search failed: ", configDir: dir),
                "Search failed: boom")
        }
    }

    func test_mcpValueRoundTrip() {
        let values: [JSONValue] = [
            .number(3), .number(12.5), .null, .bool(true), .string("s"),
            .object(["a": .array([.number(1), .object(["b": .number(2.5)])]), "c": .null]),
        ]
        for v in values { XCTAssertEqual(jsonValue(mcpValue(v)), v) }
        XCTAssertEqual(mcpValue(.number(3)), .int(3))
        XCTAssertEqual(mcpValue(.number(12.5)), .double(12.5))
        XCTAssertEqual(mcpValue(jsonValue(.int(3))), .int(3))
        XCTAssertEqual(mcpValue(jsonValue(.double(12.5))), .double(12.5))
    }
}
