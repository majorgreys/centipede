import XCTest
import CentipedeCore
@testable import CentipedeTools

final class ToolClassifierTests: XCTestCase {
    private func snapshot(z1Playing: Bool = true, hq: Bool = false) -> ZoneSnapshot {
        ZoneSnapshot(
            zones: [
                ZoneState(id: "z1", playing: z1Playing, outputs: [OutputState(id: "o1", volume: 40)]),
                ZoneState(id: "z2", playing: false, outputs: [OutputState(id: "o2", volume: 30)]),
            ],
            targetZone: "z1", hqplayerPlaying: hq)
    }

    private func kind(
        _ name: String, _ args: [String: JSONValue] = [:], _ s: ZoneSnapshot? = nil,
        ledger: VolumeLedger = VolumeLedger()
    ) -> CallKind? {
        ToolClassifier.classify(name, args, in: s ?? snapshot(), ledger: ledger)
    }

    private func adjust(_ d: Int) -> [String: JSONValue] { ["delta": .number(Double(d)), "output_id": .string("o1")] }
    private func setVolume(_ v: Int) -> [String: JSONValue] { ["value": .number(Double(v)), "output_id": .string("o1")] }

    func test_everyCatalogToolIsClassified() {
        for tool in ToolCatalog.all {
            XCTAssertNotNil(kind(tool.name), "\(tool.name) is not classified")
        }
    }

    func test_reads() {
        for name in ["search", "get_queue", "hqplayer_list_filters"] {
            XCTAssertEqual(kind(name), .read, name)
        }
    }

    func test_playActionDecides() {
        XCTAssertEqual(kind("play", ["action": .string("queue_next")]), .change)
        XCTAssertEqual(kind("play", ["action": .string("add_to_queue")]), .change)
        XCTAssertEqual(kind("play", ["action": .string("play_now")]), .interrupt)
        XCTAssertEqual(kind("play", [:]), .interrupt)
        XCTAssertEqual(kind("play_browse_item", ["action": .string("bogus")]), .interrupt)
        XCTAssertEqual(kind("play", ["action": .string("play_now"), "zone_id": .string("z2")]), .change)
    }

    func test_volumeWindow() {
        XCTAssertEqual(kind("set_volume", ["value": .number(50), "output_id": .string("o1")]), .change)
        XCTAssertEqual(kind("set_volume", ["value": .number(51), "output_id": .string("o1")]), .interrupt)
        XCTAssertEqual(kind("adjust_volume", ["delta": .number(-11), "output_id": .string("o1")]), .interrupt)
        XCTAssertEqual(kind("adjust_volume", ["delta": .number(-10), "output_id": .string("o1")]), .change)
        XCTAssertEqual(kind("set_volume", ["value": .number(90), "output_id": .string("o2")]), .change)
        XCTAssertEqual(kind("set_volume", ["value": .number(41), "output_id": .string("nope")]), .interrupt)
    }

    func test_transferAndGroupUseBothEnds() {
        let transfer: [String: JSONValue] = ["from_zone_id": .string("z2"), "to_zone_id": .string("z1")]
        XCTAssertEqual(kind("transfer_zone", transfer), .interrupt)
        XCTAssertEqual(kind("transfer_zone", transfer, snapshot(z1Playing: false)), .change)
        XCTAssertEqual(kind("group_outputs", ["output_ids": .array([.string("o2")])]), .change)
        XCTAssertEqual(kind("group_outputs", ["output_ids": .array([.string("o1"), .string("o2")])]), .interrupt)
    }

    func test_hqplayerUsesItsOwnState() {
        XCTAssertEqual(kind("hqplayer_play", [:], snapshot(hq: true)), .interrupt)
        XCTAssertEqual(kind("hqplayer_play", [:], snapshot(hq: false)), .change)
        XCTAssertEqual(kind("hqplayer_pause", [:], snapshot(hq: true)), .change)
    }

    func test_unknownTool() {
        XCTAssertNil(kind("nope"))
    }

    func test_readOnlyFlagMatchesRead() {
        for tool in ToolCatalog.all {
            let k = kind(tool.name)
            if tool.readOnly { XCTAssertEqual(k, .read, tool.name) } else { XCTAssertNotEqual(k, .read, tool.name) }
        }
    }

    func test_ledgerCatchesRepeatedSteps() {
        let s = snapshot()
        var ledger = VolumeLedger()
        XCTAssertEqual(kind("adjust_volume", adjust(10), s, ledger: ledger), .change)
        ledger.record(name: "adjust_volume", args: adjust(10), in: s)
        XCTAssertEqual(kind("adjust_volume", adjust(10), s, ledger: ledger), .interrupt)
    }

    func test_ledgerNetsOutOppositeSteps() {
        let s = snapshot()
        var ledger = VolumeLedger()
        ledger.record(name: "adjust_volume", args: adjust(10), in: s)
        XCTAssertEqual(kind("adjust_volume", adjust(-10), s, ledger: ledger), .change)
        ledger.record(name: "adjust_volume", args: adjust(-10), in: s)
        XCTAssertEqual(kind("adjust_volume", adjust(10), s, ledger: ledger), .change)
    }

    func test_ledgerAbsoluteThenRelative() {
        let s = snapshot()
        var ledger = VolumeLedger()
        XCTAssertEqual(kind("set_volume", setVolume(48), s, ledger: ledger), .change)
        ledger.record(name: "set_volume", args: setVolume(48), in: s)
        XCTAssertEqual(kind("adjust_volume", adjust(5), s, ledger: ledger), .interrupt)
        // A later absolute call replaces the earlier entry.
        ledger.record(name: "set_volume", args: setVolume(40), in: s)
        XCTAssertEqual(kind("adjust_volume", adjust(5), s, ledger: ledger), .change)
    }

    func test_ledgerIsPerOutputAndIgnoresOtherTools() {
        let s = snapshot()
        var ledger = VolumeLedger()
        ledger.record(name: "adjust_volume", args: adjust(10), in: s)
        ledger.record(name: "pause", args: [:], in: s)
        XCTAssertEqual(kind("adjust_volume", ["delta": .number(10), "output_id": .string("o2")], s, ledger: ledger), .change)
    }

    func test_zoneInterruptsDependOnPlaying() {
        for name in ["next", "previous", "seek", "play_from_queue"] {
            XCTAssertEqual(kind(name), .interrupt, name)
            XCTAssertEqual(kind(name, [:], snapshot(z1Playing: false)), .change, name)
        }
        XCTAssertEqual(kind("play", ["action": .string("start_radio")]), .interrupt)
        XCTAssertEqual(kind("ungroup_outputs", ["output_ids": .array([.string("o1")])]), .interrupt)
        XCTAssertEqual(kind("ungroup_outputs", ["output_ids": .array([.string("o2")])]), .change)
        XCTAssertEqual(kind("pause", [:], snapshot()), .change)
    }

    func test_missingVolumeArgumentIsNotAChange() {
        XCTAssertEqual(kind("set_volume", ["output_id": .string("o1")]), .interrupt)
        XCTAssertEqual(kind("adjust_volume", ["output_id": .string("o1")]), .interrupt)
        XCTAssertEqual(kind("set_volume", ["output_id": .string("o2")]), .change)
    }

    func test_noTargetZoneUsesAnyPlayingZone() {
        var s = snapshot()
        s.targetZone = nil
        XCTAssertEqual(kind("next", [:], s), .interrupt)
        XCTAssertEqual(kind("play", [:], s), .interrupt)
        s.zones[0].playing = false
        XCTAssertEqual(kind("next", [:], s), .change)
    }
}
