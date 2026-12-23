import Foundation
import Darwin
import XCTest
@testable import CentipedeHub
@testable import CentipedeHubClient

/// `HubClient` against a real `HubServer` over `FakeHub`, on ephemeral
/// loopback ports (never 47731) and temp config dirs.
final class RoundTripTests: XCTestCase {
    private let token = String(repeating: "cd", count: 32)
    private var fake: FakeHub!
    private var server: HubServer!
    private var port = 0
    private var dir: URL!

    override func setUp() async throws {
        fake = FakeHub()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("hubclient-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        server?.stop(); server = nil
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    private func startServer() async throws {
        let fake = fake!
        server = HubServer(api: fake, subscribe: { fake.subscribe() }, snapshot: { [] }, token: token)
        port = try await server.start(preferredPort: 0)
        XCTAssertNotEqual(port, HubBootstrap.defaultPort)
    }

    private func client() -> HubClient { HubClient(url: URL(string: "http://127.0.0.1:\(port)")!, token: token) }

    func test_roundTripEveryMethod() async throws {
        try await startServer()
        let c = client()
        let key = "a/b c?d"

        let h = try await c.health(); XCTAssertEqual(h, FakeHub.health)
        let z = try await c.zones(); XCTAssertEqual(z, [FakeHub.zone])
        _ = try await c.nowPlaying(zone: "z1")
        _ = try await c.queue(zone: nil, limit: 7)
        try await c.selectZone("z1")
        try await c.group(outputs: ["o1", "o2"])
        try await c.ungroup(outputs: ["o1"])
        try await c.transfer(from: "a", to: "b")
        try await c.transport(.pause, zone: "z1")
        try await c.seek(seconds: 42, zone: nil)
        try await c.setVolume(.delta(-3), zone: "z1", output: "o1")
        try await c.setVolume(.absolute(30), zone: nil, output: nil)
        try await c.setMute(true, zone: nil, output: "o1")
        try await c.setRepeat(.all, zone: nil)
        try await c.setShuffle(true, zone: nil)
        try await c.setAutoRadio(false, zone: nil)
        try await c.playFromQueue(id: 9, zone: nil)
        _ = try await c.search("boards & canada", limit: 3)
        _ = try await c.browse(BrowseRequest(hierarchy: "albums"))
        _ = try await c.play(PlayRequest(query: "x", action: .addToQueue))
        _ = try await c.playlists(limit: 5)
        let img = try await c.image(key: key, width: 64, height: 64, format: .png)
        XCTAssertEqual(img, Data([0xFF, 0xD8, 0xFF]))
        _ = try await c.librarySearch(query: "q", types: ["artists", "albums"], limit: 4)
        _ = try await c.libraryArtist(name: "n")
        _ = try await c.libraryAlbum(title: "t", artist: "a")
        _ = try await c.libraryAlbumTracks(title: "t", artist: nil, imageKey: nil)
        _ = try await c.libraryRandom(limit: 2)
        _ = try await c.libraryStats()
        let rb = try await c.libraryRebuild(); XCTAssertEqual(rb.sessionId, "r1")
        _ = try await c.libraryRebuildStatus()
        _ = try await c.historyRecent(window: "1d", zone: nil, limit: 6)
        _ = try await c.historyToday()
        _ = try await c.historyArtist("a", limit: 1)
        _ = try await c.historyAlbum("b", limit: 1)
        _ = try await c.historyLast(track: "t", album: nil)
        let m = try await c.mood(name: "evening/../x"); XCTAssertEqual(m.prompt, "p")
        _ = try await c.listensTop(type: .artists, period: .week, limit: 5, source: .lastfm)
        _ = try await c.listensRecent(limit: 4, source: nil)
        _ = try await c.listensLoved(limit: 3, source: .listenbrainz)
        _ = try await c.listensNow(source: nil)
        _ = try await c.hqStatus()
        _ = try await c.hqInfo()
        _ = try await c.hqProfiles()
        _ = try await c.hqList(.rates)
        try await c.hqApplyProfile("p")
        try await c.hqSet(.volume(-12.5))
        try await c.hqSet(.rate(44100))
        try await c.hqSet(.filter("poly-sinc"))
        try await c.hqTransport(.pause)
        try await c.hqSeek(10)
        let asked = try await c.ask(AskRequest(text: "play x", zone: "z1")); XCTAssertEqual(asked, fake.askResult)
        let confirmed = try await c.askConfirm(AskConfirmRequest(id: "p1", choice: .queue)); XCTAssertEqual(confirmed, fake.askResult)

        let calls = fake.calls
        XCTAssertEqual(Set(calls.map(\.method)), Set(HubAPIMethod.allCases), "every HubAPI method reached the hub")
        func args(_ m: HubAPIMethod) -> [String] { calls.filter { $0.method == m }.map(\.args) }
        XCTAssertEqual(args(.ask), ["text=play x zone=z1"])
        XCTAssertEqual(args(.askConfirm), ["id=p1 choice=queue"])
        XCTAssertEqual(args(.queue), ["zone=nil limit=7"])
        XCTAssertEqual(args(.nowPlaying), ["zone=z1"])
        XCTAssertEqual(args(.group), ["outputs=[\"o1\", \"o2\"]"])
        XCTAssertEqual(args(.transport), ["command=pause zone=z1"])
        XCTAssertEqual(args(.seek), ["seconds=42 zone=nil"])
        XCTAssertEqual(args(.setVolume), ["change=delta(-3) zone=z1 output=o1", "change=absolute(30) zone=nil output=nil"])
        XCTAssertEqual(args(.search), ["q=boards & canada limit=3"])
        XCTAssertEqual(args(.image), ["key=\(key) w=64 h=64 format=png"])
        XCTAssertEqual(args(.librarySearch), ["q=q types=[\"artists\", \"albums\"] limit=4"])
        XCTAssertEqual(args(.mood), ["name=evening/../x"])
        XCTAssertEqual(args(.hqList), ["kind=rates"])
        XCTAssertEqual(args(.listensTop), ["type=artists period=week limit=5 source=lastfm"])
        XCTAssertEqual(args(.listensRecent), ["limit=4 source=nil"])
        XCTAssertEqual(args(.listensLoved), ["limit=3 source=listenbrainz"])
        XCTAssertEqual(args(.listensNow), ["source=nil"])
        XCTAssertEqual(args(.hqSet).count, 3)
        XCTAssertEqual(args(.hqTransport), ["command=pause"])
    }

    func test_refusedIsNotRunning() async throws {
        // Bind then close an ephemeral port so nothing listens on it.
        try await startServer()
        let dead = port
        // shutdown(), not stop(): the port must be closed before the connect.
        await server.shutdown(); server = nil
        let c = HubClient(url: URL(string: "http://127.0.0.1:\(dead)")!, token: token)
        do { _ = try await c.zones(); XCTFail("expected throw") } catch {
            XCTAssertEqual(error as? HubClientError, .notRunning)
        }
    }

    func test_unavailableClientThrowsNotRunningWithoutConnecting() async throws {
        let t0 = Date()
        do { _ = try await HubClient.unavailable.zones(); XCTFail("expected throw") } catch {
            XCTAssertEqual(error as? HubClientError, .notRunning)
        }
        do { try await HubClient.unavailable.selectZone("z"); XCTFail("expected throw") } catch {
            XCTAssertEqual(error as? HubClientError, .notRunning)
        }
        XCTAssertLessThan(Date().timeIntervalSince(t0), 0.5)
    }

    /// Loopback-only: a listener with a full accept queue refuses (macOS sends
    /// RST) or drops (SYN ignored) further connects. Either way the client must
    /// report notRunning within its connect timeout. On macOS the RST path is
    /// what happens, so this does not exercise the poll-timeout branch itself.
    func test_unreachableWithinConnectTimeout() async throws {
        let lfd = socket(AF_INET, SOCK_STREAM, 0)
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(lfd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        XCTAssertEqual(bound, 0)
        XCTAssertEqual(listen(lfd, 0), 0)
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = getsockname(lfd, $0, &len) } }
        let p = Int(UInt16(bigEndian: addr.sin_port))

        // Fill the queue with non-blocking connects that are never accepted.
        var fillers: [Int32] = []
        var saturated = false
        for _ in 0..<300 {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
            fillers.append(fd)
            var a = addr
            let rc = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            if rc != 0 && errno == EINPROGRESS {
                var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                let ready = poll(&pfd, 1, 100)
                var err: Int32 = 0
                var l = socklen_t(MemoryLayout<Int32>.size)
                getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &l)
                if ready == 0 || err != 0 { saturated = true; break }
            }
        }
        defer { fillers.forEach { close($0) }; close(lfd) }
        try XCTSkipUnless(saturated, "could not saturate the accept queue on this system")

        let c = HubClient(url: URL(string: "http://127.0.0.1:\(p)")!, token: token, connectTimeout: .milliseconds(300))
        let start = Date()
        do { _ = try await c.health(); XCTFail("expected throw") } catch {
            // A full accept queue gives two kernel outcomes. Usually the SYN is
            // refused or dropped, so the probe fails: notRunning. Sometimes the
            // kernel completes the client side of the handshake (the probe
            // connects) and then resets the connection when the request is
            // written. That is indistinguishable from a connection dropped
            // mid-request, which the client deliberately reports as "connection
            // to Centipede lost" (a write may have taken effect). Both must be
            // prompt; neither may hang.
            let lost = HubClientError.hub(HubError(.upstreamError, "connection to Centipede lost"))
            let got = error as? HubClientError
            XCTAssertTrue(got == .notRunning || got == lost, "unexpected error: \(error)")
        }
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 1.0)
    }

    func test_missingConfigNotRunning() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        XCTAssertThrowsError(try HubClient.fromConfig(dir)) { XCTAssertEqual($0 as? HubClientError, .notRunning) }
        try Data("not json".utf8).write(to: dir.appendingPathComponent("hub.json"))
        XCTAssertThrowsError(try HubClient.fromConfig(dir)) { XCTAssertEqual($0 as? HubClientError, .notRunning) }
        // The token must never leave the machine: non-loopback hosts are refused.
        for url in ["http://example.com:47731", "http://10.0.0.5:47731", "https://evil.test"] {
            try Data(#"{"url":"\#(url)","token":"t"}"#.utf8).write(to: dir.appendingPathComponent("hub.json"))
            XCTAssertThrowsError(try HubClient.fromConfig(dir), url) { XCTAssertEqual($0 as? HubClientError, .notRunning) }
        }
        for url in ["http://127.0.0.1:1", "http://localhost:1", "http://[::1]:1"] {
            try Data(#"{"url":"\#(url)","token":"t"}"#.utf8).write(to: dir.appendingPathComponent("hub.json"))
            XCTAssertEqual(try HubClient.fromConfig(dir).token, "t", url)
        }
    }

    func test_fromConfigReadsEachTime() async throws {
        try await startServer()
        try HubBootstrap.publish(port: port, token: "stale", configDir: dir)
        let stale = try HubClient.fromConfig(dir)
        XCTAssertEqual(stale.token, "stale")
        do { _ = try await stale.zones(); XCTFail("expected 401") } catch {
            guard case .hub(let e)? = error as? HubClientError else { return XCTFail("\(error)") }
            XCTAssertEqual(e.code, .unauthorized)
        }
        try HubBootstrap.publish(port: port, token: token, configDir: dir)
        let fresh = try HubClient.fromConfig(dir)
        let fz = try await fresh.zones(); XCTAssertEqual(fz, [FakeHub.zone])
    }

    func test_slowRequestWithin30sSucceeds() async throws {
        fake.zonesDelay = .seconds(3)
        try await startServer()
        let start = Date()
        let sz = try await client().zones(); XCTAssertEqual(sz, [FakeHub.zone])
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 3.0)
    }

    func test_askRoundTrip() async throws {
        fake.askResult = AskResult(
            status: .needsConfirmation, message: "m", actions: [AskAction(state: .pending, line: "Play X", detail: "d")],
            pending: AskPending(id: "p", lines: ["Play X"], canQueue: false, expiresInSec: 60))
        try await startServer()
        let r = try await client().ask(AskRequest(text: "play x", zone: "z1"))
        XCTAssertEqual(r, fake.askResult)
        let c = try await client().askConfirm(AskConfirmRequest(id: "p", choice: .cancel))
        XCTAssertEqual(c, fake.askResult)
        XCTAssertEqual(fake.calls.map(\.args), ["text=play x zone=z1", "id=p choice=cancel"])
    }

    func test_askUsesLongTimeout() async throws {
        fake.askDelay = .milliseconds(2500)
        fake.healthDelay = .milliseconds(2500)
        try await startServer()
        let short = HubClient(url: URL(string: "http://127.0.0.1:\(port)")!, token: token, requestTimeout: .seconds(1))
        XCTAssertEqual(HubClient.askTimeout, .seconds(150))
        let r = try await short.ask(AskRequest(text: "slow"))
        XCTAssertEqual(r, fake.askResult)
        do { _ = try await short.health(); XCTFail("expected timeout") } catch {
            XCTAssertEqual(error as? HubClientError, .hub(HubError(.upstreamError, "request timed out")))
        }
    }

    func test_hubErrorPassesThrough() async throws {
        try await startServer()
        fake.setFailure(HubError(.roonAway, "Roon is away"))
        do { _ = try await client().zones(); XCTFail("expected throw") } catch {
            XCTAssertEqual(error as? HubClientError, .hub(HubError(.roonAway, "Roon is away")))
        }
        fake.setFailure(HubError(.notFound, "no such zone"))
        do { try await client().selectZone("nope"); XCTFail("expected throw") } catch {
            XCTAssertEqual(error as? HubClientError, .hub(HubError(.notFound, "no such zone")))
        }
    }

    func test_nonJSONErrorBodyMapsToUpstream() async throws {
        // A raw listener that answers 500 with a plain-text body.
        let lfd = socket(AF_INET, SOCK_STREAM, 0)
        var yes: Int32 = 1
        setsockopt(lfd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(lfd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        XCTAssertEqual(bound, 0)
        listen(lfd, 4)
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = getsockname(lfd, $0, &len) } }
        let p = Int(UInt16(bigEndian: addr.sin_port))
        DispatchQueue.global().async {
            while true {
                let fd = accept(lfd, nil, nil)
                if fd < 0 { return }
                var buf = [UInt8](repeating: 0, count: 4096)
                _ = read(fd, &buf, buf.count)
                let resp = "HTTP/1.1 500 Internal Server Error\r\nContent-Length: 4\r\nConnection: close\r\n\r\noops"
                _ = resp.withCString { write(fd, $0, strlen($0)) }
                close(fd)
            }
        }
        defer { close(lfd) }
        let c = HubClient(url: URL(string: "http://127.0.0.1:\(p)")!, token: token)
        do { _ = try await c.zones(); XCTFail("expected throw") } catch {
            XCTAssertEqual(error as? HubClientError, .hub(HubError(.upstreamError, "HTTP 500")))
        }
    }
}
