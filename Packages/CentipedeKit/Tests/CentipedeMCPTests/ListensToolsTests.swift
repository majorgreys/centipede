import Foundation
import MCP
import XCTest
@testable import CentipedeHub
@testable import CentipedeMCP

/// `listens_*` tools: shown only when a scrobble service is configured, with
/// `source` narrowed to the configured ones, and the config watcher that
/// tells clients the list changed. Temp config dirs, ephemeral loopback port.
final class ListensToolsTests: XCTestCase {
    private let token = String(repeating: "cd", count: 32)
    private var fake: FakeHub!
    private var server: HubServer!
    private var dir: URL!
    private var watcher: ConfigWatcher?

    private let listensNames = ["listens_top", "listens_recent", "listens_loved", "listens_now"]

    override func setUp() async throws {
        fake = FakeHub()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-listens-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        watcher?.stop(); watcher = nil
        server?.stop(); server = nil
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    private func startHub() async throws {
        let fake = fake!
        server = HubServer(api: fake, subscribe: { fake.subscribe() }, snapshot: { [] }, token: token)
        let port = try await server.start(preferredPort: 0)
        XCTAssertNotEqual(port, HubBootstrap.defaultPort)
        try "{\"url\":\"http://127.0.0.1:\(port)\",\"token\":\"\(token)\"}"
            .write(to: dir.appendingPathComponent("hub.json"), atomically: true, encoding: .utf8)
    }

    private func configure(_ file: String, in d: URL? = nil) throws {
        let body = file == "listenbrainz.json" ? #"{"username":"u"}"# : #"{"apiKey":"k","username":"u"}"#
        try body.write(to: (d ?? dir).appendingPathComponent(file), atomically: true, encoding: .utf8)
    }

    private func call(_ name: String, _ args: [String: Value] = [:]) async -> CallTool.Result {
        await dispatch(params: .init(name: name, arguments: args), configDir: dir)
    }

    private func text(_ r: CallTool.Result) -> String {
        for c in r.content { if case .text(let t, _, _) = c { return t } }
        return ""
    }

    private func sourceEnum(_ tool: String) throws -> [String] {
        let t = try XCTUnwrap(visibleTools(configDir: dir).first { $0.name == tool })
        guard case .object(let schema) = t.inputSchema, case .object(let props)? = schema["properties"],
              case .object(let source)? = props["source"], case .array(let values)? = source["enum"] else {
            XCTFail("no source enum on \(tool)"); return []
        }
        return values.compactMap(\.stringValue)
    }

    // MARK: listing

    func test_allToolsHasTheListensSet() {
        XCTAssertEqual(Array(allTools.map(\.name).suffix(4)), listensNames)
    }

    func test_listensToolsHiddenWithNoConfig() {
        let names = visibleTools(configDir: dir).map(\.name)
        XCTAssertTrue(Set(names).isDisjoint(with: listensNames), "\(names)")
        XCTAssertEqual(names.count, allTools.count - 4)
    }

    func test_malformedConfigKeepsThemHidden() throws {
        try #"{"token":"t"}"#.write(to: dir.appendingPathComponent("listenbrainz.json"), atomically: true, encoding: .utf8)
        XCTAssertTrue(Set(visibleTools(configDir: dir).map(\.name)).isDisjoint(with: listensNames))
    }

    func test_sourceEnumOnlyListenBrainz() throws {
        try configure("listenbrainz.json")
        XCTAssertEqual(Array(visibleTools(configDir: dir).map(\.name).suffix(4)), listensNames)
        for tool in listensNames { XCTAssertEqual(try sourceEnum(tool), ["listenbrainz"], tool) }
    }

    func test_sourceEnumBoth() throws {
        try configure("lastfm.json")
        XCTAssertEqual(try sourceEnum("listens_top"), ["lastfm"])
        try configure("listenbrainz.json")
        XCTAssertEqual(try sourceEnum("listens_top"), ["listenbrainz", "lastfm"])
    }

    func test_descriptionsPointAtRoonHistory() throws {
        try configure("listenbrainz.json")
        for t in visibleTools(configDir: dir) where listensNames.contains(t.name) {
            XCTAssertTrue(t.description?.contains("recent_history") == true, t.name)
        }
    }

    // MARK: calls

    func test_hiddenToolCallReturnsSetupHint() async throws {
        try await startHub()
        let r = await call("listens_recent")
        XCTAssertEqual(r.isError, true)
        XCTAssertTrue(text(r).contains("listenbrainz.json"), text(r))
        XCTAssertTrue(text(r).contains("lastfm.json"), text(r))
        XCTAssertEqual(fake.calls.count, 0)
    }

    func test_listensTopForwards() async throws {
        try configure("listenbrainz.json")
        try await startHub()
        let r = await call("listens_top", ["type": "tracks", "period": "year", "limit": 300])
        XCTAssertNotEqual(r.isError, true, text(r))
        XCTAssertEqual(fake.calls.last, .init(method: .listensTop, args: "type=tracks period=year limit=200 source=nil"))
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text(r).utf8)) as? [String: Any])
        XCTAssertEqual(obj["type"] as? String, "tracks")
    }

    func test_listensTopDefaultsAndValidation() async throws {
        try configure("lastfm.json")
        try await startHub()
        _ = await call("listens_top", ["type": "artists"])
        XCTAssertEqual(fake.calls.last, .init(method: .listensTop, args: "type=artists period=month limit=50 source=nil"))
        let missing = await call("listens_top")
        XCTAssertEqual(missing.isError, true)
        XCTAssertTrue(text(missing).contains("type"), text(missing))
        let bad = await call("listens_top", ["type": "artists", "period": "fortnight"])
        XCTAssertEqual(bad.isError, true)
        XCTAssertTrue(text(bad).contains("half_year"), text(bad))
        let badSource = await call("listens_now", ["source": "spotify"])
        XCTAssertEqual(badSource.isError, true)
        XCTAssertEqual(fake.calls.count, 1)
    }

    func test_recentLovedNowForward() async throws {
        try configure("listenbrainz.json")
        try configure("lastfm.json")
        try await startHub()
        _ = await call("listens_recent", ["limit": 5, "source": "lastfm"])
        _ = await call("listens_loved")
        let now = await call("listens_now")
        XCTAssertEqual(fake.calls.map(\.args), ["limit=5 source=lastfm", "limit=50 source=nil", "source=nil"])
        XCTAssertEqual(text(now), #"{"item":null,"source":"listenbrainz"}"#)
    }

    // MARK: watcher

    private func watch(_ d: URL, _ exp: XCTestExpectation, _ got: SourcesBox) -> ConfigWatcher {
        let w = ConfigWatcher(configDir: d, debounce: 0.1) { sources in
            got.set(sources); exp.fulfill()
        }
        w.start()
        watcher = w
        return w
    }

    func test_watcherFiresOnCreate() async throws {
        let exp = expectation(description: "changed")
        let got = SourcesBox()
        _ = watch(dir, exp, got)
        try configure("listenbrainz.json")
        await fulfillment(of: [exp], timeout: 3)
        XCTAssertEqual(got.value, [.listenbrainz])
    }

    func test_watcherFiresOnDelete() async throws {
        try configure("lastfm.json")
        let exp = expectation(description: "changed")
        let got = SourcesBox()
        _ = watch(dir, exp, got)
        try FileManager.default.removeItem(at: dir.appendingPathComponent("lastfm.json"))
        await fulfillment(of: [exp], timeout: 3)
        XCTAssertEqual(got.value, [])
    }

    func test_watcherFiresWhenDirCreatedLater() async throws {
        let sub = dir.appendingPathComponent("sub")
        let exp = expectation(description: "changed")
        let got = SourcesBox()
        _ = watch(sub, exp, got)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try await Task.sleep(nanoseconds: 300_000_000)
        try configure("lastfm.json", in: sub)
        await fulfillment(of: [exp], timeout: 3)
        XCTAssertEqual(got.value, [.lastfm])
    }

    func test_watcherSilentWhenSetUnchanged() async throws {
        let exp = expectation(description: "changed")
        exp.isInverted = true
        _ = watch(dir, exp, SourcesBox())
        try "x".write(to: dir.appendingPathComponent("history.jsonl"), atomically: true, encoding: .utf8)
        await fulfillment(of: [exp], timeout: 1.5)
    }
}

private final class SourcesBox: @unchecked Sendable {
    private let lock = NSLock()
    private var v: [ListenSource]?
    func set(_ s: [ListenSource]) { lock.lock(); v = s; lock.unlock() }
    var value: [ListenSource]? { lock.lock(); defer { lock.unlock() }; return v }
}
