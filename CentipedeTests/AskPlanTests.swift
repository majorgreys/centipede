import XCTest
@testable import CentipedeUITestHost  // fixture host (same Centipede/ sources); see project.yml
import CentipedeAsk
import CentipedeHub

/// A waiting plan's lead, count summary and expiry countdown
/// (centipede-kh3, centipede-4z0, centipede-064).
final class AskPlanTests: XCTestCase {
    private func plan(lines: [String], parts: [AskLineParts]? = nil) -> AskPending {
        AskPending(id: "p", lines: lines, canQueue: true, expiresInSec: 120, hasPlay: true, parts: parts)
    }

    private func longPlan(_ count: Int, withParts: Bool = true) -> AskPending {
        let parts = [AskLineParts(lead: "Play now, replacing what's playing", subject: "“P” by Y")]
            + (1..<count).map { AskLineParts(lead: "Add to the end of the queue", subject: "“T\($0)” by Y") }
        let lines = ["Play “P” by Y now, replacing what's playing"]
            + (1..<count).map { "Add “T\($0)” by Y to the end of the queue" }
        return plan(lines: lines, parts: withParts ? parts : nil)
    }

    func test_lead() {
        XCTAssertEqual(AskPlan.lead, "Waiting for your OK")
        XCTAssertEqual(AskPlan.rowCap, 5)
    }

    /// Only past 5 lines, from the parts (else the lines); nil when any
    /// line can't be counted.
    func test_summary() {
        XCTAssertEqual(AskPlan.summary(longPlan(25)), "Play 1 now · queue 24")
        XCTAssertEqual(AskPlan.summary(longPlan(25, withParts: false)), "Play 1 now · queue 24")
        XCTAssertNil(AskPlan.summary(longPlan(5)), "5 lines fit: no summary")
        XCTAssertEqual(AskPlan.summary(longPlan(6)), "Play 1 now · queue 5")

        let queueOnly = plan(lines: (0..<6).map { "Queue “T\($0)” after the current track" })
        XCTAssertEqual(AskPlan.summary(queueOnly), "Queue 6")
        let radio = plan(lines: (0..<5).map { "Add “T\($0)” to the end of the queue" } + ["Start radio from “R”"])
        XCTAssertEqual(AskPlan.summary(radio), "Queue 5 · start radio")
        let radios = plan(lines: (0..<4).map { "Add “T\($0)” to the end of the queue" }
                          + ["Start radio from “R”", "Start radio from “S”"])
        XCTAssertEqual(AskPlan.summary(radios), "Queue 4 · start 2 radios")
        let plainPlay = plan(lines: ["Play “P”"] + (0..<5).map { "Add “T\($0)” to the end of the queue" },
                             parts: [AskLineParts(lead: "Play", subject: "“P”")]
                                 + (0..<5).map { AskLineParts(lead: "Add to the end of the queue", subject: "“T\($0)”") })
        XCTAssertEqual(AskPlan.summary(plainPlay), "Play 1 now · queue 5")
        let playlist = plan(lines: (0..<5).map { "Add “T\($0)” to the end of the queue" } + ["Playlist shuffle"])
        XCTAssertNil(AskPlan.summary(playlist), "only “Play ” or “Play” counts as a play")

        let unknown = plan(lines: (0..<5).map { "Add “T\($0)” to the end of the queue" } + ["Set the volume to 40"])
        XCTAssertNil(AskPlan.summary(unknown), "a line it can't count: no summary")
    }

    /// Whole seconds left, rounded up, never below 0.
    func test_secondsLeft() {
        let start = Date(timeIntervalSinceReferenceDate: 1000)
        XCTAssertEqual(AskPlan.secondsLeft(shownAt: start, expiresInSec: 120, now: start), 120)
        XCTAssertEqual(AskPlan.secondsLeft(shownAt: start, expiresInSec: 120, now: start + 90), 30)
        XCTAssertEqual(AskPlan.secondsLeft(shownAt: start, expiresInSec: 120, now: start + 100.4), 20)
        XCTAssertEqual(AskPlan.secondsLeft(shownAt: start, expiresInSec: 120, now: start + 120), 0)
        XCTAssertEqual(AskPlan.secondsLeft(shownAt: start, expiresInSec: 120, now: start + 500), 0)
    }

    /// Nothing until 30 s are left, then m:ss.
    func test_countdown() {
        XCTAssertNil(AskPlan.countdown(secondsLeft: 120))
        XCTAssertNil(AskPlan.countdown(secondsLeft: 31))
        XCTAssertEqual(AskPlan.countdown(secondsLeft: 30), "Expires in 0:30")
        XCTAssertEqual(AskPlan.countdown(secondsLeft: 24), "Expires in 0:24")
        XCTAssertEqual(AskPlan.countdown(secondsLeft: 5), "Expires in 0:05")
        XCTAssertEqual(AskPlan.countdown(secondsLeft: 1), "Expires in 0:01")
        XCTAssertEqual(AskPlan.countdown(secondsLeft: 0), "Expired")
        XCTAssertEqual(AskPlan.countdown(secondsLeft: -3), "Expired")
    }
}
