import Foundation
import XCTest
@testable import CentipedeCLICommands
@testable import CentipedeHub
@testable import CentipedeHubClient

/// Runs `centipede` commands in-process against a real `HubServer` over
/// `FakeHub`, on an ephemeral loopback port (never 47731) with a temp config
/// dir. stdout/stderr are captured through `CLIRuntime`'s sinks.
final class HubCommandTests: XCTestCase {
    private let token = String(repeating: "ab", count: 32)
    private var fake: FakeHub!
    private var server: HubServer!
    private var dir: URL!
    private var out = ""
    private var err = ""

    override func setUp() async throws {
        fake = FakeHub()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        out = ""; err = ""
        CLIRuntime.configDir = dir
        CLIRuntime.writeStdout = { [unowned self] in out += $0 }
        CLIRuntime.writeStderr = { [unowned self] in err += $0 }
        CLIRuntime.rebuildPollInterval = .milliseconds(5)
    }

    override func tearDown() async throws {
        server?.stop(); server = nil
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    private func startHub() async throws {
        let fake = fake!
        server = HubServer(api: fake, subscribe: { fake.subscribe() }, snapshot: { [] }, token: token)
        let port = try await server.start(preferredPort: 0)
        XCTAssertNotEqual(port, HubBootstrap.defaultPort)
        let json = "{\"url\":\"http://127.0.0.1:\(port)\",\"token\":\"\(token)\"}"
        try json.write(to: dir.appendingPathComponent("hub.json"), atomically: true, encoding: .utf8)
    }

    private func run(_ args: [String]) async -> Int32 { await CentipedeCLIEntry.run(arguments: args) }

    private func expected<T: Encodable>(_ v: T) throws -> String {
        String(decoding: try HubJSON.encoder.encode(v), as: UTF8.self) + "\n"
    }

    // MARK: endpoint JSON on stdout

    func test_queueShowPrintsEndpointJSON() async throws {
        try await startHub()
        let code = await run(["queue", "show", "--zone-id", "z1", "--limit", "7"])
        XCTAssertEqual(code, 0, err)
        XCTAssertEqual(out, try expected(QueueList(items: [])))
        XCTAssertTrue(fake.calls.contains(.init(method: .queue, args: "zone=z1 limit=7")))
    }

    func test_nowPlayingPrintsEndpointJSON() async throws {
        try await startHub()
        let code = await run(["now-playing"])
        XCTAssertEqual(code, 0, err)
        let np = NowPlaying(zone: "Den", track: "t", artist: "a", album: "b", positionSec: 1, lengthSec: 2, state: "playing")
        XCTAssertEqual(out, try expected(np))
        XCTAssertEqual(err, "")
    }

    func test_nowPlayingPretty() async throws {
        try await startHub()
        let code = await run(["now-playing", "--pretty"])
        XCTAssertEqual(code, 0, err)
        XCTAssertEqual(out, "Zone: Den [playing]\nTrack:  t\nArtist: a\nAlbum:  b\nTime:   0:01 / 0:02\n")
    }

    func test_zoneListPrintsEndpointJSON() async throws {
        try await startHub()
        let code = await run(["zone", "list"])
        XCTAssertEqual(code, 0, err)
        XCTAssertEqual(out, try expected([FakeHub.zone]))
    }

    func test_zoneListPretty() async throws {
        try await startHub()
        let code = await run(["zone", "list", "--pretty"])
        XCTAssertEqual(code, 0, err)
        XCTAssertEqual(out, "playing   Den  [z1]\n    outputs: o1\n")
    }

    func test_searchPrintsEndpointJSON() async throws {
        try await startHub()
        let code = await run(["search", "boards of canada", "--limit", "3"])
        XCTAssertEqual(code, 0, err)
        XCTAssertEqual(out, try expected(SearchResult(topLevel: [], artists: [], albums: [], tracks: [])))
        XCTAssertTrue(fake.calls.contains(.init(method: .search, args: "q=boards of canada limit=3")))
    }

    func test_historyRecentPrintsEndpointJSON() async throws {
        try await startHub()
        let code = await run(["history", "recent", "--window", "7d"])
        XCTAssertEqual(code, 0, err)
        XCTAssertEqual(out, try expected(HistoryEvents(events: [])))
        XCTAssertTrue(fake.calls.contains(.init(method: .historyRecent, args: "window=7d limit=100")))
    }

    func test_libraryStatsPrintsEndpointJSON() async throws {
        try await startHub()
        let code = await run(["library", "stats"])
        XCTAssertEqual(code, 0, err)
        XCTAssertEqual(out, try expected(LibraryStats(artistCount: 0, albumCount: 0, trackCount: 0, dbBytes: 0, lastWalkAtIso: nil)))
        XCTAssertTrue(out.contains("\"last_walk_at_iso\":null"))
    }

    func test_playBrowsePrintsActionAndMapsArguments() async throws {
        try await startHub()
        let code = await run(["queue", "play-browse", "ik", "sk", "--action", "queue_next"])
        XCTAssertEqual(code, 0, err)
        XCTAssertEqual(out, "{\"action\":\"Play Now\"}\n")
        XCTAssertTrue(fake.calls.contains(.init(method: .play, args: "query=nil action=queue_next")))
    }

    // MARK: writes print nothing

    func test_writeCommandsPrintNothing() async throws {
        try await startHub()
        for args in [["pause"], ["next", "--zone-id", "z1"], ["seek", "30"], ["volume", "+5"], ["mute"],
                     ["repeat", "all"], ["shuffle", "on"], ["zone", "select", "z1"], ["hqplayer", "play"]] {
            out = ""; err = ""
            let code = await run(args)
            XCTAssertEqual(code, 0, "\(args): \(err)")
            XCTAssertEqual(out, "", "\(args)")
            XCTAssertEqual(err, "", "\(args)")
        }
        XCTAssertTrue(fake.calls.contains(.init(method: .transport, args: "command=pause zone=nil")))
        XCTAssertTrue(fake.calls.contains(.init(method: .selectZone, args: "zone=z1")))
        XCTAssertTrue(fake.calls.contains(.init(method: .seek, args: "seconds=30 zone=nil")))
    }

    // MARK: errors

    func test_roonAwayExit1() async throws {
        try await startHub()
        fake.setFailure(HubError(.roonAway, "Roon Core is away (not on your home network)"))
        let code = await run(["now-playing"])
        XCTAssertEqual(code, 1)
        XCTAssertEqual(out, "")
        XCTAssertEqual(err, "centipede: Roon Core is away (not on your home network)\n")
    }

    func test_awaitingPairingMessageReachesTheUser() async throws {
        try await startHub()
        let msg = "waiting for the extension to be enabled in Roon (Settings → Extensions)"
        fake.setFailure(HubError(.roonAwaitingPairing, msg))
        for args in [["zone", "list"], ["now-playing"]] {
            err = ""
            let code = await run(args)
            XCTAssertEqual(code, 1)
            XCTAssertEqual(err, "centipede: \(msg)\n", "\(args)")
        }
    }

    func test_noHubJsonExits69() async {
        let code = await run(["zone", "list"])
        XCTAssertEqual(code, 69)
        XCTAssertEqual(err, "centipede: Centipede isn't running (start the app)\n")
        XCTAssertEqual(out, "")
    }

    func test_badArgumentsFailWithoutTheHub() async {
        let code = await run(["repeat", "sideways"])
        XCTAssertEqual(code, 1)
        XCTAssertTrue(err.contains("Invalid mode 'sideways'"), err)
    }

    // MARK: library rebuild

    func test_libraryRebuildPollsAndPrintsFinalStatus() async throws {
        try await startHub()
        fake.setRebuildStatuses([
            LibraryRebuildStatus(status: .running, sessionId: "r1", artists: 1, albums: 2, tracks: 3),
            LibraryRebuildStatus(status: .running, sessionId: "r1", artists: 4, albums: 5, tracks: 6),
            LibraryRebuildStatus(status: .idle, sessionId: "r1", artists: 7, albums: 8, tracks: 9),
        ])
        let code = await run(["library", "rebuild"])
        XCTAssertEqual(code, 0, err)
        XCTAssertEqual(out, try expected(LibraryRebuildStatus(status: .idle, sessionId: "r1", artists: 7, albums: 8, tracks: 9)))
        XCTAssertEqual(err, "[walk] artists=1 albums=2 tracks=3\n[walk] artists=4 albums=5 tracks=6\n")
        XCTAssertEqual(fake.calls.filter { $0.method == .libraryRebuild }.count, 1)
    }

    func test_libraryRebuildFailureExits1() async throws {
        try await startHub()
        fake.setRebuildStatuses([LibraryRebuildStatus(status: .failed, sessionId: "r1", artists: 0, albums: 0, tracks: 0, error: "boom")])
        let code = await run(["library", "rebuild"])
        XCTAssertEqual(code, 1)
        XCTAssertTrue(out.contains("\"status\":\"failed\""), out)
        XCTAssertEqual(err, "centipede: library rebuild failed: boom\n")
    }

    func test_libraryRebuildCancelledIsAFailure() async throws {
        try await startHub()
        fake.setRebuildStatuses([
            LibraryRebuildStatus(status: .running, sessionId: "r1", artists: 1, albums: 1, tracks: 1),
            LibraryRebuildStatus(status: .idle, sessionId: "r1", artists: 1, albums: 1, tracks: 1, error: "cancelled"),
        ])
        let code = await run(["library", "rebuild"])
        XCTAssertEqual(code, 1)
        XCTAssertTrue(err.hasSuffix("centipede: library rebuild failed: cancelled\n"), err)
    }

    // MARK: listens

    private func configureListenBrainz() throws {
        try #"{"username":"u"}"#.write(to: dir.appendingPathComponent("listenbrainz.json"), atomically: true, encoding: .utf8)
    }

    func test_listensTopDefaults() async throws {
        try await startHub()
        let code = await run(["listens", "top", "--type", "artists"])
        XCTAssertEqual(code, 0, err)
        XCTAssertEqual(fake.calls.last, .init(method: .listensTop, args: "type=artists period=month limit=50 source=nil"))
        XCTAssertEqual(out, try expected(ListensTop(source: .listenbrainz, type: .artists, period: .month, items: .artists([]))))
    }

    func test_listensTopAllOptions() async throws {
        try await startHub()
        let code = await run(["listens", "top", "--type", "tracks", "--period", "half_year", "--limit", "5", "--source", "lastfm"])
        XCTAssertEqual(code, 0, err)
        XCTAssertEqual(fake.calls.last, .init(method: .listensTop, args: "type=tracks period=half_year limit=5 source=lastfm"))
    }

    func test_listensRecentSourceAndLimit() async throws {
        try await startHub()
        let code = await run(["listens", "recent", "--source", "lastfm", "--limit", "500"])
        XCTAssertEqual(code, 0, err)
        XCTAssertEqual(fake.calls.last, .init(method: .listensRecent, args: "limit=200 source=lastfm"))
    }

    func test_listensLovedAndNow() async throws {
        try await startHub()
        var code = await run(["listens", "loved", "--limit", "0"])
        XCTAssertEqual(code, 0, err)
        XCTAssertEqual(fake.calls.last, .init(method: .listensLoved, args: "limit=1 source=nil"))
        out = ""
        code = await run(["listens", "now"])
        XCTAssertEqual(code, 0, err)
        XCTAssertEqual(fake.calls.last, .init(method: .listensNow, args: "source=nil"))
        XCTAssertEqual(out, #"{"item":null,"source":"listenbrainz"}"# + "\n")
    }

    func test_listensBadPeriod() async throws {
        let code = await run(["listens", "top", "--type", "artists", "--period", "fortnight"])
        XCTAssertNotEqual(code, 0)
        XCTAssertTrue(err.contains("fortnight"), err)
        XCTAssertTrue(err.contains("half_year"), err)
    }

    func test_listensTypeRequired() async throws {
        let code = await run(["listens", "top"])
        XCTAssertNotEqual(code, 0)
        XCTAssertTrue(err.contains("--type"), err)
    }

    func test_listensHiddenWhenUnconfigured() async throws {
        XCTAssertFalse(Listens.configuration.shouldDisplay)
        _ = await run(["--help"])
        XCTAssertFalse((out + err).contains("listens"), out + err)
    }

    func test_listensShownWhenConfigured() async throws {
        try configureListenBrainz()
        XCTAssertTrue(Listens.configuration.shouldDisplay)
        _ = await run(["--help"])
        XCTAssertTrue((out + err).contains("listens"), out + err)
    }

    func test_lastfmCommandGone() async throws {
        let code = await run(["lastfm", "--kind", "artists"])
        XCTAssertNotEqual(code, 0)
    }
}
