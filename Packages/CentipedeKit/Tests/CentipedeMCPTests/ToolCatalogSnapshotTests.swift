import Foundation
import MCP
import XCTest
@testable import CentipedeMCP

/// Pins the tool catalog `centipede-mcp` lists. Fixtures are recorded with
/// `RECORD_TOOL_SNAPSHOT=1` and read at test time from this file's directory
/// (via `#filePath`, no package resources).
final class ToolCatalogSnapshotTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-snap-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    private func encode(_ tools: [Tool]) throws -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .prettyPrinted]
        let data = try enc.encode(tools)
        XCTAssertEqual(data, try enc.encode(tools), "encoding is not stable")
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    private func check(_ tools: [Tool], fixture: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let url = URL(fileURLWithPath: "\(file)").deletingLastPathComponent()
            .appendingPathComponent("Fixtures").appendingPathComponent(fixture)
        let got = try encode(tools)
        if ProcessInfo.processInfo.environment["RECORD_TOOL_SNAPSHOT"] == "1" {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try got.write(to: url, atomically: true, encoding: .utf8)
            XCTFail("recorded \(fixture)", file: file, line: line)
            return
        }
        let want = try String(contentsOf: url, encoding: .utf8)
        XCTAssertEqual(got, want, "\(fixture) differs", file: file, line: line)
    }

    private func configure(_ file: String) throws {
        let body = file == "listenbrainz.json" ? #"{"username":"u"}"# : #"{"apiKey":"k","username":"u"}"#
        try body.write(to: dir.appendingPathComponent(file), atomically: true, encoding: .utf8)
    }

    func test_mcpToolsMatchSnapshot() throws {
        try check(allTools, fixture: "mcp-tools.json")
    }

    func test_visibleToolsMatchSnapshot() throws {
        try check(visibleTools(configDir: dir), fixture: "mcp-tools-none.json")
        try configure("listenbrainz.json")
        try check(visibleTools(configDir: dir), fixture: "mcp-tools-listenbrainz.json")
        try configure("lastfm.json")
        try check(visibleTools(configDir: dir), fixture: "mcp-tools-both.json")
    }
}
