import XCTest
import CentipedeHub
@testable import CentipedeAsk

final class AskFirstMessageTests: XCTestCase {
    private let zoneId = "1601d935088f5a8521851f0b72f30228de66"
    private let today: Date = {
        var c = DateComponents(); c.year = 2026; c.month = 12; c.day = 22; c.hour = 12
        return Calendar.current.date(from: c)!
    }()

    private func zones(playing: ZoneNowPlaying? = ZoneNowPlaying(
        track: "Lover Girl", artist: "Laufey", album: "A Matter of Time"), state: String = "playing") -> [ZoneInfo] {
        [ZoneInfo(id: zoneId, displayName: "HQPlayer", state: state, outputs: [], nowPlaying: playing)]
    }

    private func entry(_ track: String, _ artist: String = "Laufey", _ album: String = "A Matter of Time") -> QueueEntry {
        QueueEntry(track: track, artist: artist, album: album)
    }

    private func build(zones: [ZoneInfo]?, queue: QueueList?, moods: [String] = [], ask: String = "x") -> String {
        AskFirstMessage.build(zones: zones, queue: queue, zone: zoneId, today: today, moods: moods, ask: ask)
    }

    func test_fullMessage() {
        let queue = QueueList(items: [entry("Lover Girl"), entry("Snow White"), entry("Carousel", "Laufey", "Bewitched")])
        XCTAssertEqual(build(zones: zones(), queue: queue), """
            Today: 2026-12-22
            Zone: HQPlayer, playing
            Now playing: Lover Girl — Laufey — A Matter of Time
            Up next: Snow White — Laufey; Carousel — Laufey

            Ask: x
            """)
    }

    func test_upNextSameAlbumMarker() {
        let queue = QueueList(items: [entry("Lover Girl"), entry("Snow White"), entry("Castle in Hollywood")])
        XCTAssertTrue(build(zones: zones(), queue: queue)
            .contains("\nUp next (same album): Snow White — Laufey; Castle in Hollywood — Laufey\n"))
    }

    func test_nothingPlaying() {
        let message = build(zones: zones(playing: nil, state: "stopped"), queue: QueueList(items: []))
        XCTAssertTrue(message.contains("\nZone: HQPlayer, stopped\nNow playing: nothing\nUp next: nothing\n"), message)
    }

    func test_moodsLineOnlyWithMoods() {
        XCTAssertFalse(build(zones: zones(), queue: nil).contains("Moods:"))
        XCTAssertTrue(build(zones: zones(), queue: nil, moods: ["focus", "late night"])
            .contains("\nMoods: focus, late night\n"))
    }

    func test_noZoneIdInMessage() {
        XCTAssertFalse(build(zones: zones(), queue: QueueList(items: [entry("Snow White")])).contains(zoneId))
    }

    func test_queueStartsWithPlayingTrackIsSkipped() {
        let message = build(zones: zones(), queue: QueueList(items: [entry("Lover Girl")]))
        XCTAssertTrue(message.contains("\nUp next: nothing\n"), message)
    }

    func test_upNextCappedAtFive() {
        let queue = QueueList(items: (1...8).map { entry("T\($0)", "A", "Other") })
        XCTAssertTrue(build(zones: zones(), queue: queue)
            .contains("\nUp next: T1 — A; T2 — A; T3 — A; T4 — A; T5 — A\n"))
    }

    func test_unknownZoneStillNamesAsk() {
        let message = build(zones: nil, queue: nil, ask: "play Kid A")
        XCTAssertTrue(message.hasPrefix("Today: 2026-12-22\n"))
        XCTAssertTrue(message.hasSuffix("\n\nAsk: play Kid A"))
        XCTAssertFalse(message.contains(zoneId))
    }

    func test_instructionsAreTheRefinedText() {
        XCTAssertTrue(AskInstructions.text.hasPrefix("You pick music for Centipede, a Roon remote."))
        XCTAssertTrue(AskInstructions.text.contains("Call `choose` straight away, with no other tool"))
        XCTAssertTrue(AskInstructions.text.contains("An artist can only play now or start radio; to queue an artist, queue one of their albums."))
        XCTAssertTrue(AskInstructions.text.contains("When the ask says songs or tracks, or names a song, give one track pick per song."))
        XCTAssertTrue(AskInstructions.text.contains("When it names a count of songs (\"10 songs\"), make exactly that many track picks, up to 25; when it asks for songs or tracks with no count, make 10."))
        XCTAssertTrue(AskInstructions.text.contains("Pick an album when the ask is for an album or a record, or to queue an artist."))
        XCTAssertTrue(AskInstructions.text.contains("When the ask names no count and no kind and is more than an artist's name (\"late Coltrane\", \"something calmer\"), pick one album."))
        XCTAssertTrue(AskInstructions.text.contains("Pick an artist when the ask is just an artist's name (\"play Miles Davis\") or an artist in general"))
        XCTAssertFalse(AskInstructions.text.contains("Pick an album only when"))
        XCTAssertFalse(AskInstructions.text.contains("Pick an album unless"))
        XCTAssertEqual(AskInstructions.namespace, "centipede")
        XCTAssertEqual(AskInstructions.namespaceDescription, "Find music in Roon and choose what to play.")
    }

    func test_instructionsPickAVariedSetThatFlows() {
        let text = AskInstructions.text
        XCTAssertTrue(text.contains("Use the original studio recording's title, not a live, remix or remaster title, unless the ask wants another version."))
        XCTAssertTrue(text.contains("use at most two songs by one artist unless the ask names the artist"))
        XCTAssertTrue(text.contains("spread them across the years and sub-styles the ask allows"))
        XCTAssertTrue(text.contains("Don't pick anything in Up next."))
        XCTAssertTrue(text.contains("deeper cuts"))
        XCTAssertTrue(text.contains("When the ask describes a person or an occasion, choose for them, not from the user's history."))
        XCTAssertTrue(text.contains("Order the set so it flows: open strong, keep neighbours close in tempo and mood, and never put two songs by one artist next to each other."))
        XCTAssertTrue(text.contains("For \"play\" with several songs, the first pick is play_now and the rest are add_to_queue."))
        XCTAssertTrue(text.contains("list them in the order they should play"))
        // Not yet: Recently played is centipede-r8e, spares centipede-2ab.
        XCTAssertFalse(text.contains("Recently played"))
        XCTAssertFalse(text.lowercased().contains("spare"))
    }

    func test_instructionsLookAtListeningForATasteAsk() {
        XCTAssertTrue(AskInstructions.text.contains("For an ask that leans on the user's taste (\"my kind of\", \"something I'd like\"), look at their listening first: `recent_history`, or `listens_top` when it's offered."))
        let offered = Set(AskTools.offered(configDir: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString), moods: []).map(\.spec.name))
        XCTAssertTrue(offered.contains("recent_history"))
    }

    func test_instructionsReplyDoesNotRestateThePicks() {
        let text = AskInstructions.text
        XCTAssertTrue(text.contains("Centipede shows every pick and what it does with it, so `reply` never lists the titles or says \"playing\" or \"queued\"."))
        XCTAssertTrue(text.contains("In one short sentence, say what ties the picks together or why they fit the ask."))
        XCTAssertTrue(text.contains("For a single pick the user named (an artist, album or track), leave `reply` empty or use a few words."))
        XCTAssertTrue(text.contains("If nothing fits, or the ask isn't about choosing music, call `choose` with no picks and say so in `reply`."))
        XCTAssertFalse(text.contains("name what you picked"))
    }

    func test_instructionsStayTight() {
        // 2,402 characters before the picking rules; at most ~60% more.
        XCTAssertLessThanOrEqual(AskInstructions.text.count, 3_850)
    }
}
