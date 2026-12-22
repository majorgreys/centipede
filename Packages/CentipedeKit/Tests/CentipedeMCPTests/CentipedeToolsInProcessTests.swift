import Foundation
import XCTest
import MCP
import CentipedeCore
import CentipedeHub
import CentipedeHubClient
@testable import CentipedeTools
@testable import CentipedeMCP

/// Drives `ToolCatalog` against a `FakeHub` directly, with no HTTP in between.
final class CentipedeToolsInProcessTests: XCTestCase {
    private let dir = FileManager.default.temporaryDirectory.appendingPathComponent("centipede-inprocess-test-\(UUID().uuidString)")

    private func run(_ name: String, _ args: [String: JSONValue] = [:], hub: FakeHub) async throws -> ToolResult {
        let tool = try XCTUnwrap(ToolCatalog.named(name), name)
        return await tool.run(args, ToolEnvironment(hub: hub, configDir: dir))
    }

    func test_inProcessErrorsMatchHTTPMessages() async throws {
        let hub = FakeHub()
        hub.setFailure(HubError(.badRequest, "HQPlayer isn't configured (~/.config/centipede/hqplayer.json)"))
        let a = try await run("hqplayer_status", hub: hub)
        XCTAssertEqual(a, .failure("HQPlayer not configured. Set host in \(dir.appendingPathComponent("hqplayer.json").path)."))

        hub.setFailure(HubError(.upstreamError, "Search failed: boom"))
        let b = try await run("search", ["query": .string("x")], hub: hub)
        XCTAssertEqual(b, .failure("Search failed: boom"))
    }

    func test_hqplayerVolumeAcceptsIntAndDouble() async throws {
        let hub = FakeHub()
        for db in [3.0, -3.5] {
            let r = try await run("hqplayer_set_volume", ["db": .number(db)], hub: hub)
            XCTAssertEqual(r, .json(.object(["ok": .bool(true)])))
        }
        let volumes = hub.calls.filter { $0.method == .hqSet }.map(\.args)
        XCTAssertEqual(volumes, ["\(HQSetRequest.volume(3.0))", "\(HQSetRequest.volume(-3.5))"])
    }

    func test_unknownToolMessage() async {
        let r = await dispatch(params: .init(name: "nope", arguments: [:]), configDir: dir)
        XCTAssertEqual(r.isError, true)
        guard case .text(let text, _, _)? = r.content.first else { return XCTFail("no text") }
        XCTAssertEqual(text, "Unknown tool: nope")
    }

    func test_catalogExcludesGetImage() {
        XCTAssertNil(ToolCatalog.named("get_image"))
        XCTAssertTrue(allTools.contains { $0.name == "get_image" })
    }

    func test_nowPlayingTakesZoneId() async throws {
        let tool = try XCTUnwrap(ToolCatalog.named("now_playing"))
        XCTAssertEqual(tool.inputSchema["properties"]?["zone_id"]?["type"], .string("string"))
        XCTAssertNil(tool.inputSchema["required"])
        let hub = FakeHub()
        _ = try await run("now_playing", ["zone_id": .string("z2")], hub: hub)
        _ = try await run("now_playing", hub: hub)
        XCTAssertEqual(hub.calls.filter { $0.method == .nowPlaying }.map(\.args), ["zone=z2", "zone=nil"])
    }
}
