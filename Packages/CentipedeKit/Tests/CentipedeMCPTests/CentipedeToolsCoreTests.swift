import Foundation
import XCTest
import MCP
import CentipedeCore
import CentipedeHub
import CentipedeHubClient
@testable import CentipedeTools
@testable import CentipedeMCP

final class CentipedeToolsCoreTests: XCTestCase {
    private let dir = FileManager.default.temporaryDirectory.appendingPathComponent("centipede-tools-test-\(UUID().uuidString)")

    func test_jsonValueNumberAccessors() {
        XCTAssertEqual(JSONValue.number(50).intValue, 50)
        XCTAssertNil(JSONValue.number(50.5).intValue)
        XCTAssertEqual(JSONValue.number(-3.5).doubleValue, -3.5)
    }

    func test_normalizeUnwrapsBothForms() {
        XCTAssertEqual(ToolErrors.normalize(HubError(.notFound, "x"))?.message, "x")
        XCTAssertEqual(ToolErrors.normalize(HubClientError.hub(HubError(.notFound, "x")))?.message, "x")
        XCTAssertNil(ToolErrors.normalize(HubClientError.notRunning))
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
            XCTAssertEqual(
                failureMessage(wrap(HubError.hqplayerTimedOut), prefix: "HQPlayer status failed: ", configDir: dir),
                "HQPlayer didn't answer in time.")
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

    func test_catalogToolWhenHubNotRunning() async throws {
        let empty = FileManager.default.temporaryDirectory
            .appendingPathComponent("centipede-notrunning-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: empty) }
        let result = await dispatch(
            params: .init(name: "list_zones", arguments: [:]), configDir: empty)
        XCTAssertEqual(result.isError, true)
        guard case .text(let text, _, _)? = result.content.first else { return XCTFail("no text") }
        XCTAssertEqual(text, "Centipede isn't running (start the app).")
        XCTAssertEqual(
            failureMessage(HubClientError.notRunning, prefix: "Failed: ", configDir: empty),
            "Centipede isn't running (start the app).")
    }
}
