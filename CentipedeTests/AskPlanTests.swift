import XCTest
@testable import CentipedeUITestHost  // fixture host (same Centipede/ sources); see project.yml
import CentipedeAsk
import CentipedeHub

/// A waiting plan's lead, what Queue instead does and the expiry countdown
/// (centipede-kh3, centipede-am1, centipede-064).
final class AskPlanTests: XCTestCase {
    private func plan(lines: [String], parts: [AskLineParts]? = nil) -> AskPending {
        AskPending(id: "p", lines: lines, canQueue: true, expiresInSec: 120, hasPlay: true, parts: parts)
    }

    private func longPlan(_ count: Int, withParts: Bool = true) -> AskPending {
        let parts = [AskLineParts(lead: "Play now, replacing what’s playing", subject: "“P” by Y")]
            + (1..<count).map { AskLineParts(lead: "Add to the end of the queue", subject: "“T\($0)” by Y") }
        let lines = ["Play “P” by Y now, replacing what’s playing"]
            + (1..<count).map { "Add “T\($0)” by Y to the end of the queue" }
        return plan(lines: lines, parts: withParts ? parts : nil)
    }

    func test_lead() {
        XCTAssertEqual(AskPlan.lead, "Waiting for your OK")
        XCTAssertEqual(AskPlan.rowCap, 5)
    }

    /// What Queue instead does (centipede-am1): the play-now pick is queued
    /// after this track, named by its title from the plan's parts; "it"
    /// when the plan has no title for it.
    func test_queueInsteadHelp() {
        let picks = [AskPick(kind: .album, title: "A Love Supreme", artist: "John Coltrane", action: .playNow),
                     AskPick(kind: .album, title: "Crescent", artist: "John Coltrane", action: .addToQueue)]
        let real = plan(lines: picks.enumerated().map { i, p in AskActionLine.line(p, replacing: i == 0) },
                        parts: picks.enumerated().map { i, p in AskActionLine.parts(p, replacing: i == 0) })
        XCTAssertEqual(AskPlan.queueInsteadHelp(real),
                       "Queues “A Love Supreme” after this track instead of playing it now.")

        // No title in the parts (older builds): the subject.
        XCTAssertEqual(AskPlan.queueInsteadHelp(longPlan(25)),
                       "Queues “P” by Y after this track instead of playing it now.")
        // No parts: no title known.
        XCTAssertEqual(AskPlan.queueInsteadHelp(longPlan(6, withParts: false)),
                       "Queues it after this track instead of playing it now.")
        XCTAssertEqual(AskPlan.queueInsteadHelp(plan(lines: ["Add “T” to the end of the queue"],
                                                     parts: [AskLineParts(lead: "Add to the end of the queue",
                                                                          subject: "“T”", title: "T")])),
                       "Queues it after this track instead of playing it now.", "no play-now line in the parts")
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

    /// A reply that only echoes the ask (normalised: lowercase, letters,
    /// digits and spaces, whitespace collapsed; whole words; a reply
    /// containing the ask adds at most 3 words).
    func test_replyEchoesAsk() {
        XCTAssertTrue(AskPlan.replyEchoesAsk("A long evening of Coltrane.", ask: "Play a long evening of Coltrane"))
        XCTAssertTrue(AskPlan.replyEchoesAsk("Play a long   evening of Coltrane!", ask: "a long evening of coltrane"))
        XCTAssertTrue(AskPlan.replyEchoesAsk("Coltrane", ask: "Play Coltrane, please"))
        XCTAssertTrue(AskPlan.replyEchoesAsk("…", ask: "Play Coltrane"), "nothing to say")
        XCTAssertFalse(AskPlan.replyEchoesAsk("Here are 25 Coltrane records for the evening.",
                                              ask: "Play a long evening of Coltrane"))
        XCTAssertFalse(AskPlan.replyEchoesAsk("Queued Crescent.", ask: "🎷"), "an ask with no words echoes nothing")
        XCTAssertFalse(AskPlan.replyEchoesAsk("No.", ask: "play something not too noisy"), "whole words only")
        XCTAssertFalse(AskPlan.replyEchoesAsk("I couldn't find Kind of Blue, so I picked Sketches of Spain",
                                              ask: "Kind of Blue"), "a reply that says more than the ask")
        XCTAssertTrue(AskPlan.replyEchoesAsk("Here is Kind of Blue", ask: "Kind of Blue"), "3 words more: an echo")
        XCTAssertFalse(AskPlan.replyEchoesAsk("Here is Kind of Blue again now", ask: "Kind of Blue"), "5 more: not")
    }

    /// The countdown is on the Cancel button: "Cancel" until 30 s are
    /// left, then "Cancel (m:ss)", and "Cancel" again at 0 (or with no clock).
    func test_cancelLabel() {
        XCTAssertEqual(AskPlan.cancelLabel(secondsLeft: nil), "Cancel")
        XCTAssertEqual(AskPlan.cancelLabel(secondsLeft: 120), "Cancel")
        XCTAssertEqual(AskPlan.cancelLabel(secondsLeft: 31), "Cancel")
        XCTAssertEqual(AskPlan.cancelLabel(secondsLeft: 30), "Cancel (0:30)")
        XCTAssertEqual(AskPlan.cancelLabel(secondsLeft: 12), "Cancel (0:12)")
        XCTAssertEqual(AskPlan.cancelLabel(secondsLeft: 1), "Cancel (0:01)")
        XCTAssertEqual(AskPlan.cancelLabel(secondsLeft: 0), "Cancel")
        XCTAssertEqual(AskPlan.cancelLabel(secondsLeft: -3), "Cancel")
    }

    /// While the countdown shows, Cancel is as wide as "Cancel (0:00)", so it
    /// never shifts tick to tick (centipede-mmq); no reserve without it.
    func test_cancelWidthReserve() {
        XCTAssertEqual(AskPlan.cancelWidthTemplate, "Cancel (0:00)")
        XCTAssertEqual(AskPlan.cancelWidthReserve(secondsLeft: 12), "Cancel (0:00)")
        XCTAssertEqual(AskPlan.cancelWidthReserve(secondsLeft: 30), "Cancel (0:00)")
        XCTAssertNil(AskPlan.cancelWidthReserve(secondsLeft: 31))
        XCTAssertNil(AskPlan.cancelWidthReserve(secondsLeft: 0))
        XCTAssertNil(AskPlan.cancelWidthReserve(secondsLeft: nil))
    }

    /// VoiceOver hears "Cancel" with the time as its value, never a label
    /// that changes each tick.
    func test_cancelAccessibilityValue() {
        XCTAssertNil(AskPlan.cancelAccessibilityValue(secondsLeft: nil))
        XCTAssertNil(AskPlan.cancelAccessibilityValue(secondsLeft: 31))
        XCTAssertEqual(AskPlan.cancelAccessibilityValue(secondsLeft: 30), "30 seconds left")
        XCTAssertEqual(AskPlan.cancelAccessibilityValue(secondsLeft: 12), "12 seconds left")
        XCTAssertEqual(AskPlan.cancelAccessibilityValue(secondsLeft: 1), "1 second left")
        XCTAssertNil(AskPlan.cancelAccessibilityValue(secondsLeft: 0))
    }

    /// "Expired" only at 0, until the expiry clears the plan.
    func test_expired() {
        XCTAssertFalse(AskPlan.isExpired(secondsLeft: nil))
        XCTAssertFalse(AskPlan.isExpired(secondsLeft: 1))
        XCTAssertTrue(AskPlan.isExpired(secondsLeft: 0))
        XCTAssertEqual(AskPlan.expiredText, "Expired")
    }
}
