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
        XCTAssertEqual(choice, AskPicks(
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

    private static let tooMany = "At most 25 picks, and at most 5 that aren't tracks."

    /// The first pick plays now; the rest are queued.
    private func set(tracks: Int, albums: Int = 0) -> [[String: Any]] {
        let picks = Array(repeating: ("track", "T"), count: tracks) + Array(repeating: ("album", "A"), count: albums)
        return picks.enumerated().map { i, p in pick(p.0, p.1, i == 0 ? "play_now" : "add_to_queue") }
    }

    func test_acceptsTenAndTwentyFiveTracks() throws {
        for n in [10, 25] {
            XCTAssertEqual(try AskChoose.parse(json(set(tracks: n))).get().picks.count, n)
        }
    }

    func test_rejectsMoreThanTwentyFivePicks() {
        XCTAssertEqual(error(json(set(tracks: 26))), Self.tooMany)
    }

    func test_acceptsTwentyTracksAndFiveAlbums() throws {
        XCTAssertEqual(try AskChoose.parse(json(set(tracks: 20, albums: 5))).get().picks.count, 25)
    }

    func test_rejectsMoreThanFivePicksThatArentTracks() {
        XCTAssertEqual(error(json(set(tracks: 0, albums: 6))), Self.tooMany)
        XCTAssertEqual(error(json(set(tracks: 3, albums: 6))), Self.tooMany)
        let playlists = Array(repeating: pick("playlist", "P", artist: nil, "add_to_queue"), count: 3)
        XCTAssertEqual(error(json(set(tracks: 0, albums: 3) + playlists)), Self.tooMany)
    }

    func test_picksDescriptionNamesBothCaps() throws {
        XCTAssertEqual(AskChoose.spec.parameters["properties"]?["picks"]?["description"]?.stringValue,
                       "0 to 25 picks in play order: up to 25 tracks, at most 5 of any other kind. Empty when nothing fits.")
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

    // Roon offers only Start Radio and Shuffle on an artist (checked live
    // 2026-12-22): queueing one always fails, so choose says so and the model
    // picks again.
    func test_rejectsQueueingAnArtist() {
        let message = "An artist can only play_now or start_radio. To queue an artist, queue one of their albums."
        for action in ["queue_next", "add_to_queue"] {
            XCTAssertEqual(error(json([pick("album"), pick("artist", "Kali Malone", artist: nil, action)])), message, action)
        }
    }

    func test_artistMayPlayNowOrStartRadio() throws {
        for action in ["play_now", "start_radio"] {
            let choice = try AskChoose.parse(json([pick("artist", "Kali Malone", artist: nil, action)])).get()
            XCTAssertEqual(choice.picks[0].kind, .artist, action)
        }
    }

    func test_actionDescriptionSaysArtistsAreNotQueued() throws {
        let items = try XCTUnwrap(AskChoose.spec.parameters["properties"]?["picks"]?["items"])
        XCTAssertEqual(items["properties"]?["action"]?["description"]?.stringValue,
                       "play_now and start_radio only on the first pick. An artist pick only plays now or starts radio: to queue an artist, queue one of their albums.")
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
        XCTAssertEqual(p["properties"]?["reply"]?["description"]?.stringValue,
                       "At most 300 characters: what ties the picks together, never their titles. Empty or a few words for one pick the user named.")
    }

    func test_emptyReplyIsAccepted() throws {
        let picks = try AskChoose.parse(#"{"picks":[{"kind":"album","title":"Kid A","artist":"Radiohead","action":"play_now"}],"reply":""}"#).get()
        XCTAssertEqual(picks.reply, "")
    }
}
