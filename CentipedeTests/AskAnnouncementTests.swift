import XCTest
@testable import CentipedeUITestHost  // fixture host (same Centipede/ sources); see project.yml
import CentipedeAsk
import CentipedeHub

/// What VoiceOver hears when Ask mode's phase changes (centipede-jfr): once
/// per transition, never on a countdown tick (that isn't a phase change).
@MainActor
final class AskAnnouncementTests: XCTestCase {
    private static let ex = AskExchange(text: "put crescent on", trail: AskTrail(), reply: nil)
    private static let running = AskModel.Phase.running(ex)

    private static func plan(id: String = "p", canQueue: Bool = true, hasPlay: Bool = true) -> AskModel.Phase {
        .pending(AskResult(status: .needsConfirmation,
                           pending: AskPending(id: id, lines: ["Play “A”"], canQueue: canQueue,
                                               expiresInSec: 120, hasPlay: hasPlay)), ex)
    }

    func test_finishedAskAnnouncesItsReply() {
        var exchange = Self.ex
        exchange.reply = "Queued “Crescent” after this track."
        let answered = AskModel.Phase.answered(AskResult(status: .done, message: "Queued “Crescent” after this track."), exchange)
        XCTAssertEqual(AskAnnouncement.text(from: Self.running, to: answered), "Queued “Crescent” after this track.")
        // No reply on the exchange: the result's message.
        let messageOnly = AskModel.Phase.answered(AskResult(status: .done, message: "Queued it."), Self.ex)
        XCTAssertEqual(AskAnnouncement.text(from: Self.running, to: messageOnly), "Queued it.")
    }

    /// After Play / Queue instead the exchange's reply is the model's
    /// sentence from before the hold: the result's own message is the news.
    func test_confirmedPlanAnnouncesItsMessage() {
        var stale = Self.ex
        stale.reply = "A Love Supreme, a bit quieter."
        let dropped = AskAction(state: .dropped, line: "Play “A”")
        let noneRan = AskModel.Phase.answered(
            AskResult(status: .done, message: AskWording.noneRan, actions: [dropped]), stale)
        XCTAssertEqual(AskAnnouncement.text(from: Self.running, to: noneRan), AskWording.noneRan)
        let other = AskModel.Phase.answered(AskResult(status: .done, message: "Only one ran."), stale)
        XCTAssertEqual(AskAnnouncement.text(from: Self.running, to: other),
                       "A Love Supreme, a bit quieter. Only one ran.")
        let same = AskModel.Phase.answered(AskResult(status: .done, message: "A Love Supreme, a bit quieter."), stale)
        XCTAssertEqual(AskAnnouncement.text(from: Self.running, to: same), "A Love Supreme, a bit quieter.")
    }

    /// A plan cancelled elsewhere (the CLI) arrives as done with every pick dropped.
    func test_cancelledPlanAnnouncesCancelled() {
        var stale = Self.ex
        stale.reply = "A Love Supreme, a bit quieter."
        let cancelled = AskModel.Phase.answered(
            AskResult(status: .done, actions: [AskAction(state: .dropped, line: "Play “A”"),
                                               AskAction(state: .dropped, line: "Set the volume to 40")]), stale)
        XCTAssertEqual(AskAnnouncement.text(from: Self.plan(), to: cancelled), "Cancelled")
    }

    func test_failureAnnouncesItsReason() {
        let failed = AskModel.Phase.failed(AskWording.text(for: .planLimit), code: .planLimit, exchange: Self.ex)
        XCTAssertEqual(AskAnnouncement.text(from: Self.running, to: failed), AskWording.text(for: .planLimit))
        // A refused Play fails from the plan.
        XCTAssertEqual(AskAnnouncement.text(from: Self.plan(), to: .failed("That plan expired or was replaced.")),
                       "That plan expired or was replaced.")
    }

    func test_stopAnnouncesStopped() {
        let stopped = AskModel.Phase.answered(AskResult(status: .done, message: AskWording.stopped), Self.ex)
        XCTAssertEqual(AskAnnouncement.text(from: Self.running, to: stopped), "Stopped")
    }

    func test_waitingPlanNamesItsButtons() {
        // The buttons' own labels, shared: Cancel's base label, never a countdown.
        XCTAssertEqual(AskPlanButtons.cancelLabel, "Cancel")
        XCTAssertEqual(AskPlanButtons.queueLabel, "Queue instead")
        XCTAssertEqual(AskAnnouncement.text(from: Self.running, to: Self.plan()),
                       "Plan ready: Play now, Queue instead or Cancel")
        XCTAssertEqual(AskAnnouncement.text(from: Self.running, to: Self.plan(canQueue: false)),
                       "Plan ready: Play now or Cancel")
        XCTAssertEqual(AskAnnouncement.text(from: Self.running, to: Self.plan(canQueue: false, hasPlay: false)),
                       "Plan ready: \(AskExchangeView.primaryLabel(hasPlay: false)) or Cancel")
    }

    /// Once per transition: the same phase again, the same plan back (a busy
    /// confirm) and the phases that aren't news say nothing.
    func test_onlyRealTransitionsSpeak() {
        XCTAssertNil(AskAnnouncement.text(from: Self.plan(), to: Self.plan()))
        XCTAssertNil(AskAnnouncement.text(from: Self.running, to: Self.running))
        XCTAssertNil(AskAnnouncement.text(from: .ready, to: Self.running), "sending isn't announced")
        XCTAssertNil(AskAnnouncement.text(from: Self.plan(), to: .ready), "Cancel isn't announced")
        XCTAssertNil(AskAnnouncement.text(from: .failed("x"), to: .ready))
        let answered = AskModel.Phase.answered(AskResult(status: .done, message: "Done."), Self.ex)
        XCTAssertNil(AskAnnouncement.text(from: answered, to: answered))
        // A different plan is news.
        XCTAssertNotNil(AskAnnouncement.text(from: Self.plan(id: "a"), to: Self.plan(id: "b")))
    }

    /// The model speaks each transition once, through its `announce` hook.
    func test_modelAnnouncesEachTransitionOnce() {
        let model = AskModel(service: nil)
        var heard: [String] = []
        model.announce = { heard.append($0) }
        model.phase = Self.running
        model.phase = Self.plan()
        model.phase = Self.plan()  // the same plan back: nothing new
        model.phase = Self.running
        model.phase = .answered(AskResult(status: .done, message: AskWording.stopped), Self.ex)
        XCTAssertEqual(heard, ["Plan ready: Play now, Queue instead or Cancel", "Stopped"])
    }
}
