import XCTest
import CentipedeCore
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

    private func tool(_ name: String) throws -> ToolDefinition {
        try XCTUnwrap(ToolCatalog.named(name), name)
    }

    // MARK: offered

    func test_offeredExcludesAndGatesHQPlayer() throws {
        var names = Set(AskTools.offered(configDir: dir).map(\.name))
        XCTAssertTrue(names.isDisjoint(with: AskTools.excluded))
        XCTAssertFalse(names.contains { $0.hasPrefix("hqplayer_") })
        XCTAssertTrue(names.isSuperset(of: ["search", "play", "now_playing"]))
        XCTAssertFalse(names.contains { $0.hasPrefix("listens_") })

        let file = dir.appendingPathComponent("hqplayer.json")
        try #"{"host":"10.0.0.5"}"#.write(to: file, atomically: true, encoding: .utf8)
        names = Set(AskTools.offered(configDir: dir).map(\.name))
        XCTAssertTrue(names.contains("hqplayer_status"))
        XCTAssertTrue(names.isDisjoint(with: AskTools.excluded))

        try #"{"host":""}"#.write(to: file, atomically: true, encoding: .utf8)
        names = Set(AskTools.offered(configDir: dir).map(\.name))
        XCTAssertFalse(names.contains("hqplayer_status"))

        try "not json".write(to: file, atomically: true, encoding: .utf8)
        names = Set(AskTools.offered(configDir: dir).map(\.name))
        XCTAssertFalse(names.contains("hqplayer_status"))
    }

    func test_offeredFollowsVisibleForListens() throws {
        try #"{"username":"u"}"#.write(
            to: dir.appendingPathComponent("listenbrainz.json"), atomically: true, encoding: .utf8)
        let names = Set(AskTools.offered(configDir: dir).map(\.name))
        XCTAssertTrue(names.contains("listens_top"))
    }

    // MARK: specs

    func test_specsAreNotStrict() throws {
        let specs = AskTools.specs(AskTools.offered(configDir: dir))
        XCTAssertFalse(specs.isEmpty)
        XCTAssertTrue(specs.allSatisfy { !$0.strict })
        XCTAssertEqual(specs.first?.name, AskTools.offered(configDir: dir).first?.name)
        XCTAssertTrue(ToolSpec(name: "x", description: "d", parameters: .object([:])).strict)

        let body = ResponsesRequest(
            model: "m", instructions: "i", input: [.userText("hi")],
            tools: [.namespace(name: "centipede", description: "d",
                               tools: specs.prefix(1).map(ChatGPTProvider.functionTool))])
        let json = String(decoding: try JSONEncoder().encode(body), as: UTF8.self)
        XCTAssertTrue(json.contains(#""strict":false"#), json)
        XCTAssertFalse(json.contains(#""strict":true"#), json)
    }

    // MARK: zone injection

    func test_injectZoneOnlyWhereSchemaHasZoneId() throws {
        XCTAssertEqual(AskTools.injectZone([:], zone: "z1", into: try tool("pause")), ["zone_id": .string("z1")])
        XCTAssertEqual(AskTools.injectZone(["zone_id": .string("z2")], zone: "z1", into: try tool("pause")),
                       ["zone_id": .string("z2")])
        XCTAssertEqual(AskTools.injectZone(["query": .string("x")], zone: "z1", into: try tool("search")),
                       ["query": .string("x")])
        XCTAssertEqual(AskTools.injectZone([:], zone: "z1", into: try tool("now_playing")), ["zone_id": .string("z1")])
    }

    /// Every offered tool whose schema has `zone_id` gets the pinned zone, not only a few named ones.
    func test_injectZoneIntoEveryZoneScopedTool() throws {
        let scoped = AskTools.offered(configDir: dir).filter {
            $0.inputSchema["properties"]?["zone_id"] != nil
        }
        XCTAssertTrue(Set(scoped.map(\.name)).isSuperset(of: [
            "now_playing", "pause", "resume", "next", "previous", "seek", "set_repeat", "set_shuffle",
            "set_auto_radio", "play_from_queue", "get_queue", "play", "play_browse_item",
        ]))
        for t in scoped {
            XCTAssertEqual(AskTools.injectZone([:], zone: "z1", into: t)["zone_id"], .string("z1"), t.name)
        }
    }

    func test_injectOutputIntoVolumeTools() throws {
        for name in ["set_volume", "adjust_volume", "mute"] {
            let t = try tool(name)
            XCTAssertEqual(AskTools.injectZone([:], zone: "z1", output: "o1", into: t),
                           ["output_id": .string("o1")], name)
            XCTAssertEqual(AskTools.injectZone(["output_id": .string("o9")], zone: "z1", output: "o1", into: t),
                           ["output_id": .string("o9")], name)
            XCTAssertEqual(AskTools.injectZone([:], zone: "z1", output: nil, into: t), [:], name)
        }
        // Output only goes to the volume tools.
        XCTAssertEqual(AskTools.injectZone([:], zone: "z1", output: "o1", into: try tool("pause")),
                       ["zone_id": .string("z1")])
    }

    func test_pinnedOutputIsZonesFirstOutput() {
        let snap = ZoneSnapshot(zones: [
            ZoneState(id: "z1", playing: true, outputs: [OutputState(id: "o1", volume: 40), OutputState(id: "o2", volume: 10)]),
            ZoneState(id: "z2", playing: false, outputs: []),
        ], targetZone: "z1", hqplayerPlaying: false)
        XCTAssertEqual(AskTools.pinnedOutput(zone: "z1", in: snap), "o1")
        XCTAssertNil(AskTools.pinnedOutput(zone: "z2", in: snap))
        XCTAssertNil(AskTools.pinnedOutput(zone: "zx", in: snap))
    }

    /// The classifier judges the output the hub will act on once the pinned output is injected.
    func test_injectedOutputIsWhatTheClassifierJudges() throws {
        let snap = ZoneSnapshot(zones: [
            ZoneState(id: "z1", playing: false, outputs: [OutputState(id: "o1", volume: 40)]),
            ZoneState(id: "z2", playing: true, outputs: [OutputState(id: "o2", volume: 40)]),
        ], targetZone: "z2", hqplayerPlaying: false)
        // Pinned to the stopped z1: a big jump there is a change, not an interrupt of z2.
        let args = AskTools.injectZone(["value": .number(90)], zone: "z1",
                                       output: AskTools.pinnedOutput(zone: "z1", in: snap),
                                       into: try tool("set_volume"))
        XCTAssertEqual(AskTools.kind("set_volume", args, in: snap, ledger: VolumeLedger()), .change)
    }

    // MARK: classification for the confirm rule

    func test_unknownOrUnclassifiedCallsHold() {
        let snap = ZoneSnapshot(zones: [ZoneState(id: "z1", playing: false, outputs: [])],
                                targetZone: "z1", hqplayerPlaying: false)
        XCTAssertEqual(AskTools.kind("no_such_tool", [:], in: snap, ledger: VolumeLedger()), .interrupt)
        XCTAssertEqual(AskTools.kind("search", ["query": .string("x")], in: snap, ledger: VolumeLedger()), .read)
        XCTAssertEqual(AskTools.kind("pause", ["zone_id": .string("z1")], in: snap, ledger: VolumeLedger()), .change)
    }

    /// The hub takes output ids as zone ids, so a zone id that isn't a
    /// snapshot zone can't be judged: hold it.
    func test_zoneIdNotInSnapshotHolds() {
        let snap = ZoneSnapshot(zones: [
            ZoneState(id: "z1", playing: false, outputs: [OutputState(id: "o1", volume: 40)]),
            ZoneState(id: "z2", playing: false, outputs: []),
        ], targetZone: "z1", hqplayerPlaying: false)
        let ledger = VolumeLedger()
        XCTAssertEqual(AskTools.kind("pause", ["zone_id": .string("o1")], in: snap, ledger: ledger), .interrupt)
        XCTAssertEqual(AskTools.kind("play", ["query": .string("x"), "action": .string("queue_next"),
                                              "zone_id": .string("o1")], in: snap, ledger: ledger), .interrupt)
        XCTAssertEqual(AskTools.kind("transfer_zone", ["from_zone_id": .string("z1"), "to_zone_id": .string("o9")],
                                     in: snap, ledger: ledger), .interrupt)
        XCTAssertEqual(AskTools.kind("transfer_zone", ["from_zone_id": .string("o1"), "to_zone_id": .string("z2")],
                                     in: snap, ledger: ledger), .interrupt)
        XCTAssertEqual(AskTools.kind("transfer_zone", ["from_zone_id": .string("z1"), "to_zone_id": .string("z2")],
                                     in: snap, ledger: ledger), .change)
        XCTAssertEqual(AskTools.kind("pause", ["zone_id": .string("z1")], in: snap, ledger: ledger), .change)
        // Reads always run, whatever they name.
        XCTAssertEqual(AskTools.kind("now_playing", ["zone_id": .string("o1")], in: snap, ledger: ledger), .read)
    }

    /// With no output injected (the pinned zone has none), the hub would pick
    /// an output itself: hold rather than run.
    func test_outputToolWithoutOutputHolds() {
        let snap = ZoneSnapshot(zones: [ZoneState(id: "z1", playing: false, outputs: [])],
                                targetZone: "z1", hqplayerPlaying: false)
        let ledger = VolumeLedger()
        XCTAssertEqual(AskTools.kind("set_volume", ["value": .number(10)], in: snap, ledger: ledger), .interrupt)
        XCTAssertEqual(AskTools.kind("adjust_volume", ["delta": .number(1)], in: snap, ledger: ledger), .interrupt)
        XCTAssertEqual(AskTools.kind("mute", ["muted": .bool(true)], in: snap, ledger: ledger), .interrupt)
        let withOutput = ZoneSnapshot(zones: [ZoneState(id: "z1", playing: false, outputs: [OutputState(id: "o1", volume: 10)])],
                                      targetZone: "z1", hqplayerPlaying: false)
        XCTAssertEqual(AskTools.kind("mute", ["muted": .bool(true), "output_id": .string("o1")],
                                     in: withOutput, ledger: ledger), .change)
    }

    /// An `output_id` that isn't an output in the snapshot can't be judged
    /// (the classifier would fall back to the pinned zone): hold it, like an
    /// unknown zone id.
    func test_outputIdNotInSnapshotHolds() {
        let snap = ZoneSnapshot(zones: [
            ZoneState(id: "z1", playing: false, outputs: [OutputState(id: "o1", volume: 40)]),
        ], targetZone: "z1", hqplayerPlaying: false)
        let ledger = VolumeLedger()
        XCTAssertEqual(AskTools.kind("set_volume", ["value": .number(42), "output_id": .string("o9")],
                                     in: snap, ledger: ledger), .interrupt)
        XCTAssertEqual(AskTools.kind("mute", ["muted": .bool(true), "output_id": .string("o9")],
                                     in: snap, ledger: ledger), .interrupt)
        XCTAssertEqual(AskTools.kind("set_volume", ["value": .number(42), "output_id": .string("o1")],
                                     in: snap, ledger: ledger), .change)
    }

    // MARK: trimming

    func test_trimKeepsKeylessObjectsWhole() {
        let row = JSONValue.object(["artist_name": .string("Some Artist"), "listen_count": .number(12)])
        let mixed = JSONValue.object(["title": .string("Some Album"), "image_key": .string("i")])
        guard case .array(let out) = AskOutputTrim.trim(.array([row, mixed])) else { return XCTFail("not an array") }
        XCTAssertEqual(out, [row, .object(["title": .string("Some Album")])])
    }

    func test_trimKeepsTimesYearsAndNowPlaying() {
        let item = JSONValue.object(["t": .string("2026-12-21T10:00:00Z"), "year": .number(2019),
                                     "now_playing": .object(["track": .string("x")]), "image_key": .string("i")])
        XCTAssertEqual(AskOutputTrim.trim(.array([item])), .array([
            .object(["t": .string("2026-12-21T10:00:00Z"), "year": .number(2019),
                     "now_playing": .object(["track": .string("x")])]),
        ]))
    }

    func test_trimCapsAndKeepsKeyFields() throws {
        let items: [JSONValue] = (0..<25).map { i in
            .object(["title": .string("t\(i)"), "subtitle": .string("s"), "item_key": .string("k\(i)"),
                     "image_key": .string("img"), "extra": .number(1)])
        }
        guard case .array(let out) = AskOutputTrim.trim(.array(items)) else { return XCTFail("not an array") }
        XCTAssertEqual(out.count, 21)
        for (i, v) in out.prefix(20).enumerated() {
            XCTAssertEqual(v, .object(["title": .string("t\(i)"), "subtitle": .string("s"), "item_key": .string("k\(i)")]))
        }
        XCTAssertEqual(out.last, .object(["more": .number(5)]))

        XCTAssertEqual(AskOutputTrim.render(.failure("boom")), #"{"error":"boom"}"#)
    }

    func test_trimTopLevelObjectKeepsFieldsAndTrimsArrays() {
        let items: [JSONValue] = (0..<22).map { .object(["track": .string("t\($0)"), "image_key": .string("i")]) }
        let value = JSONValue.object(["zone": .string("Den"), "image_key": .string("i"), "items": .array(items)])
        guard case .object(let o) = AskOutputTrim.trim(value) else { return XCTFail("not an object") }
        XCTAssertEqual(o["zone"], .string("Den"))
        XCTAssertEqual(o["image_key"], .string("i"))
        let trimmed = o["items"]?.arrayValue ?? []
        XCTAssertEqual(trimmed.count, 21)
        XCTAssertEqual(trimmed.first, .object(["track": .string("t0")]))
        XCTAssertEqual(trimmed.last, .object(["more": .number(2)]))
    }

    func test_trimShortArraysAndScalarsUnchanged() {
        let small = JSONValue.array([.string("a"), .number(1)])
        XCTAssertEqual(AskOutputTrim.trim(small), small)
        XCTAssertEqual(AskOutputTrim.trim(.string("x")), .string("x"))
        XCTAssertEqual(AskOutputTrim.render(.json(.object(["ok": .bool(true)]))), #"{"ok":true}"#)
    }

    // MARK: titles and action lines

    func test_titlesLearnedFromAnyObject() throws {
        var titles = AskTitles()
        titles.learn(from: .object(["result": .object(["items": .array([
            .object(["title": .string("Crescent"), "item_key": .string("k2")]),
            .object(["title": .string("no key")]),
        ])])]))
        XCTAssertEqual(titles.title(forKey: "k2"), "Crescent")
        XCTAssertNil(titles.title(forKey: "k3"))
    }

    func test_actionLines() throws {
        var titles = AskTitles()
        let data = Data(#"{"items":[{"title":"A Love Supreme","item_key":"k1"}]}"#.utf8)
        titles.learn(from: try JSONDecoder().decode(JSONValue.self, from: data))

        XCTAssertEqual(
            AskActionLine.describe("play_browse_item", ["item_key": .string("k1"), "action": .string("play_now")],
                                   titles: titles, interruptsPlaying: true),
            "Play “A Love Supreme” now, replacing what's playing")
        XCTAssertEqual(
            AskActionLine.describe("play_browse_item", ["item_key": .string("k1"), "action": .string("play_now")],
                                   titles: titles, interruptsPlaying: false),
            "Play “A Love Supreme”")
        XCTAssertEqual(
            AskActionLine.describe("play", ["query": .string("Crescent"), "action": .string("queue_next")],
                                   titles: titles, interruptsPlaying: false),
            "Queue “Crescent” after the current track")
        XCTAssertEqual(
            AskActionLine.describe("set_volume", ["value": .number(30)], titles: titles, interruptsPlaying: false),
            "Set the volume to 30")
    }

    func test_actionLinesCoverEveryNamedCase() {
        var titles = AskTitles()
        titles.learnZone(id: "z2", name: "Kitchen")
        func line(_ n: String, _ a: [String: JSONValue] = [:]) -> String {
            AskActionLine.describe(n, a, titles: titles, interruptsPlaying: false)
        }
        XCTAssertEqual(line("play", ["query": .string("Blue"), "action": .string("add_to_queue")]),
                       "Add “Blue” to the end of the queue")
        XCTAssertEqual(line("play_browse_item", ["item_key": .string("kx"), "action": .string("start_radio")]),
                       "Start radio from “the selected item”")
        XCTAssertEqual(line("play", ["query": .string("Blue")]), "Play “Blue”")
        XCTAssertEqual(line("next"), "Skip to the next track")
        XCTAssertEqual(line("previous"), "Go back a track")
        XCTAssertEqual(line("seek", ["seconds": .number(75)]), "Jump to 1:15")
        XCTAssertEqual(line("seek", ["seconds": .number(5)]), "Jump to 0:05")
        XCTAssertEqual(line("adjust_volume", ["delta": .number(5)]), "Turn the volume up by 5")
        XCTAssertEqual(line("adjust_volume", ["delta": .number(-10)]), "Turn the volume down by 10")
        XCTAssertEqual(line("transfer_zone", ["from_zone_id": .string("z1"), "to_zone_id": .string("z2")]),
                       "Move playback to Kitchen")
        XCTAssertEqual(line("transfer_zone", ["to_zone_id": .string("z9")]), "Move playback to z9")
        XCTAssertEqual(line("hqplayer_set_filter", ["value": .number(3)]), "Hqplayer set filter")
        XCTAssertEqual(line("pause"), "Pause")
        XCTAssertEqual(line("mute", ["muted": .bool(true)]), "Mute")
        XCTAssertEqual(line("mute", ["muted": .bool(false)]), "Unmute")
        XCTAssertEqual(line("set_volume"), "Set volume")
    }

    func test_zoneNamesLearnedFromListZones() {
        var titles = AskTitles()
        titles.learn(from: .array([.object(["id": .string("z3"), "display_name": .string("Den"),
                                            "state": .string("playing")])]))
        XCTAssertEqual(
            AskActionLine.describe("transfer_zone", ["to_zone_id": .string("z3")], titles: titles,
                                   interruptsPlaying: true),
            "Move playback to Den")
    }

    // MARK: zone names in action lines

    private var twoZones: ZoneSnapshot {
        ZoneSnapshot(zones: [
            ZoneState(id: "z1", playing: true, outputs: [OutputState(id: "o1", volume: 40)]),
            ZoneState(id: "z2", playing: true, outputs: [OutputState(id: "o2", volume: 30)]),
        ], targetZone: "z1", hqplayerPlaying: false)
    }

    private var zoneTitles: AskTitles {
        var t = AskTitles()
        t.learnZone(id: "z1", name: "Den")
        t.learnZone(id: "z2", name: "Kitchen")
        return t
    }

    private func zoneLine(_ n: String, _ a: [String: JSONValue], interrupts: Bool = false) -> String {
        AskActionLine.describe(n, a, titles: zoneTitles, interruptsPlaying: interrupts, snapshot: twoZones)
    }

    func test_actionLineNamesAnotherZoneForPlayNow() {
        XCTAssertEqual(zoneLine("play", ["query": .string("Blue"), "action": .string("play_now"), "zone_id": .string("z2")],
                                interrupts: true),
                       "Play “Blue” now, replacing what's playing in Kitchen")
    }

    func test_actionLineNamesAnotherZoneForNext() {
        XCTAssertEqual(zoneLine("next", ["zone_id": .string("z2")]), "Skip to the next track in Kitchen")
    }

    func test_actionLineNamesTheZoneOfAnotherOutput() {
        XCTAssertEqual(zoneLine("set_volume", ["value": .number(20), "zone_id": .string("z1"), "output_id": .string("o2")]),
                       "Set the volume to 20 in Kitchen")
    }

    func test_actionLinePinnedZoneUnchanged() {
        XCTAssertEqual(zoneLine("next", ["zone_id": .string("z1")]), "Skip to the next track")
        XCTAssertEqual(zoneLine("set_volume", ["value": .number(20), "zone_id": .string("z1"), "output_id": .string("o1")]),
                       "Set the volume to 20")
        XCTAssertEqual(zoneLine("play", ["query": .string("Blue"), "zone_id": .string("z1")], interrupts: true),
                       "Play “Blue” now, replacing what's playing")
    }

    func test_actionLineUnknownZoneAndTransfer() {
        XCTAssertEqual(zoneLine("next", ["zone_id": .string("z9")]), "Skip to the next track in another zone")
        XCTAssertEqual(zoneLine("transfer_zone", ["from_zone_id": .string("z1"), "to_zone_id": .string("z2")]),
                       "Move playback to Kitchen")
        XCTAssertEqual(zoneLine("transfer_zone", ["from_zone_id": .string("z2"), "to_zone_id": .string("z1")]),
                       "Move playback from Kitchen to Den")
    }

    // MARK: output_ids

    func test_outputIdsNotInSnapshotHold() {
        let ledger = VolumeLedger()
        XCTAssertEqual(AskTools.kind("group_outputs", ["output_ids": .array([.string("o1"), .string("o9")])],
                                     in: twoZones, ledger: ledger), .interrupt)
        XCTAssertEqual(AskTools.kind("ungroup_outputs", ["output_ids": .array([.string("o9")])],
                                     in: twoZones, ledger: ledger), .interrupt)
    }
}
