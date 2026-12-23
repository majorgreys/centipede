import XCTest
@testable import CentipedeAsk

final class AskTrailTests: XCTestCase {
    func test_lineWording() {
        XCTAssertEqual(AskTrail.line(forTool: "search"), "Searching Roon")
        XCTAssertEqual(AskTrail.line(forTool: "library_artist"), "Looking in your library")
        XCTAssertEqual(AskTrail.line(forTool: "library_album"), "Looking in your library")
        XCTAssertEqual(AskTrail.line(forTool: "library_random"), "Picking from your library")
        XCTAssertEqual(AskTrail.line(forTool: "recent_history"), "Checking what you've played")
        XCTAssertEqual(AskTrail.line(forTool: "list_playlists"), "Reading your playlists")
        XCTAssertEqual(AskTrail.line(forTool: "listens_top_artists"), "Checking your listening stats")
        XCTAssertEqual(AskTrail.line(forTool: "zzz"), "Looking something up")
    }

    /// A confirmed plan's run is marked by a flag, not by its wording.
    func test_confirmingSetsTheFlag() {
        var trail = AskTrail()
        XCTAssertFalse(trail.isConfirming)
        trail.choosing()
        XCTAssertFalse(trail.isConfirming)
        trail.confirming(queue: false)
        XCTAssertTrue(trail.isConfirming)
        var queue = AskTrail()
        queue.confirming(queue: true)
        XCTAssertTrue(queue.isConfirming)
    }

    func test_startsThinking() {
        let trail = AskTrail()
        XCTAssertEqual(trail.current, "Thinking…")
        XCTAssertEqual(trail.done, [])
    }

    func test_stepThenThinking() {
        var trail = AskTrail()
        trail.toolStarted("search")
        XCTAssertEqual(trail.current, "Searching Roon")
        trail.toolEnded("search")
        XCTAssertEqual(trail.done, ["Searching Roon"])
        XCTAssertEqual(trail.current, "Thinking…")
    }

    func test_sameLineMerges() {
        var trail = AskTrail()
        trail.toolStarted("library_artist")
        trail.toolEnded("library_artist")
        trail.toolStarted("library_album")
        XCTAssertEqual(trail.done, [])
        XCTAssertEqual(trail.current, "Looking in your library")
        trail.toolEnded("library_album")
        XCTAssertEqual(trail.done, ["Looking in your library"])
    }

    func test_finishedClearsCurrentStep() {
        var trail = AskTrail()
        trail.toolStarted("search")
        trail.toolEnded("search")
        trail.choosing()
        XCTAssertEqual(trail.current, "Choosing what to play…")
        trail.finish()
        XCTAssertNil(trail.current)
        XCTAssertEqual(trail.done, ["Searching Roon"])
    }
}
