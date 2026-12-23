import XCTest
@testable import CentipedeAsk

/// centipede-yv5 / centipede-8vl: what ran reads in the past tense, and a
/// group's lead says how many.
final class AskActionLineTests: XCTestCase {
    /// A ran action with no lead (older data, a non-pick step) still reads
    /// as done: the plan's imperative turned to the past tense.
    func test_ranLineIsPastTense() {
        let ran = AskActionLine.ranLine
        XCTAssertEqual(ran("Queue “C” by J after the current track"), "Queued “C” by J after the current track")
        XCTAssertEqual(ran("Add “A” by Y to the end of the queue"), "Added “A” by Y to the end of the queue")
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
        let counted = AskActionLine.counted
        XCTAssertEqual(counted("Added to the end of the queue", 2), "Added 2 to the end of the queue")
        XCTAssertEqual(counted("Queued after the current track", 3), "Queued 3 after the current track")
        XCTAssertEqual(counted("Played", 2), "Played 2")
        XCTAssertEqual(counted("Played, replacing what was playing", 2), "Played 2, replacing what was playing")
        XCTAssertEqual(counted("Add to the end of the queue", 24), "Add 24 to the end of the queue")
        // A lead that ends on its object has nowhere to put a count.
        XCTAssertEqual(counted("Started radio from", 2), "Started radio from")
    }
}
