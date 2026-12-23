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
        let answered = AskModel.Phase.answered(AskResult(status: .done, message: "ignored"), exchange)
        XCTAssertEqual(AskAnnouncement.text(from: Self.running, to: answered), "Queued “Crescent” after this track.")
        // No reply on the exchange: the result's message.
        let messageOnly = AskModel.Phase.answered(AskResult(status: .done, message: "Queued it."), Self.ex)
        XCTAssertEqual(AskAnnouncement.text(from: Self.running, to: messageOnly), "Queued it.")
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
