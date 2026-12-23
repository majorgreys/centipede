import Foundation
import Darwin
import XCTest
@testable import CentipedeHub

/// Real NIO on ephemeral loopback ports (never 47731), raw sockets as clients.
final class HubServerTests: XCTestCase {
    private let token = String(repeating: "ab", count: 32)
    private var fake: FakeHub!
    private var server: HubServer!
    private var port = 0
    private var snapshotEvents: [HubEvent] = []
    private var duringSnapshot: (@Sendable () -> Void)?

    private var auth: [(String, String)] { [("Authorization", "Bearer \(token)")] }

    override func setUp() async throws {
        fake = FakeHub()
    }

    override func tearDown() async throws {
        server?.stop()
        server = nil
    }

    private func startServer(limits: HubServer.Limits = .init()) async throws {
        let fake = fake!
        let snap = snapshotEvents
        let during = duringSnapshot
        server = HubServer(api: fake, subscribe: { fake.subscribe() },
                           snapshot: { during?(); return snap }, token: token, limits: limits)
        port = try await server.start(preferredPort: 0)
        XCTAssertNotEqual(port, HubBootstrap.defaultPort)
    }

    private func get(_ path: String, headers: [(String, String)]? = nil) async throws -> RawResponse {
        try await rawHTTP(port: port, "GET", path, headers: headers ?? auth)
    }

    private func post(_ path: String, _ json: String? = nil) async throws -> RawResponse {
        try await rawHTTP(port: port, "POST", path, headers: auth, body: json.map { Data($0.utf8) })
    }

    // MARK: auth

    func test_healthNoToken() async throws {
        try await startServer()
        let r = try await rawHTTP(port: port, "GET", "/v1/health")
        XCTAssertEqual(r.status, 200)
        XCTAssertEqual(r.header("Content-Type"), "application/json")
        XCTAssertEqual(try HubJSON.decoder.decode(HubHealth.self, from: r.body), FakeHub.health)
        // Only health is open.
        let z = try await rawHTTP(port: port, "GET", "/v1/zones")
        XCTAssertEqual(z.status, 401)
    }

    func test_badToken401Body() async throws {
        try await startServer()
        let cases: [[(String, String)]] = [
            [],
            [("Authorization", "Bearer wrong")],
            [("Authorization", "Bearer \(token)x")],
            [("Authorization", "Bearer \(token.dropLast())")],
            [("Authorization", "Basic \(token)")],
            [("Authorization", token)],
        ]
        for headers in cases {
            let r = try await rawHTTP(port: port, "GET", "/v1/zones", headers: headers)
            XCTAssertEqual(r.status, 401, "\(headers)")
            XCTAssertEqual(r.header("Content-Type"), "application/json")
            let body = try HubJSON.decoder.decode(HubErrorBody.self, from: r.body)
            XCTAssertEqual(body.error.code, .unauthorized)
            XCTAssertFalse(body.error.message.isEmpty)
        }
        // Token in the query string is not accepted.
        let q = try await rawHTTP(port: port, "GET", "/v1/zones?token=\(token)", headers: [])
        XCTAssertEqual(q.status, 401)
        XCTAssertTrue(fake.calls.isEmpty, "no call reaches the hub without a token")
        // The right token works (scheme is case-insensitive).
        let ok = try await rawHTTP(port: port, "GET", "/v1/zones", headers: [("Authorization", "bearer \(token)")])
        XCTAssertEqual(ok.status, 200)
    }

    // MARK: routing

    /// Minimal valid request per method: (path params, query, JSON body).
    private func sample(_ m: HubAPIMethod) -> (params: [String: String], query: String, body: String?) {
        switch m {
        case .health, .zones, .nowPlaying, .queue, .playlists, .libraryStats, .libraryRebuild,
             .libraryRebuildStatus, .historyRecent, .historyToday, .historyLast, .hqStatus, .hqInfo, .hqProfiles:
            return ([:], "", nil)
        case .selectZone: return ([:], "", #"{"zone":"z1"}"#)
        case .group, .ungroup: return ([:], "", #"{"outputs":["o1","o2"]}"#)
        case .transfer: return ([:], "", #"{"from":"z1","to":"z2"}"#)
        case .transport: return ([:], "", #"{"command":"pause"}"#)
        case .seek: return ([:], "", #"{"seconds":30}"#)
        case .setVolume: return ([:], "", #"{"delta":-5,"zone":"z1"}"#)
        case .setMute: return ([:], "", #"{"muted":true}"#)
        case .setRepeat: return ([:], "", #"{"mode":"all"}"#)
        case .setShuffle, .setAutoRadio: return ([:], "", #"{"on":true}"#)
        case .playFromQueue: return ([:], "", #"{"queue_item_id":7}"#)
        case .search: return ([:], "q=boards%20of%20canada", nil)
        case .browse: return ([:], "", #"{"hierarchy":"browse"}"#)
        case .play: return ([:], "", #"{"query":"x","action":"play_now"}"#)
        case .image: return (["key": "a%2Fb"], "w=100", nil)
        case .librarySearch: return ([:], "q=x&types=artist,album", nil)
        case .libraryArtist: return ([:], "name=x", nil)
        case .libraryAlbum, .libraryAlbumTracks: return ([:], "title=x", nil)
        case .libraryRandom: return ([:], "", nil)
        case .historyArtist: return ([:], "artist=x", nil)
        case .historyAlbum: return ([:], "album=x", nil)
        case .mood: return (["name": "chill"], "", nil)
        case .listensTop: return ([:], "type=artists", nil)
        case .listensRecent, .listensLoved, .listensNow: return ([:], "", nil)
        case .hqList: return (["kind": "filters"], "", nil)
        case .hqApplyProfile: return ([:], "", #"{"name":"p"}"#)
        case .hqSet: return (["setting": "volume"], "", #"{"value":-3.5}"#)
        case .hqTransport: return (["command": "pause"], "", nil)
        case .hqSeek: return ([:], "", #"{"seconds":10}"#)
        case .ask: return ([:], "", #"{"text":"play x"}"#)
        case .askConfirm: return ([:], "", #"{"id":"p1","choice":"run"}"#)
        }
    }

    func test_everyRouteHitsItsMethod() async throws {
        try await startServer()
        for route in Routes.all {
            guard let method = route.method else { continue }
            let s = sample(method)
            var path = Routes.prefix + route.path
            for (name, value) in s.params { path = path.replacingOccurrences(of: "{\(name)}", with: value) }
            if !s.query.isEmpty { path += "?" + s.query }
            let before = fake.calls.count
            let r = try await rawHTTP(port: port, route.verb.rawValue, path, headers: auth, body: s.body.map { Data($0.utf8) })
            XCTAssertEqual(r.status, route.successStatus, "\(route.verb.rawValue) \(path): \(r.bodyString)")
            XCTAssertEqual(fake.calls.count, before + 1, path)
            XCTAssertEqual(fake.calls.last?.method, method, path)
            if route.result == "-" {
                XCTAssertTrue(r.body.isEmpty, "\(path) answers an empty 200")
            } else if route.result != "bytes" {
                XCTAssertEqual(r.header("Content-Type"), "application/json", path)
                XCTAssertNotNil(try? JSONSerialization.jsonObject(with: r.body), path)
            }
        }
        let args = Dictionary(fake.calls.map { ($0.method, $0.args) }, uniquingKeysWith: { a, _ in a })
        // Defaults applied when absent, params decoded.
        XCTAssertEqual(args[.queue], "zone=nil limit=100")
        XCTAssertEqual(args[.search], "q=boards of canada limit=10")
        XCTAssertEqual(args[.playlists], "limit=100")
        XCTAssertEqual(args[.image], "key=a/b w=100 h=nil format=jpeg")
        XCTAssertEqual(args[.librarySearch], #"q=x types=["artist", "album"] limit=25"#)
        XCTAssertEqual(args[.libraryRandom], "limit=1")
        XCTAssertEqual(args[.historyRecent], "window=1d limit=100")
        XCTAssertEqual(args[.listensTop], "type=artists period=month limit=50 source=nil")
        XCTAssertEqual(args[.listensRecent], "limit=50 source=nil")
        XCTAssertEqual(args[.listensLoved], "limit=50 source=nil")
        XCTAssertEqual(args[.listensNow], "source=nil")
        XCTAssertEqual(args[.setVolume], "change=delta(-5) zone=z1 output=nil")
        XCTAssertEqual(args[.hqSet], "volume(-3.5)")
        XCTAssertEqual(args[.hqTransport], "command=pause")
        XCTAssertEqual(args[.group], #"outputs=["o1", "o2"]"#)
    }

    func test_errorMapping() async throws {
        try await startServer()
        let expectations: [(HubError, Int)] = [
            (HubError(.notFound, "no such zone"), 404),
            (HubError(.roonAway, "away"), 503),
            (HubError(.roonAwaitingPairing, "pair"), 503),
            (HubError(.roonDisconnected, "down"), 503),
            (HubError(.badRequest, "bad"), 400),
            (HubError(.upstreamError, "roon said no"), 502),
        ]
        for (err, status) in expectations {
            fake.setFailure(err)
            let r = try await get("/v1/zones")
            XCTAssertEqual(r.status, status)
            XCTAssertEqual(try HubJSON.decoder.decode(HubErrorBody.self, from: r.body), HubErrorBody(err))
        }
        let raw = try await get("/v1/zones")
        XCTAssertEqual(raw.bodyString, #"{"error":{"code":"upstream_error","message":"roon said no"}}"#)

        struct Boom: Error {}
        fake.setFailure(Boom())
        let other = try await get("/v1/zones")
        XCTAssertEqual(other.status, 502)
        XCTAssertEqual(other.errorCode, "upstream_error")
        // A decoding failure inside the hub is the hub's problem, not the caller's.
        fake.setFailure(DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "bad roon json")))
        let inner = try await get("/v1/zones")
        XCTAssertEqual(inner.status, 502)
        fake.setFailure(nil)

        // Malformed input never reaches the hub.
        let before = fake.calls.count
        for (r, what) in [
            (try await post("/v1/transport", #"{"command":"explode"}"#), "bad enum"),
            (try await post("/v1/transport", "not json"), "bad json"),
            (try await post("/v1/zones/select", "{}"), "missing field"),
            (try await post("/v1/volume", #"{"value":1,"delta":2}"#), "both value and delta"),
            (try await get("/v1/search"), "missing q"),
            (try await get("/v1/queue?limit=ten"), "non-integer limit"),
            (try await get("/v1/listens/top?type=nope"), "bad type"),
            (try await get("/v1/listens/top"), "missing type"),
            (try await get("/v1/listens/top?type=artists&period=fortnight"), "bad period"),
            (try await get("/v1/listens/recent?source=spotify"), "bad source"),
            (try await get("/v1/image/k?format=gif"), "bad format"),
            (try await post("/v1/hqplayer/rate", #"{"value":"fast"}"#), "rate must be an integer"),
            (try await post("/v1/play", #"{"query":"x","action":"play_now","kind":"bogus"}"#), "bad play kind"),
        ] {
            XCTAssertEqual(r.status, 400, what)
            XCTAssertEqual(r.errorCode, "bad_request", what)
        }
        XCTAssertEqual(fake.calls.count, before)

        let kind = try await post("/v1/play", #"{"query":"x","action":"play_now","kind":"bogus"}"#)
        XCTAssertEqual((kind.json?["error"] as? [String: Any])?["message"] as? String,
                       "invalid request body: invalid value for 'kind' (track, album or artist)")

        let unknown = try await get("/v1/nope")
        XCTAssertEqual(unknown.status, 404)
        XCTAssertEqual(unknown.errorCode, "not_found")
        let noPrefix = try await get("/zones")
        XCTAssertEqual(noPrefix.status, 404, "the /v1 prefix is required")
        let bogus = try await get("/v1/hqplayer/bogus")
        XCTAssertEqual(bogus.status, 404)
        let wrongVerb = try await post("/v1/zones")
        XCTAssertEqual(wrongVerb.status, 405)
        XCTAssertEqual(wrongVerb.errorCode, "method_not_allowed")
        let events = try await get("/v1/events")
        XCTAssertEqual(events.status, 400, "events needs a WebSocket upgrade")
    }

    // MARK: binding

    func test_bindsLoopbackOnly() async throws {
        try await startServer()
        XCTAssertEqual(server.localAddress?.ipAddress, "127.0.0.1")
        XCTAssertEqual(server.localAddress?.port, port)
        for ip in nonLoopbackIPv4Addresses() {
            XCTAssertThrowsError(try RawSocket.connect(ip: ip, port: port, timeout: 2), "reachable on \(ip)") { _ in }
        }
    }

    func test_busyPreferredPortFallsBackAndPublishes() async throws {
        let (busyFd, busyPort) = try RawSocket.listenEphemeral()
        defer { close(busyFd) }
        XCTAssertNotEqual(busyPort, HubBootstrap.defaultPort)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hubsrv-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fake = fake!
        server = HubServer(api: fake, subscribe: { fake.subscribe() }, snapshot: { [] }, token: token)
        let bound = try await server.start(preferredPort: busyPort)
        XCTAssertNotEqual(bound, busyPort)
        XCTAssertNotEqual(bound, HubBootstrap.defaultPort)

        try HubBootstrap.publish(port: bound, token: token, configDir: dir)
        let hub = try JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("hub.json"))) as? [String: String]
        XCTAssertEqual(hub?["url"], "http://127.0.0.1:\(bound)")
        let url = try XCTUnwrap(URL(string: try XCTUnwrap(hub?["url"])))
        let r = try await rawHTTP(port: try XCTUnwrap(url.port), "GET", "/v1/zones",
                                  headers: [("Authorization", "Bearer \(try XCTUnwrap(hub?["token"]))")])
        XCTAssertEqual(r.status, 200)
    }

    func test_concurrentStartBindsOnce() async throws {
        let fake = fake!
        let srv = HubServer(api: fake, subscribe: { fake.subscribe() }, snapshot: { [] }, token: token)
        server = srv
        // Ephemeral port: two binds would give two different ports.
        async let a = srv.start(preferredPort: 0)
        async let b = srv.start(preferredPort: 0)
        async let c = srv.start(preferredPort: 0)
        let ports = try await [a, b, c]
        XCTAssertEqual(Set(ports).count, 1, "\(ports)")
        XCTAssertEqual(srv.localAddress?.port, ports[0])

        // After shutdown nothing is listening, and a later accept can't sneak
        // in. (stop() alone returns before the socket is closed.)
        await srv.shutdown()
        XCTAssertNil(srv.localAddress)
        XCTAssertThrowsError(try RawSocket.connect(port: ports[0], timeout: 2))
        // Stop is not terminal: start again works.
        port = try await srv.start(preferredPort: 0)
        let r = try await get("/v1/zones")
        XCTAssertEqual(r.status, 200)
    }

    func test_doesNotShadowAnotherListener() async throws {
        // Another process holds 0.0.0.0:<port>; with SO_REUSEADDR the hub
        // could still bind 127.0.0.1:<port> and steal its loopback traffic.
        let (otherFd, otherPort) = try RawSocket.listenEphemeral(ip: "0.0.0.0")
        defer { close(otherFd) }
        let fake = fake!
        server = HubServer(api: fake, subscribe: { fake.subscribe() }, snapshot: { [] }, token: token)
        let bound = try await server.start(preferredPort: otherPort)
        XCTAssertNotEqual(bound, otherPort)
        port = bound
        let r = try await get("/v1/zones")
        XCTAssertEqual(r.status, 200)
    }

    func test_idleKeepAliveConnectionIsClosedWebSocketIsNot() async throws {
        let fake = fake!
        try await startServer(limits: .init(httpIdleTimeout: .milliseconds(200)))
        let ws = try await blocking { [port, token] in try RawWebSocket(port: port, token: token) }
        XCTAssertEqual(ws.handshakeStatus, 101)

        // One keep-alive request, then silence: the server closes the connection.
        let closed = try await blocking { [port, token] () -> (RawResponse, Bool) in
            let fd = try RawSocket.connect(port: port)
            defer { close(fd) }
            let req = "GET /v1/zones HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nAuthorization: Bearer \(token)\r\n\r\n"
            try RawSocket.sendAll(fd, Data(req.utf8))
            let head = try RawSocket.readHead(fd)
            let length = Int(head.components(separatedBy: "\r\n")
                .first { $0.lowercased().hasPrefix("content-length:") }?
                .split(separator: ":")[1].trimmingCharacters(in: .whitespaces) ?? "0") ?? 0
            let body = try RawSocket.readExactly(fd, length) ?? Data()
            let response = try parseResponse(Data(head.utf8) + body)
            // Blocks until the server closes (EOF); SO_RCVTIMEO (10 s) bounds it.
            let rest = try RawSocket.readToEOF(fd)
            return (response, rest.isEmpty)
        }
        XCTAssertEqual(closed.0.status, 200)
        XCTAssertTrue(closed.1, "closed with nothing more sent")

        // The WebSocket outlived several idle periods and still gets events.
        XCTAssertEqual(server.webSocketClientCount, 1)
        fake.publish(.roon(.searching))
        let e = try await blocking { try ws.readEvent() }
        XCTAssertEqual(e, .roon(.searching))
    }

    /// Sends a head declaring `declared` body bytes plus `sent` of them,
    /// then reads the response without sending the rest.
    private func earlyResponse(_ path: String, headers: [(String, String)], declared: Int, sent: Int) async throws -> RawResponse {
        try await blocking { [port] in
            let fd = try RawSocket.connect(port: port)
            defer { close(fd) }
            var req = "POST \(path) HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nContent-Type: application/json\r\n"
            for (k, v) in headers { req += "\(k): \(v)\r\n" }
            req += "Content-Length: \(declared)\r\n\r\n"
            try RawSocket.sendAll(fd, Data(req.utf8))
            try RawSocket.sendAll(fd, Data(repeating: 0x20, count: sent))
            // The request is incomplete; the answer must come anyway.
            return try parseResponse(try RawSocket.readToEOF(fd))
        }
    }

    func test_rejectedRequestIsAnsweredBeforeItsBody() async throws {
        try await startServer(limits: .init(maxRequestBody: 64 * 1024))
        let unauth = try await earlyResponse("/v1/transport", headers: [], declared: 50_000_000, sent: 16 * 1024)
        XCTAssertEqual(unauth.status, 401)
        XCTAssertEqual(unauth.header("Connection"), "close")
        let origin = try await earlyResponse("/v1/transport", headers: auth + [("Origin", "https://evil.example")],
                                             declared: 50_000_000, sent: 16 * 1024)
        XCTAssertEqual(origin.status, 403)
        XCTAssertTrue(fake.calls.isEmpty)
    }

    func test_oversizedBodyIs400AtTheLimit() async throws {
        try await startServer(limits: .init(maxRequestBody: 64 * 1024))
        // Declared too large: answered from the head.
        let declared = try await earlyResponse("/v1/transport", headers: auth, declared: 50_000_000, sent: 1024)
        XCTAssertEqual(declared.status, 400)
        XCTAssertEqual(declared.errorCode, "bad_request")
        XCTAssertEqual(declared.header("Connection"), "close")
        // Chunked, no length: answered as soon as the limit is crossed.
        let chunked = try await blocking { [port, token] in
            let fd = try RawSocket.connect(port: port)
            defer { close(fd) }
            var req = "POST /v1/transport HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nAuthorization: Bearer \(token)\r\n"
            req += "Transfer-Encoding: chunked\r\n\r\n"
            try RawSocket.sendAll(fd, Data(req.utf8))
            let chunk = Data("4000\r\n".utf8) + Data(repeating: 0x20, count: 0x4000) + Data("\r\n".utf8)
            for _ in 0..<5 { try RawSocket.sendAll(fd, chunk) }   // 80 KiB > 64 KiB, never terminated
            return try parseResponse(try RawSocket.readToEOF(fd))
        }
        XCTAssertEqual(chunked.status, 400)
        XCTAssertEqual(chunked.header("Connection"), "close")
        XCTAssertTrue(fake.calls.isEmpty)
        // A normal request still works on a new connection.
        let ok = try await post("/v1/transport", #"{"command":"pause"}"#)
        XCTAssertEqual(ok.status, 200)
    }

    // MARK: WebSocket

    func test_wsSnapshotThenEvents() async throws {
        let fake = fake!
        snapshotEvents = [.hub(HubState(roon: .searching, selectedZoneId: nil)), .zones([FakeHub.zone])]
        // An event raised while the snapshot is being taken must still reach
        // the client: the server subscribes before it asks for the snapshot.
        duringSnapshot = { fake.publish(.roon(.reconnecting)) }
        try await startServer()

        let ws = try await blocking { [port, token] in try RawWebSocket(port: port, token: token) }
        XCTAssertEqual(ws.handshakeStatus, 101)
        let first = try await blocking { (try ws.readEvent(), try ws.readEvent(), try ws.readEvent()) }
        XCTAssertEqual(first.0, snapshotEvents[0])
        XCTAssertEqual(first.1, snapshotEvents[1])
        XCTAssertEqual(first.2, .roon(.reconnecting))

        fake.publish(.roon(.connected(coreName: "Core")))
        let next = try await blocking { try ws.readEvent() }
        XCTAssertEqual(next, .roon(.connected(coreName: "Core")))

        // Without a token / with an Origin, no upgrade.
        let noToken = try await blocking { [port] in try RawWebSocket(port: port, token: nil) }
        XCTAssertEqual(noToken.handshakeStatus, 401)
        let origin = try await blocking { [port, token] in
            try RawWebSocket(port: port, token: token, extraHeaders: [("Origin", "http://127.0.0.1:\(port)")])
        }
        XCTAssertEqual(origin.handshakeStatus, 403)
    }

    func test_deadWsClientIsClosedOthersUnaffected() async throws {
        let fake = fake!
        try await startServer(limits: .init(writeBufferLowWater: 8 * 1024, writeBufferHighWater: 32 * 1024))
        let live = try await blocking { [port, token] in try RawWebSocket(port: port, token: token) }
        // The dead client completes the handshake and never reads again.
        let dead = try await blocking { [port, token] in try RawWebSocket(port: port, token: token, rcvBuf: 4096) }
        XCTAssertEqual(live.handshakeStatus, 101)
        XCTAssertEqual(dead.handshakeStatus, 101)
        await waitUntil { self.server.webSocketClientCount == 2 }

        let bigName = String(repeating: "x", count: 8 * 1024)
        var sent = 0
        // Publish one event at a time and read it on the live client, until
        // the server drops the dead one. Bounded so a regression fails
        // instead of hanging.
        while server.webSocketClientCount == 2 && sent < 20_000 {
            let e = HubEvent.zones([ZoneInfo(id: "z\(sent)", displayName: bigName, state: "playing", outputs: [])])
            fake.publish(e)
            sent += 1
            let got = try await blocking { try live.readEvent() }
            XCTAssertEqual(got, e)
        }
        XCTAssertEqual(server.webSocketClientCount, 1, "dead client closed after \(sent) events")

        // The live client keeps getting every event.
        for i in 0..<5 {
            let e = HubEvent.roon(.failed("after \(i)"))
            fake.publish(e)
            let got = try await blocking { try live.readEvent() }
            XCTAssertEqual(got, e)
        }
        // And the dead client's socket really is closed: draining ends in EOF.
        try await blocking { try dead.drainUntilClosed() }
    }

    // MARK: hardening

    func test_wrongHostIs403() async throws {
        try await startServer()
        for host: String? in ["evil.example:\(port)", "127.0.0.1:\(port + 1)", "127.0.0.1", "localhost", "0.0.0.0:\(port)", nil] {
            for path in ["/v1/zones", "/v1/health"] {
                let r = try await rawHTTP(port: port, "GET", path, host: .some(host), headers: auth)
                XCTAssertEqual(r.status, 403, "\(host ?? "no host") \(path)")
                XCTAssertEqual(r.errorCode, "forbidden")
            }
        }
        XCTAssertTrue(fake.calls.isEmpty)
        let ok = try await rawHTTP(port: port, "GET", "/v1/zones", host: "localhost:\(port)", headers: auth)
        XCTAssertEqual(ok.status, 200)
    }

    func test_originHeaderIs403() async throws {
        try await startServer()
        for origin in ["http://127.0.0.1:\(port)", "https://evil.example", "null"] {
            for path in ["/v1/zones", "/v1/health"] {
                let r = try await rawHTTP(port: port, "GET", path, headers: auth + [("Origin", origin)])
                XCTAssertEqual(r.status, 403, "\(origin) \(path)")
                XCTAssertEqual(try HubJSON.decoder.decode(HubErrorBody.self, from: r.body).error.code, .forbidden)
                XCTAssertEqual(r.errorCode, "forbidden")
            }
        }
        XCTAssertTrue(fake.calls.isEmpty)
    }

    func test_optionsNotServedNoCORSHeaders() async throws {
        try await startServer()
        let pre = try await rawHTTP(port: port, "OPTIONS", "/v1/zones", headers: [
            ("Access-Control-Request-Method", "POST"), ("Access-Control-Request-Headers", "authorization"),
        ])
        XCTAssertEqual(pre.status, 405)
        XCTAssertEqual(try HubJSON.decoder.decode(HubErrorBody.self, from: pre.body).error.code, .methodNotAllowed)
        let authed = try await rawHTTP(port: port, "OPTIONS", "/v1/zones", headers: auth)
        XCTAssertEqual(authed.status, 405)
        XCTAssertEqual(pre.header("Connection"), "close")
        // HEAD is not served either, and never leaves a keep-alive connection
        // whose client might misread the error body.
        let head = try await blocking { [port, token] () -> String in
            let fd = try RawSocket.connect(port: port)
            defer { close(fd) }
            let req = "HEAD /v1/zones HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nAuthorization: Bearer \(token)\r\n\r\n"
            try RawSocket.sendAll(fd, Data(req.utf8))
            let h = try RawSocket.readHead(fd)
            _ = try RawSocket.readToEOF(fd)   // returns only because the server closes
            return h
        }
        XCTAssertTrue(head.hasPrefix("HTTP/1.1 405"), head)
        XCTAssertTrue(head.lowercased().contains("connection: close"), head)
        for r in [pre, authed, try await get("/v1/zones"), try await get("/v1/nope"),
                  try await rawHTTP(port: port, "GET", "/v1/zones", headers: [])] {
            XCTAssertFalse(r.headers.contains { $0.0.lowercased().hasPrefix("access-control-") }, "\(r.headers)")
        }
        XCTAssertTrue(fake.calls.filter { $0.method == .zones }.count == 1)
    }

    // MARK: helpers

    private func waitUntil(_ cond: @escaping () -> Bool) async {
        for _ in 0..<1000 where !cond() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    private func nonLoopbackIPv4Addresses() -> [String] {
        var out: [String] = []
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return [] }
        defer { freeifaddrs(ifap) }
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let sa = p.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            if !ip.hasPrefix("127.") { out.append(ip) }
        }
        return out
    }
}
