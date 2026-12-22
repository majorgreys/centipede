import XCTest
import CentipedeCore
import CentipedeHub
import CentipedeTools
import OpenAIResponses
@testable import CentipedeAsk

final class AskToolsTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ask-tools-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    private func names(_ moods: [String] = []) -> [String] {
        AskTools.offered(configDir: dir, moods: moods).map(\.spec.name)
    }

    private func tool(_ name: String, moods: [String] = []) throws -> AskTool {
        try XCTUnwrap(AskTools.offered(configDir: dir, moods: moods).first { $0.spec.name == name }, name)
    }

    private func setUpListens() throws {
        try #"{"username":"u"}"#.write(to: dir.appendingPathComponent("listenbrainz.json"),
                                       atomically: true, encoding: .utf8)
    }

    // MARK: offered

    func test_offeredAlways() {
        XCTAssertEqual(names(), ["search", "library_artist", "library_album", "library_random",
                                 "recent_history", "list_playlists"])
    }

    func test_listensOfferedWhenConfigured() throws {
        try setUpListens()
        XCTAssertEqual(Array(names().suffix(2)), ["listens_top", "listens_loved"])
    }

    func test_moodOfferedWhenMoodsExist() throws {
        XCTAssertFalse(names().contains("mood"))
        XCTAssertEqual(names(["focus"]).last, "mood")
        XCTAssertEqual(try tool("mood", moods: ["focus"]).catalogName, "apply_mood")
    }

    func test_everyOfferedToolIsReadOnly() throws {
        try setUpListens()
        for t in AskTools.offered(configDir: dir, moods: ["focus"]) {
            let def = try XCTUnwrap(ToolCatalog.named(t.catalogName), t.catalogName)
            XCTAssertTrue(def.readOnly, t.catalogName)
        }
    }

    func test_specsAreStrictWithEveryPropertyRequired() throws {
        try setUpListens()
        for t in AskTools.offered(configDir: dir, moods: ["focus"]) {
            XCTAssertTrue(t.spec.strict, t.spec.name)
            let p = t.spec.parameters
            XCTAssertEqual(p["additionalProperties"], JSONValue.bool(false), t.spec.name)
            let keys = Set(p["properties"]?.objectValue?.keys.map { $0 } ?? [])
            let required = Set(p["required"]?.arrayValue?.compactMap(\.stringValue) ?? [])
            XCTAssertEqual(keys, required, t.spec.name)
        }
    }

    // MARK: run

    func test_fixedLimitsApplied() async throws {
        let hub = FakeHub()
        let env = ToolEnvironment(hub: hub, configDir: dir)
        _ = await AskTools.run(try tool("search"), arguments: #"{"query":"Kali Malone"}"#, env: env)
        _ = await AskTools.run(try tool("recent_history"), arguments: #"{"window":"7d"}"#, env: env)
        _ = await AskTools.run(try tool("library_random"), arguments: "{}", env: env)
        _ = await AskTools.run(try tool("list_playlists"), arguments: "{}", env: env)
        XCTAssertEqual(hub.calls(.search), ["q=Kali Malone limit=8"])
        XCTAssertEqual(hub.calls(.historyRecent), ["window=7d limit=30"])
        XCTAssertEqual(hub.calls(.libraryRandom), ["limit=10"])
        XCTAssertEqual(hub.calls(.playlists), ["limit=50"])
    }

    func test_modelCannotOverrideFixedLimit() async throws {
        let hub = FakeHub()
        _ = await AskTools.run(try tool("search"), arguments: #"{"query":"x","limit":500}"#,
                               env: ToolEnvironment(hub: hub, configDir: dir))
        XCTAssertEqual(hub.calls(.search), ["q=x limit=8"])
    }

    func test_nullArtistIsDropped() async throws {
        let hub = FakeHub()
        let out = await AskTools.run(try tool("library_album"), arguments: #"{"title":"Kid A","artist":null}"#,
                                     env: ToolEnvironment(hub: hub, configDir: dir))
        XCTAssertEqual(hub.calls(.libraryAlbum), ["title=Kid A"])
        XCTAssertFalse(out.contains("error"), out)
    }

    func test_badJSONArguments() async throws {
        let out = await AskTools.run(try tool("search"), arguments: "{nope",
                                     env: ToolEnvironment(hub: FakeHub(), configDir: dir))
        XCTAssertEqual(out, #"{"error":"Arguments weren't valid JSON."}"#)
    }

    // MARK: trim

    func test_trimDropsKeysIdsAndImages() {
        let out = AskOutputTrim.render(.json(.object(["albums": .array([.object([
            "title": .string("Burning Song"), "subtitle": .string("Kali Malone"), "year": .number(2026),
            "item_key": .string("k"), "session_key": .string("s"), "image_key": .string("i"),
            "roon_id": .string("r"), "id": .string("x"),
        ])])])), maxItems: 8)
        XCTAssertEqual(out, #"{"albums":[{"subtitle":"Kali Malone","title":"Burning Song","year":2026}]}"#)
    }

    func test_trimStripsRoonMarkup() {
        let out = AskOutputTrim.render(.json(.object(["tracks": .array([.object([
            "title": .string("Spectacle of Ritual"),
            "subtitle": .string("[[123|Kali Malone]] / [[45|Stephen O'Malley]]"),
        ])])])), maxItems: 8)
        XCTAssertEqual(out, #"{"tracks":[{"subtitle":"Kali Malone / Stephen O'Malley","title":"Spectacle of Ritual"}]}"#)
    }

    func test_trimCapsItems() {
        let items = (0..<50).map { JSONValue.object(["title": .string("t\($0)")]) }
        let out = AskOutputTrim.render(.json(.object(["albums": .array(items)])), maxItems: 8)
        let decoded = try? JSONDecoder().decode(JSONValue.self, from: Data(out.utf8))
        let albums = decoded?["albums"]?.arrayValue ?? []
        XCTAssertEqual(albums.count, 9)
        XCTAssertEqual(albums.last, JSONValue.object(["more": .number(42)]))
    }

    func test_failureRendersAsError() {
        XCTAssertEqual(AskOutputTrim.render(.failure("No match."), maxItems: 8), #"{"error":"No match."}"#)
    }
}
