import XCTest
@testable import CentipedeAsk
import CentipedeHub

/// centipede-yv5 / centipede-8vl: what ran reads in the past tense, and a
/// group's lead says how many.
final class AskActionLineTests: XCTestCase {
    /// A ran action with no lead (older data, a non-pick step) still reads
    /// as done: the plan's imperative turned to the past tense.
    func test_ranLineIsPastTense() {
        let ran = AskActionLine.ranLine
        XCTAssertEqual(ran("Queue “C” by J after the current track"), "Queued “C” by J after the current track")
        XCTAssertEqual(ran("Add “A” by Y to the end of the queue"), "Added “A” by Y to the end of the queue")
        XCTAssertEqual(ran("Play “P” by Y now, replacing what’s playing"), "Played “P” by Y, replacing what was playing")
        // Older builds wrote a straight apostrophe.
        XCTAssertEqual(ran("Play “P” by Y now, replacing what's playing"), "Played “P” by Y, replacing what was playing")
        XCTAssertEqual(ran("Play “P” by Y"), "Played “P” by Y")
        XCTAssertEqual(ran("Start radio from “Kali Malone”"), "Started radio from “Kali Malone”")
        XCTAssertEqual(ran("Set the volume to 40"), "Volume set to 40")
        // Already past tense, or a line it doesn't know: left alone.
        XCTAssertEqual(ran("Queued “C” after the current track"), "Queued “C” after the current track")
        XCTAssertEqual(ran("Something else"), "Something else")
        XCTAssertEqual(ran("Playlist shuffled"), "Playlist shuffled")
    }

    /// A group lead with its count: the number goes after the verb.
    func test_countedLead() {
        let counted: (String, Int) -> String = AskActionLine.counted
        XCTAssertEqual(counted("Added to the end of the queue", 2), "Added 2 to the end of the queue")
        XCTAssertEqual(counted("Queued after the current track", 3), "Queued 3 after the current track")
        XCTAssertEqual(counted("Played", 2), "Played 2")
        XCTAssertEqual(counted("Played, replacing what was playing", 2), "Played 2, replacing what was playing")
        XCTAssertEqual(counted("Add to the end of the queue", 24), "Add 24 to the end of the queue")
        // A lead that ends on its object has nowhere to put a count.
        XCTAssertEqual(counted("Started radio from", 2), "Started radio from")
    }

    /// centipede-4a1: a shared artist said once, after the count.
    func test_countedLeadByArtist() {
        func counted(_ lead: String, _ count: Int, _ artist: String?) -> String {
            AskActionLine.counted(lead, count, by: artist)
        }
        XCTAssertEqual(counted("Add to the end of the queue", 24, "John Coltrane"),
                       "Add 24 by John Coltrane to the end of the queue")
        XCTAssertEqual(counted("Added to the end of the queue", 24, "John Coltrane"),
                       "Added 24 by John Coltrane to the end of the queue")
        XCTAssertEqual(counted("Played, replacing what was playing", 2, "Y"), "Played 2 by Y, replacing what was playing")
        XCTAssertEqual(counted("Played", 2, "Y"), "Played 2 by Y")
        XCTAssertEqual(counted("Added to the end of the queue", 2, nil), "Added 2 to the end of the queue")
        XCTAssertEqual(counted("Started radio from", 2, "Y"), "Started radio from")
        XCTAssertFalse(AskActionLine.takesCount("Started radio from"))
        XCTAssertTrue(AskActionLine.takesCount("Added to the end of the queue"))
    }

    /// centipede-8eu: "N of M" in the same place as a count.
    func test_countedOfTotal() {
        XCTAssertEqual(AskActionLine.counted("Added to the end of the queue", 2, of: 3),
                       "Added 2 of 3 to the end of the queue")
        XCTAssertEqual(AskActionLine.counted("Queued after the current track", 1, of: 4),
                       "Queued 1 of 4 after the current track")
        XCTAssertEqual(AskActionLine.counted("Played", 1, of: 2), "Played 1 of 2")
        XCTAssertNil(AskActionLine.counted("Started radio from", 1, of: 2))
    }

    /// Our own wording uses curly apostrophes (’), like the curly quotes.
    func test_curlyApostrophes() {
        let pick = AskPick(kind: .album, title: "A", artist: "Y", action: .playNow)
        XCTAssertEqual(AskActionLine.line(pick, replacing: true), "Play “A” by Y now, replacing what’s playing")
        XCTAssertEqual(AskActionLine.lead(.playNow, replacing: true, state: .pending), "Play now, replacing what’s playing")
        XCTAssertFalse(AskTrail.line(forTool: "recent_history").contains("'"))
        XCTAssertFalse(AskTrail.doneLine(forTool: "recent_history").contains("'"))
        for code in [AskErrorCode.notSignedIn, .planUnavailable, .planLimit, .notEligible, .unsupported, .network,
                     .timeout, .model] {
            XCTAssertFalse(AskWording.text(for: code).contains("'"), "\(code)")
        }
    }
}
