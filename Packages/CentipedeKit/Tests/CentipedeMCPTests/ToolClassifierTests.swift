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

    private func kind(_ name: String, _ args: [String: JSONValue] = [:], _ s: ZoneSnapshot? = nil) -> CallKind? {
        ToolClassifier.classify(name, args, in: s ?? snapshot())
    }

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
}
