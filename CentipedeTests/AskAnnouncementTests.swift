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

    /// What VoiceOver hears matches the screen's built first line (centipede-8eu).
    func test_partialResultAnnouncesTheBuiltLine() {
        func pick(_ state: AskActionState, _ title: String, lead: String) -> AskAction {
            AskAction(state: state, line: "l", lead: lead, subject: "“\(title)”", title: title)
        }
        var exchange = Self.ex
        exchange.reply = "Added three calmer records."
        let added = "Added to the end of the queue"
        let partial = AskModel.Phase.answered(AskResult(status: .done, message: exchange.reply, actions: [
            pick(.ran, "A", lead: added), pick(.failed, "B", lead: AskActionLine.notFoundLead), pick(.ran, "C", lead: added),
        ]), exchange)
        XCTAssertEqual(AskAnnouncement.text(from: Self.running, to: partial), "Added 2 of 3 to the end of the queue.")
        let none = AskModel.Phase.answered(AskResult(status: .done, actions: [
            pick(.failed, "B", lead: AskActionLine.notFoundLead),
        ]), exchange)
        XCTAssertEqual(AskAnnouncement.text(from: Self.running, to: none), AskWording.noneRan)
        let stopped = AskModel.Phase.answered(AskResult(status: .done, message: AskWording.stopped, actions: [
            pick(.ran, "A", lead: added), pick(.failed, "B", lead: AskActionLine.notFoundLead),
        ]), exchange)
        // One full stop where the sentences meet.
        XCTAssertEqual(AskAnnouncement.text(from: Self.running, to: stopped),
                       "Added 1 of 2 to the end of the queue. Stopped")
        // Drops alone: as before.
        let queuedInstead = AskModel.Phase.answered(AskResult(status: .done, actions: [
            pick(.ran, "A", lead: added), pick(.dropped, "R", lead: "Start radio from"),
        ]), exchange)
        XCTAssertEqual(AskAnnouncement.text(from: Self.running, to: queuedInstead), "Added three calmer records.")
    }

    /// centipede-62j: a stop that leaves a pick that may still land isn't
    /// a failure: "Stopped", with no built line.
    func test_unsurePickAnnouncesStopped() {
        let unsure = AskAction(state: .unsure, line: "l", detail: AskWording.stoppedInFlight,
                               lead: "Add to the end of the queue", subject: "“A”", title: "A")
        let ran = AskAction(state: .ran, line: "l", lead: "Added to the end of the queue", subject: "“B”", title: "B")
        let stopped = AskModel.Phase.answered(AskResult(status: .done, message: AskWording.stopped,
                                                        actions: [ran, unsure]), Self.ex)
        XCTAssertEqual(AskAnnouncement.text(from: Self.running, to: stopped), "Stopped")
    }

    /// A miss beside a pick that may still land, nothing ran: VoiceOver
    /// hears "Done 0 of 2.", never "None of the steps ran." (centipede-2yy).
    func test_unsurePickAndAMissAnnouncesDoneZero() {
        let unsure = AskAction(state: .unsure, line: "l", detail: AskWording.stoppedInFlight,
                               lead: "Add to the end of the queue", subject: "“A”", title: "A")
        let miss = AskAction(state: .failed, line: "l", lead: AskActionLine.notFoundLead, subject: "“B”", title: "B")
        let confirmed = AskModel.Phase.answered(AskResult(status: .done, message: AskWording.noneRan,
                                                          actions: [miss, unsure]), Self.ex)
        XCTAssertEqual(AskAnnouncement.text(from: Self.running, to: confirmed), "Done 0 of 2.")
        let stopped = AskModel.Phase.answered(AskResult(status: .done, message: AskWording.stopped,
                                                        actions: [miss, unsure]), Self.ex)
        XCTAssertEqual(AskAnnouncement.text(from: Self.running, to: stopped), "Done 0 of 2. Stopped")
    }

    /// Sentences join without a double period.
    func test_joinedSentencesHaveOnePeriod() {
        let miss = AskAction(state: .failed, line: "l", lead: AskActionLine.notFoundLead, subject: "“B”", title: "B")
        let stopped = AskModel.Phase.answered(AskResult(status: .done, message: AskWording.stopped, actions: [miss]),
                                              Self.ex)
        XCTAssertEqual(AskAnnouncement.text(from: Self.running, to: stopped), "None of the steps ran. Stopped")
        XCTAssertEqual(AskAnnouncement.joined("Done.", "Next."), "Done. Next.")
        XCTAssertEqual(AskAnnouncement.joined("Done", "Next."), "Done. Next.")
        XCTAssertEqual(AskAnnouncement.joined("Done?", "Next"), "Done? Next")
    }

    func test_emptyFailureAnnouncesTheFallback() {
        XCTAssertEqual(AskAnnouncement.text(from: Self.running, to: .failed("")), "Centipede couldn’t run that ask")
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
