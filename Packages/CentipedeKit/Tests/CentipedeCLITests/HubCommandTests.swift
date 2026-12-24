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
        CLIRuntime.isInteractive = { false }
        CLIRuntime.readLine = { nil }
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

    func test_playPassesKindAndArtist() async throws {
        try await startHub()
        let code = await run(["play", "White Rabbit", "--artist", "Jefferson Airplane", "--kind", "track",
                              "--action", "queue_next"])
        XCTAssertEqual(code, 0, err)
        XCTAssertTrue(fake.calls.contains(.init(method: .play,
            args: "query=White Rabbit action=queue_next kind=track artist=Jefferson Airplane")), "\(fake.calls)")
    }

    func test_playWithoutKindSendsNone() async throws {
        try await startHub()
        let code = await run(["play", "Kid A"])
        XCTAssertEqual(code, 0, err)
        XCTAssertTrue(fake.calls.contains(.init(method: .play, args: "query=Kid A action=play_now")), "\(fake.calls)")
    }

    func test_playArtistWithoutKindFailsValidation() async throws {
        try await startHub()
        let code = await run(["play", "White Rabbit", "--artist", "Jefferson Airplane"])
        XCTAssertNotEqual(code, 0)
        XCTAssertTrue(err.contains("--artist needs --kind track, album or artist"), err)
        XCTAssertFalse(fake.calls.contains { $0.method == .play })
    }

    func test_playBlankArtistWithoutKindIsNone() async throws {
        try await startHub()
        let code = await run(["play", "Kid A", "--artist", " "])
        XCTAssertEqual(code, 0, err)
        XCTAssertTrue(fake.calls.contains(.init(method: .play, args: "query=Kid A action=play_now")), "\(fake.calls)")
    }

    func test_playRejectsUnknownKind() async throws {
        try await startHub()
        let code = await run(["play", "Kid A", "--kind", "playlist"])
        XCTAssertNotEqual(code, 0)
        XCTAssertFalse(fake.calls.contains { $0.method == .play })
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

    // MARK: ask

    /// The ask command's own wording uses curly apostrophes, like the
    /// lines it prints.
    func test_askHelpUsesCurlyApostrophes() {
        let help = AskCmd.helpMessage(columns: 1000)
        XCTAssertTrue(help.contains("ChatGPT’s reply"), help)
        XCTAssertTrue(help.contains("the app isn’t running"), help)
        let straight = try! NSRegularExpression(pattern: "[A-Za-z]'[A-Za-z]")  // swiftlint:disable:this force_try
        XCTAssertEqual(straight.numberOfMatches(in: help, range: NSRange(help.startIndex..., in: help)), 0, help)
    }

    private let ranLine = "Play “Burning Song” by Kali Malone"
    private var held: AskResult {
        held(canQueue: true)
    }
    private func held(canQueue: Bool) -> AskResult {
        let line = "Play “Burning Song” by Kali Malone now, replacing what's playing"
        return AskResult(status: .needsConfirmation, message: "Burning Song it is.",
                         actions: [AskAction(state: .pending, line: line)],
                         pending: AskPending(id: "p1", lines: [line], canQueue: canQueue, expiresInSec: 120, hasPlay: true))
    }
    private var ran: AskResult { AskResult(status: .done, actions: [AskAction(state: .ran, line: ranLine)]) }
    private func confirmCalls() -> [String] { fake.calls.filter { $0.method == .askConfirm }.map(\.args) }

    func test_askDonePrintsReplyAndActions() async throws {
        try await startHub()
        fake.askResult = AskResult(status: .done, message: "Burning Song it is.", actions: [
            AskAction(state: .ran, line: ranLine),
            AskAction(state: .failed, line: "Add “X” to the end of the queue", detail: "No results for query 'X'."),
        ])
        let code = await run(["ask", "play", "kali", "malone", "--zone-id", "z1"])
        XCTAssertEqual(code, 0, err)
        XCTAssertEqual(out, "Burning Song it is.\n✓ \(ranLine)\n✗ Add “X” to the end of the queue: No results for query 'X'.\n")
        XCTAssertTrue(fake.calls.contains(.init(method: .ask, args: "text=play kali malone zone=z1")))
    }

    /// centipede-0h7: the CLI prints `line`, whatever `lead` and `subject` say.
    func test_askLinesIgnoreLeadAndSubject() async throws {
        try await startHub()
        fake.askResult = AskResult(status: .done, message: "Two queued.", actions: [
            AskAction(state: .ran, line: "Add “A” by B to the end of the queue",
                      lead: "Added to the end of the queue", subject: "“A” by B"),
            AskAction(state: .ran, line: "Add “C” by D to the end of the queue",
                      lead: "Added to the end of the queue", subject: "“C” by D"),
            AskAction(state: .failed, line: "Add “X” to the end of the queue", detail: "No results for query 'X'.",
                      lead: "Not found", subject: "“X”"),
        ])
        let code = await run(["ask", "queue", "two", "--zone-id", "z1"])
        XCTAssertEqual(code, 0, err)
        XCTAssertEqual(out, """
            Two queued.
            ✓ Add “A” by B to the end of the queue
            ✓ Add “C” by D to the end of the queue
            ✗ Add “X” to the end of the queue: No results for query 'X'.

            """)
    }

    /// centipede-62j: a pick that may still land has its own marker, and
    /// isn't a failure: a stop that leaves only such a pick exits 0.
    func test_askUnsurePickHasItsOwnMarker() async throws {
        try await startHub()
        fake.askResult = AskResult(status: .done, message: AskWording.stopped, actions: [
            AskAction(state: .unsure, line: "Add “A” to the end of the queue", detail: AskWording.stoppedInFlight),
        ])
        let code = await run(["ask", "x"])
        XCTAssertEqual(code, 0, err)
        XCTAssertEqual(out, "\(AskWording.stopped)\n? Add “A” to the end of the queue: \(AskWording.stoppedInFlight)\n")
    }

    func test_askExitCodeCountsUnsureAsNotFailed() {
        func done(_ states: [AskActionState]) -> AskResult {
            AskResult(status: .done, actions: states.map { AskAction(state: $0, line: "l") })
        }
        XCTAssertEqual(AskCmd.exitCode(for: done([.unsure])), 0, "unsure alone")
        XCTAssertEqual(AskCmd.exitCode(for: done([.unsure, .dropped])), 0)
        XCTAssertEqual(AskCmd.exitCode(for: done([.failed, .unsure])), 1, "a real failure beside an unsure pick")
        XCTAssertEqual(AskCmd.exitCode(for: done([.unsure, .failed, .dropped])), 1)
        XCTAssertEqual(AskCmd.exitCode(for: done([.failed])), 1, "a real failure keeps its code")
        XCTAssertEqual(AskCmd.exitCode(for: done([.failed, .dropped])), 1)
        XCTAssertEqual(AskCmd.exitCode(for: done([.ran, .failed])), 0)
    }

    func test_askNothingPickedSaysNoPick() async throws {
        try await startHub()
        fake.askResult = AskResult(status: .done)
        let code = await run(["ask", "something"])
        XCTAssertEqual(code, 0, err)
        XCTAssertEqual(out, "Nothing to play for that.\n")
    }

    func test_askJSON() async throws {
        try await startHub()
        fake.askResult = ran
        let code = await run(["ask", "x", "--json"])
        XCTAssertEqual(code, 0, err)
        XCTAssertEqual(out, try expected(ran))
    }

    func test_askFailedExitCodes() async throws {
        try await startHub()
        let cases: [(AskErrorCode, Int32)] = [(.notSignedIn, 78), (.planUnavailable, 78), (.notEligible, 78),
                                               (.unsupported, 78), (.planLimit, 75), (.network, 75), (.timeout, 75), (.model, 1)]
        for (c, exit) in cases {
            out = ""; err = ""
            fake.askResult = .failed(c)
            let code = await run(["ask", "x"])
            XCTAssertEqual(code, exit, c.rawValue)
            XCTAssertEqual(err, "centipede: \(AskWording.text(for: c))\n", c.rawValue)
        }
    }

    func test_askBusyExits75() async throws {
        try await startHub()
        fake.askResult = .busy
        let code = await run(["ask", "x"])
        XCTAssertEqual(code, 75)
        XCTAssertEqual(err, "centipede: \(AskWording.busy)\n")
    }

    func test_failedPrintsStepsBeforeError() async throws {
        try await startHub()
        fake.askResult = AskResult(status: .failed, actions: [AskAction(state: .ran, line: ranLine)], error: .timeout)
        let code = await run(["ask", "x"])
        XCTAssertEqual(code, 75)
        XCTAssertEqual(out, "✓ \(ranLine)\n")
    }

    func test_heldWithoutTTYExits2() async throws {
        try await startHub()
        fake.askResult = held
        let code = await run(["ask", "x"])
        XCTAssertEqual(code, 2)
        XCTAssertTrue(out.contains("• Play “Burning Song”"), out)
        XCTAssertEqual(err, "centipede: Not run. Pass --yes to play it, or --queue to queue it instead.\n")
        XCTAssertEqual(confirmCalls(), [])
    }

    func test_yesConfirmsRun() async throws {
        try await startHub()
        fake.askResult = held
        fake.confirmResult = ran
        let code = await run(["ask", "x", "--yes"])
        XCTAssertEqual(code, 0, err)
        XCTAssertEqual(confirmCalls(), ["id=p1 choice=run"])
        XCTAssertTrue(out.hasSuffix("✓ \(ranLine)\n"), out)
    }

    func test_queueConfirmsQueue() async throws {
        try await startHub()
        fake.askResult = held
        fake.confirmResult = ran
        let code = await run(["ask", "x", "--queue"])
        XCTAssertEqual(code, 0, err)
        XCTAssertEqual(confirmCalls(), ["id=p1 choice=queue"])
    }

    func test_queueWhenPlanCantQueue() async throws {
        try await startHub()
        fake.askResult = held(canQueue: false)
        let code = await run(["ask", "x", "--queue"])
        XCTAssertEqual(code, 2)
        XCTAssertEqual(confirmCalls(), [])
        XCTAssertEqual(err, "centipede: This plan can’t be queued instead.\n")
    }

    func test_yesAndQueueTogetherIsUsageError() async throws {
        try await startHub()
        let code = await run(["ask", "x", "--yes", "--queue"])
        XCTAssertEqual(code, 64)
        XCTAssertFalse(fake.calls.contains { $0.method == .ask })
    }

    func test_emptyTextIsUsageError() async throws {
        try await startHub()
        let code = await run(["ask", "  "])
        XCTAssertEqual(code, 64)
        XCTAssertFalse(fake.calls.contains { $0.method == .ask })
    }

    private func prompt(_ answer: String?, canQueue: Bool = true) async throws -> Int32 {
        try await startHub()
        fake.askResult = held(canQueue: canQueue)
        fake.confirmResult = ran
        CLIRuntime.isInteractive = { true }
        CLIRuntime.readLine = { answer }
        return await run(["ask", "x"])
    }

    func test_ttyPromptYes() async throws {
        let code = try await prompt(" Y ")
        XCTAssertEqual(code, 0, err)
        XCTAssertTrue(out.contains("Play now? [y/N/q = queue instead] "), out)
        XCTAssertEqual(confirmCalls(), ["id=p1 choice=run"])
    }

    func test_ttyPromptQ() async throws {
        let code = try await prompt("q")
        XCTAssertEqual(code, 0, err)
        XCTAssertEqual(confirmCalls(), ["id=p1 choice=queue"])
    }

    func test_ttyPromptDefaultCancels() async throws {
        let code = try await prompt("")
        XCTAssertEqual(code, 2)
        XCTAssertEqual(confirmCalls(), ["id=p1 choice=cancel"])
    }

    func test_promptEOFCancels() async throws {
        let code = try await prompt(nil)
        XCTAssertEqual(code, 2)
        XCTAssertEqual(confirmCalls(), ["id=p1 choice=cancel"])
    }

    func test_ttyPromptWithoutQueue() async throws {
        let code = try await prompt("q", canQueue: false)
        XCTAssertEqual(code, 2)
        XCTAssertTrue(out.contains("Play now? [y/N] "), out)
        XCTAssertEqual(confirmCalls(), ["id=p1 choice=cancel"])
    }

    func test_confirmResultUsesSameExitCodes() async throws {
        try await startHub()
        fake.askResult = held
        fake.confirmResult = .failed(.timeout)
        let code = await run(["ask", "x", "--yes"])
        XCTAssertEqual(code, 75)
    }

    func test_expiredPlanExits2() async throws {
        try await startHub()
        fake.askResult = held
        fake.confirmFailure = .planGone
        let code = await run(["ask", "x", "--yes"])
        XCTAssertEqual(code, 2)
        XCTAssertEqual(err, "centipede: That plan expired or was replaced.\n")
    }

    /// A real failure beside a pick that may still land: the message the
    /// hub sends ("Done 0 of 2.") and still exit 1 (centipede-2yy).
    func test_yesWithAFailureAndAnUnsurePickExits1() async throws {
        try await startHub()
        fake.askResult = held
        let actions = [AskAction(state: .failed, line: ranLine, detail: "nope"),
                       AskAction(state: .unsure, line: "Add “X”", detail: AskWording.stoppedInFlight)]
        XCTAssertTrue(actions.noneRan, "a real failure: `noneRan` keeps its meaning")
        fake.confirmResult = AskResult(status: .done, message: AskWording.done(0, of: 2), actions: actions)
        let code = await run(["ask", "x", "--yes"])
        XCTAssertEqual(code, 1)
        XCTAssertTrue(out.contains("Done 0 of 2.\n"), out)
        XCTAssertFalse(out.contains(AskWording.noneRan), out)
    }

    func test_yesWhereNothingRanExits1() async throws {
        try await startHub()
        fake.askResult = held
        fake.confirmResult = AskResult(status: .done, message: AskWording.noneRan,
                                       actions: [AskAction(state: .failed, line: ranLine, detail: "nope")])
        let code = await run(["ask", "x", "--yes"])
        XCTAssertEqual(code, 1)
    }
}
