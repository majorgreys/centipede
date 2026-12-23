import Foundation
import Darwin
import MCP
import XCTest
@testable import CentipedeHub
@testable import CentipedeMCP

/// MCP tools against a real `HubServer` over `FakeHub`, on an ephemeral
/// loopback port (never 47731) with a temp config dir (never `~/.config`).
final class ToolsViaHubTests: XCTestCase {
    private let token = String(repeating: "ef", count: 32)
    private var fake: FakeHub!
    private var server: HubServer!
    private var dir: URL!

    override func setUp() async throws {
        fake = FakeHub()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        server?.stop(); server = nil
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    @discardableResult
    private func startHub(on port: Int = 0) async throws -> Int {
        let fake = fake!
        server = HubServer(api: fake, subscribe: { fake.subscribe() }, snapshot: { [] }, token: token)
        let bound = try await server.start(preferredPort: port)
        XCTAssertNotEqual(bound, HubBootstrap.defaultPort)
        try writeHubJSON(port: bound)
        return bound
    }

    private func writeHubJSON(port: Int) throws {
        let json = "{\"url\":\"http://127.0.0.1:\(port)\",\"token\":\"\(token)\"}"
        try json.write(to: dir.appendingPathComponent("hub.json"), atomically: true, encoding: .utf8)
    }

    private func call(_ name: String, _ args: [String: Value] = [:]) async -> CallTool.Result {
        await dispatch(params: .init(name: name, arguments: args), configDir: dir)
    }

    private func text(_ r: CallTool.Result) -> String {
        for c in r.content { if case .text(let t, _, _) = c { return t } }
        return ""
    }

    private func json(_ r: CallTool.Result) throws -> [String: Any] {
        XCTAssertNotEqual(r.isError, true, text(r))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text(r).utf8)) as? [String: Any])
    }

    // MARK: names

    func test_toolNamesUnchanged() {
        let expected = [
            "now_playing", "list_zones", "select_zone", "pause", "resume", "next", "previous", "set_volume",
            "mute", "set_repeat", "set_shuffle", "set_auto_radio", "adjust_volume", "seek", "group_outputs",
            "ungroup_outputs", "transfer_zone", "play_from_queue", "get_queue", "get_image", "apply_mood",
            "browse_library", "play_browse_item", "list_playlists", "search", "play", "recent_history",
            "history_for_artist", "history_for_album", "played_today", "last_played", "library_search",
            "library_artist", "library_album", "library_stats", "library_rebuild", "library_random",
            "hqplayer_status", "hqplayer_info", "hqplayer_apply_profile", "hqplayer_set_filter",
            "hqplayer_set_shaping", "hqplayer_set_rate", "hqplayer_set_mode", "hqplayer_set_volume",
            "hqplayer_play", "hqplayer_pause", "hqplayer_stop", "hqplayer_next", "hqplayer_previous",
            "hqplayer_seek", "hqplayer_list_filters", "hqplayer_list_shapers", "hqplayer_list_rates",
            "hqplayer_list_modes", "hqplayer_list_profiles",
            "listens_top", "listens_recent", "listens_loved", "listens_now",
        ]
        XCTAssertEqual(expected.count, 60)
        XCTAssertEqual(allTools.map(\.name), expected)
    }

    // MARK: shapes

    func test_resultShapesUnchanged() async throws {
        try await startHub()

        let np = try json(await call("now_playing"))
        XCTAssertEqual(Set(np.keys), ["zone", "track", "artist", "album", "position_sec", "length_sec", "state", "image_key"])
        XCTAssertEqual(np["zone"] as? String, "Den")
        XCTAssertEqual(np["position_sec"] as? Int, 1)
        XCTAssertEqual(np["image_key"] as? String, "img1")

        let img = try json(await call("get_image", ["image_key": "k", "scale": "small"]))
        XCTAssertEqual(Set(img.keys), ["data_base64", "content_type"])
        XCTAssertEqual(img["data_base64"] as? String, Data([0xFF, 0xD8, 0xFF]).base64EncodedString())
        XCTAssertEqual(img["content_type"] as? String, "image/jpeg")
        XCTAssertTrue(fake.calls.contains(.init(method: .image, args: "key=k w=120 h=nil format=jpeg")))

        let mood = try json(await call("apply_mood", ["name": "evening"]))
        XCTAssertEqual(mood as? [String: String], ["prompt": "p"])

        let q = try json(await call("get_queue", ["limit": 3]))
        XCTAssertEqual(Set(q.keys), ["items"])
        let item = try XCTUnwrap((q["items"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(item.keys), ["queue_item_id", "length_sec", "image_key", "track", "artist", "album"])
        XCTAssertTrue(fake.calls.contains(.init(method: .queue, args: "zone=nil limit=3")))
    }

    func test_listZonesHasNoOutputsKey() async throws {
        try await startHub()
        let r = await call("list_zones")
        let arr = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text(r).utf8)) as? [[String: Any]])
        XCTAssertEqual(Set(try XCTUnwrap(arr.first).keys), ["id", "display_name", "state"])
    }

    func test_searchPlayAndPlaylistsStripItemKeyAndHint() async throws {
        try await startHub()
        let s = try json(await call("search", ["query": "x"]))
        for k in ["top_level", "artists"] {
            let it = try XCTUnwrap((s[k] as? [[String: Any]])?.first)
            XCTAssertEqual(Set(it.keys), ["title", "subtitle", "image_key"], k)
        }
        let pl = try json(await call("list_playlists"))
        XCTAssertEqual(Set(try XCTUnwrap((pl["playlists"] as? [[String: Any]])?.first).keys), ["title", "subtitle", "image_key"])
        XCTAssertEqual(pl["session_key"] as? String, "s")

        let p = try json(await call("play", ["query": "x"]))
        XCTAssertEqual(Set(p.keys), ["action", "alternates", "matched"])
        XCTAssertEqual(Set(try XCTUnwrap((p["alternates"] as? [[String: Any]])?.first).keys), ["title", "subtitle", "image_key"])
        XCTAssertEqual(Set(try XCTUnwrap(p["matched"] as? [String: Any]).keys), ["title", "subtitle", "image_key"])

        let b = try json(await call("browse_library"))
        XCTAssertEqual(Set(try XCTUnwrap((b["items"] as? [[String: Any]])?.first).keys),
                       ["title", "subtitle", "image_key", "item_key", "hint"])
    }

    func test_playPassesKindAndArtist() async throws {
        try await startHub()
        _ = try json(await call("play", ["query": "White Rabbit", "artist": "Jefferson Airplane",
                                         "kind": "track", "action": "queue_next"]))
        _ = try json(await call("play", ["query": "Kid A"]))
        let plays = fake.calls.filter { $0.method == .play }.map(\.args)
        XCTAssertEqual(plays, ["query=White Rabbit action=queue_next kind=track artist=Jefferson Airplane",
                               "query=Kid A action=play_now"])
    }

    func test_playBlankKindAndArtistAreAbsent() async throws {
        try await startHub()
        _ = try json(await call("play", ["query": "Kid A", "kind": "", "artist": ""]))
        _ = try json(await call("play", ["query": "Kid A", "kind": "album", "artist": "  "]))
        let plays = fake.calls.filter { $0.method == .play }.map(\.args)
        XCTAssertEqual(plays, ["query=Kid A action=play_now", "query=Kid A action=play_now kind=album artist=nil"])
    }

    func test_playRejectsUnknownKindBeforeTheHub() async throws {
        try await startHub()
        let bad = await call("play", ["query": "x", "kind": "playlist"])
        XCTAssertEqual(bad.isError, true)
        XCTAssertEqual(text(bad), "Invalid kind 'playlist'. Allowed: track, album, artist.")
        XCTAssertFalse(fake.calls.contains { $0.method == .play })
    }

    func test_playBrowseItemValidatesAndPlays() async throws {
        try await startHub()
        let bad = await call("play_browse_item", ["item_key": "k", "session_key": "s", "action": "nope"])
        XCTAssertEqual(bad.isError, true)
        XCTAssertEqual(text(bad), "Invalid action 'nope'. Allowed: play_now, queue_next, add_to_queue, start_radio.")
        let ok = try json(await call("play_browse_item", ["item_key": "k", "session_key": "s"]))
        XCTAssertEqual(ok as? [String: String], ["action": "Play Now"])
    }

    func test_libraryRebuildShape() async throws {
        try await startHub()
        let r = try json(await call("library_rebuild"))
        XCTAssertEqual(r as? [String: String], ["status": "started", "session_id": "r1"])
    }

    func test_moodNotFoundKeepsAvailableList() async throws {
        try await startHub()
        fake.setFailure(HubError(.notFound, "Mood 'x' not found. Available moods: calm"))
        let r = await call("apply_mood", ["name": "x"])
        XCTAssertEqual(r.isError, true)
        XCTAssertEqual(text(r), "Mood 'x' not found. Available moods: calm")
    }

    // MARK: routing

    func test_selectZoneChangesHubSelection() async throws {
        try await startHub()
        let r = try json(await call("select_zone", ["zone_id": "z2"]))
        XCTAssertEqual(r["ok"] as? Bool, true)
        XCTAssertTrue(fake.calls.contains(.init(method: .selectZone, args: "zone=z2")))
        // The MCP no longer writes config.json itself.
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("config.json").path))
    }

    func test_transportAndSettingsGoThroughHubWithExplicitZone() async throws {
        try await startHub()
        _ = await call("pause", ["zone_id": "z1"])
        _ = await call("resume")
        _ = await call("set_repeat", ["mode": "all", "zone_id": "z1"])
        _ = await call("set_volume", ["value": 30, "output_id": "o1"])
        _ = await call("adjust_volume", ["delta": -2])
        _ = await call("hqplayer_set_filter", ["value": "poly-sinc"])
        let calls = fake.calls
        XCTAssertTrue(calls.contains(.init(method: .transport, args: "command=pause zone=z1")))
        XCTAssertTrue(calls.contains(.init(method: .transport, args: "command=play zone=nil")))
        XCTAssertTrue(calls.contains(.init(method: .setRepeat, args: "mode=all zone=z1")))
        XCTAssertTrue(calls.contains(.init(method: .setVolume, args: "change=absolute(30) zone=nil output=o1")))
        XCTAssertTrue(calls.contains(.init(method: .setVolume, args: "change=delta(-2) zone=nil output=nil")))
        XCTAssertTrue(calls.contains(where: { $0.method == .hqSet }))
        let bad = await call("set_repeat", ["mode": "sideways"])
        XCTAssertEqual(text(bad), "Invalid mode 'sideways'. Allowed: off, one, all.")
    }

    func test_missingArgumentsReportedBeforeHubIsNeeded() async {
        // No hub.json at all: validation errors still win.
        let r = await call("seek")
        XCTAssertEqual(text(r), "Missing required argument: seconds")
    }

    // MARK: error text (fix round 1)

    private func failing(_ code: HubError.Code, _ message: String, tool: String, _ args: [String: Value] = [:]) async throws -> String {
        try await startHubIfNeeded()
        fake.setFailure(HubError(code, message))
        let r = await call(tool, args)
        XCTAssertEqual(r.isError, true)
        return text(r)
    }

    private func startHubIfNeeded() async throws { if server == nil { try await startHub() } }

    func test_awaitingPairingMessageReachesTheAgent() async throws {
        let msg = "waiting for the extension to be enabled in Roon (Settings → Extensions)"
        for tool in ["now_playing", "list_zones"] {
            let got = try await failing(.roonAwaitingPairing, msg, tool: tool)
            XCTAssertEqual(got, msg, tool)
        }
    }

    func test_upstreamErrorsCarryOnlyTheMCPPrefix() async throws {
        let cases: [(tool: String, args: [String: Value], hub: String, want: String)] = [
            ("search", ["query": "x"], "Search failed: boom", "Search failed: boom"),
            ("browse_library", [:], "browse failed: boom", "browse_library failed: boom"),
            ("play_browse_item", ["item_key": "k", "session_key": "s"], "play failed: boom", "play_browse_item failed: boom"),
            ("list_playlists", [:], "playlists failed: boom", "list_playlists failed: boom"),
            ("library_search", ["query": "x"], "library query failed: boom", "library_search failed: boom"),
            ("hqplayer_status", [:], "HQPlayer status failed: boom", "HQPlayer status failed: boom"),
            ("hqplayer_set_filter", ["value": "f"], "HQPlayer set filter failed: boom", "Set filter failed: boom"),
        ]
        for c in cases {
            let got = try await failing(.upstreamError, c.hub, tool: c.tool, c.args)
            XCTAssertEqual(got, c.want, c.tool)
        }
    }

    func test_hqplayerNotConfiguredAndUnknownProfileHaveNoPrefix() async throws {
        let a = try await failing(.badRequest, "HQPlayer isn't configured (~/.config/centipede/hqplayer.json)", tool: "hqplayer_status")
        XCTAssertEqual(a, "HQPlayer not configured. Set host in \(dir.appendingPathComponent("hqplayer.json").path).")
        let b = try await failing(.notFound, "Unknown HQPlayer profile 'x'. Available: (none)", tool: "hqplayer_apply_profile", ["name": "x"])
        XCTAssertEqual(b, "Unknown HQPlayer profile 'x'. Available: (none)")
    }

    func test_noOutputMessageRestored() async throws {
        for tool in ["set_volume", "adjust_volume", "mute"] {
            let args: [String: Value] = ["value": 1, "delta": 1, "muted": true]
            let got = try await failing(.notFound, "zone 'Den' has no outputs", tool: tool, args)
            XCTAssertEqual(got, "No output available. Specify output_id or select a zone.", tool)
        }
    }

    // MARK: lifecycle

    func test_notRunningIsErrorResultUnder3s() async throws {
        // No hub.json.
        let t0 = Date()
        let a = await call("now_playing")
        XCTAssertEqual(a.isError, true)
        XCTAssertTrue(text(a).contains("isn't running"), text(a))
        // hub.json pointing at a closed port.
        let s = socket(AF_INET, SOCK_STREAM, 0)
        var addr = sockaddr_in(); addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1"); addr.sin_port = 0
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &len) } }
        let closedPort = Int(UInt16(bigEndian: addr.sin_port))
        close(s)
        try writeHubJSON(port: closedPort)
        let b = await call("list_zones")
        XCTAssertEqual(b.isError, true)
        XCTAssertTrue(text(b).contains("isn't running"), text(b))
        XCTAssertLessThan(Date().timeIntervalSince(t0), 3)
    }

    func test_hubRestartOnNewPortRecovers() async throws {
        let first = try await startHub()
        let a = await call("list_zones")
        XCTAssertNotEqual(a.isError, true, text(a))
        server.stop(); server = nil
        // Restart on another port; hub.json rewritten.
        var second = first
        for _ in 0..<5 where second == first {
            try await startHub()
            second = try XCTUnwrap(Int(String(try readPort())))
            if second == first { server.stop(); server = nil }
        }
        XCTAssertNotEqual(first, second)
        let b = await call("list_zones")
        XCTAssertNotEqual(b.isError, true, text(b))
    }

    private func readPort() throws -> Int {
        struct H: Decodable { let url: String }
        let h = try JSONDecoder().decode(H.self, from: Data(contentsOf: dir.appendingPathComponent("hub.json")))
        return URL(string: h.url)?.port ?? 0
    }
}
