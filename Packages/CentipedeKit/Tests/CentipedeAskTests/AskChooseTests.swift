import XCTest
import CentipedeCore
import CentipedeHub
@testable import CentipedeAsk

final class AskChooseTests: XCTestCase {
    private func pick(_ kind: String = "album", _ title: String = "Burning Song", artist: String? = "Kali Malone",
                      _ action: String = "play_now") -> [String: Any] {
        ["kind": kind, "title": title, "artist": artist.map { $0 as Any } ?? NSNull(), "action": action]
    }

    private func json(_ picks: [[String: Any]], reply: String = "Burning Song, Kali Malone's newest.") -> String {
        let data = try! JSONSerialization.data(withJSONObject: ["picks": picks, "reply": reply])
        return String(decoding: data, as: UTF8.self)
    }

    private func error(_ arguments: String) -> String? {
        if case .failure(let e) = AskChoose.parse(arguments) { return e.message }
        return nil
    }

    func test_parsesValidChoice() throws {
        let choice = try AskChoose.parse(json([pick()])).get()
        XCTAssertEqual(choice, AskChoice(
            picks: [AskPick(kind: .album, title: "Burning Song", artist: "Kali Malone", action: .playNow)],
            reply: "Burning Song, Kali Malone's newest."))
    }

    func test_emptyPicksIsValid() throws {
        let choice = try AskChoose.parse(json([], reply: "Nothing fits.")).get()
        XCTAssertEqual(choice.picks, [])
        XCTAssertEqual(choice.reply, "Nothing fits.")
    }

    func test_nullArtistAllowed() throws {
        let choice = try AskChoose.parse(json([pick("playlist", "Running", artist: nil)])).get()
        XCTAssertNil(choice.picks[0].artist)
        XCTAssertEqual(choice.picks[0].kind, .playlist)
    }

    func test_titleAndReplyAreTrimmed() throws {
        let choice = try AskChoose.parse(json([pick("album", "  Kid A ")], reply: " ok ")).get()
        XCTAssertEqual(choice.picks[0].title, "Kid A")
        XCTAssertEqual(choice.reply, "ok")
    }

    func test_rejectsMoreThanFivePicks() {
        let picks = [pick()] + Array(repeating: pick("album", "X", "add_to_queue"), count: 5)
        XCTAssertEqual(error(json(picks)), "At most 5 picks.")
    }

    func test_rejectsPlayNowNotFirst() {
        XCTAssertEqual(error(json([pick("album", "A", "add_to_queue"), pick("album", "B", "play_now")])),
                       "play_now and start_radio only on the first pick.")
    }

    func test_rejectsStartRadioNotFirst() {
        XCTAssertEqual(error(json([pick("album", "A", "queue_next"), pick("artist", "B", artist: nil, "start_radio")])),
                       "play_now and start_radio only on the first pick.")
    }

    func test_rejectsTwoPlayNow() {
        XCTAssertEqual(error(json([pick("album", "A"), pick("album", "B")])),
                       "play_now and start_radio only on the first pick.")
    }

    func test_rejectsEmptyOrLongTitle() {
        XCTAssertEqual(error(json([pick("album", "   ")])), "Every pick needs a title of 1 to 200 characters.")
        XCTAssertEqual(error(json([pick("album", String(repeating: "a", count: 201))])),
                       "Every pick needs a title of 1 to 200 characters.")
        XCTAssertNotNil(try? AskChoose.parse(json([pick("album", String(repeating: "a", count: 200))])).get())
    }

    func test_rejectsLongReply() {
        XCTAssertEqual(error(json([pick()], reply: String(repeating: "r", count: 301))),
                       "The reply must be at most 300 characters.")
        XCTAssertNotNil(try? AskChoose.parse(json([pick()], reply: String(repeating: "r", count: 300))).get())
    }

    func test_rejectsUnknownKindOrAction() {
        XCTAssertEqual(error(json([pick("podcast")])), "Unknown kind: podcast.")
        XCTAssertEqual(error(json([pick("album", "A", "shuffle")])), "Unknown action: shuffle.")
    }

    func test_rejectsBadJSON() {
        XCTAssertEqual(error("{not json"), "choose needs picks and a reply.")
        XCTAssertEqual(error(#"{"picks": []}"#), "choose needs picks and a reply.")
    }

    func test_specIsStrictAndMatchesRefinedSchema() throws {
        let spec = AskChoose.spec
        XCTAssertEqual(spec.name, "choose")
        XCTAssertEqual(spec.description, "Finish: say what to play and how. Call it once.")
        XCTAssertTrue(spec.strict)
        let p = spec.parameters
        XCTAssertEqual(p["required"], JSONValue.array([.string("picks"), .string("reply")]))
        XCTAssertEqual(p["additionalProperties"], JSONValue.bool(false))
        let items = try XCTUnwrap(p["properties"]?["picks"]?["items"])
        XCTAssertEqual(items["required"], JSONValue.array(["kind", "title", "artist", "action"].map { .string($0) }))
        XCTAssertEqual(items["additionalProperties"], JSONValue.bool(false))
        XCTAssertEqual(items["properties"]?["kind"]?["enum"],
                       .array(["album", "track", "artist", "playlist"].map { .string($0) }))
        XCTAssertEqual(items["properties"]?["action"]?["enum"],
                       .array(["play_now", "queue_next", "add_to_queue", "start_radio"].map { .string($0) }))
        XCTAssertEqual(items["properties"]?["artist"]?["type"], JSONValue.array([.string("string"), .string("null")]))
    }
}
