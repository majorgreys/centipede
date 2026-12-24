import XCTest
import SwiftUI
@testable import CentipedeUITestHost  // fixture host (same Centipede/ sources); see project.yml
import CentipedeAsk
import CentipedeHub

/// Stands in for the hub + `AskService`: records every call, publishes
/// activity like the service (`.running` before the work, `.finished`
/// after), and can hold an ask until released.
private final class FakeAskServing: AskServing, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [String] = []
    private var _asks: [AskRequest] = []
    private var _confirms: [AskConfirmRequest] = []
    private var gate: CheckedContinuation<Void, Never>?
    private var released = false
    private var stopped = false
    private let stream: AsyncStream<AskActivity>
    private let cont: AsyncStream<AskActivity>.Continuation

    var signedIn = true
    var holdAsk = false
    /// False: answer without publishing, like the hub with no handler.
    var publishes = true
    var askResult = AskResult(status: .done, message: "Queued “Crescent”.",
                              actions: [AskAction(state: .ran, line: "Queue “Crescent” after the current track")])
    var confirmResult = AskResult(status: .done)
    /// What a held ask answers once `stop` releases it, like the service.
    var stoppedResult = AskResult(status: .done, message: AskWording.stopped,
                                  actions: [AskAction(state: .ran, line: "Queue “Crescent” after the current track")])
    var confirmError: Error?
    /// The exchange the service publishes with a confirm's `.finished`.
    var confirmExchange = FakeAskServing.exchange("play crescent")

    /// A fresh exchange for `text`, as the service starts one.
    static func exchange(_ text: String, done: [String] = [], reply: String? = nil) -> AskExchange {
        var trail = AskTrail()
        for line in done {
            let tool = line.hasPrefix("Search") ? "search" : "library_album"
            trail.toolStarted(tool)
            trail.toolEnded(tool)
        }
        return AskExchange(text: text, trail: trail, reply: reply)
    }

    init() { (stream, cont) = AsyncStream.makeStream() }

    var calls: [String] { lock.withLock { _calls } }
    var asks: [AskRequest] { lock.withLock { _asks } }
    var confirms: [AskConfirmRequest] { lock.withLock { _confirms } }
    private func record(_ call: String) { lock.withLock { _calls.append(call) } }

    func publish(_ a: AskActivity) { cont.yield(a) }

    func release() {
        let g = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            released = true
            defer { gate = nil }
            return gate
        }
        g?.resume()
    }

    func ask(_ r: AskRequest) async throws -> AskResult {
        record("ask")
        lock.withLock { _asks.append(r) }
        let ex = Self.exchange(r.text)
        if publishes { cont.yield(.running(ex)) }
        if holdAsk {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                let go = lock.withLock { () -> Bool in
                    if released { return true }
                    gate = c
                    return false
                }
                if go { c.resume() }
            }
        }
        let result = lock.withLock { stopped } ? stoppedResult : askResult
        if publishes { cont.yield(.finished(result, Self.exchange(r.text, reply: result.message))) }
        return result
    }

    /// Releases a held ask, which then answers `stoppedResult`.
    func stop() async {
        record("stop")
        lock.withLock { stopped = true }
        release()
    }

    func confirm(_ r: AskConfirmRequest) async throws -> AskResult {
        record("confirm")
        lock.withLock { _confirms.append(r) }
        if let confirmError { throw confirmError }
        // Like the service: `busy` is never published.
        if confirmResult.status != .busy { cont.yield(.finished(confirmResult, confirmExchange)) }
        return confirmResult
    }

    func activity() -> AsyncStream<AskActivity> {
        record("activity")
        return stream
    }

    func isSignedIn() async -> Bool {
        record("isSignedIn")
        return signedIn
    }
}

@MainActor
final class AskModelTests: XCTestCase {
    private func waitFor(_ what: String, _ condition: () -> Bool) async {
        for _ in 0..<300 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("timed out waiting for \(what)")
    }

    private static let pending = AskResult(
        status: .needsConfirmation,
        pending: AskPending(id: "plan-1", lines: ["Play “Crescent” now, replacing what's playing"],
                            canQueue: true, expiresInSec: 120))
    private static let ex = FakeAskServing.exchange("play crescent")
    private static func running(_ text: String) -> AskModel.Phase { .running(FakeAskServing.exchange(text)) }

    private func signedInModel(_ service: (any AskServing)? = nil) -> AskModel {
        let model = AskModel(service: service)
        model.signedIn = true
        return model
    }

    func test_initTouchesNothing() async {
        let fake = FakeAskServing()
        let model = AskModel(service: fake)
        await Task.yield()
        XCTAssertEqual(fake.calls, [])
        XCTAssertEqual(model.phase, .ready)
        XCTAssertFalse(model.inAskMode)
        XCTAssertFalse(model.signedIn)
    }

    func test_appearedReadsNoStatus() async {
        let fake = FakeAskServing()
        let model = AskModel(service: fake)
        model.popoverAppeared()
        await model.work?.value
        XCTAssertFalse(fake.calls.contains("isSignedIn"))
        XCTAssertFalse(model.signedIn)
    }

    func test_refreshSignedInReadsStatusOnly() async {
        let fake = FakeAskServing()
        let model = AskModel(service: fake)
        model.refreshSignedIn()
        await model.work?.value
        XCTAssertEqual(fake.calls.filter { $0 == "isSignedIn" }.count, 1)
        XCTAssertFalse(fake.calls.contains("ask"))
        XCTAssertTrue(model.signedIn)

        let signedOut = FakeAskServing()
        signedOut.signedIn = false
        let other = signedInModel(signedOut)
        other.refreshSignedIn()
        await other.work?.value
        XCTAssertFalse(other.signedIn)
    }

    /// Reopening the popover keeps a result or a pending plan on screen.
    func test_appearedKeepsResult() async {
        let fake = FakeAskServing()
        let model = AskModel(service: fake)
        model.phase = .pending(Self.pending, Self.ex)
        model.popoverAppeared()
        await model.work?.value
        XCTAssertEqual(model.phase, .pending(Self.pending, Self.ex))
    }

    func test_submitShowsRunningThenAnswered() async {
        let fake = FakeAskServing()
        fake.holdAsk = true
        let model = AskModel(service: fake)
        model.draft = "  x  "
        model.submit(zone: "office")
        XCTAssertEqual(model.draft, "")
        XCTAssertEqual(model.phase, Self.running("x"))
        await waitFor("the ask sent") { !fake.asks.isEmpty }
        XCTAssertEqual(fake.asks, [AskRequest(text: "x", zone: "office")])
        await waitFor("running published") { model.phase == Self.running("x") }

        fake.release()
        let ex = FakeAskServing.exchange("x", reply: fake.askResult.message)
        await waitFor("answered") { model.phase == .answered(fake.askResult, ex) }
    }

    /// An example row sends that ask at once, the way Return sends the field
    /// (centipede-e1f); what was typed stays in the field.
    func test_exampleSendsAtOnce() async {
        let fake = FakeAskServing()
        fake.holdAsk = true
        let model = AskModel(service: fake)
        model.draft = "half typed"
        XCTAssertTrue(model.submitExample("Queue something calmer", zone: "office"))
        XCTAssertEqual(model.phase, Self.running("Queue something calmer"))
        XCTAssertEqual(model.draft, "half typed", "the example is sent, not the draft")
        await waitFor("the ask sent") { !fake.asks.isEmpty }
        XCTAssertEqual(fake.asks, [AskRequest(text: "Queue something calmer", zone: "office")])
        fake.release()
    }

    /// Ignored, like Return, while an ask runs or a plan waits: nothing is
    /// sent and the draft stays.
    func test_exampleIgnoredWhenNothingCanBeSent() async {
        for phase: AskModel.Phase in [Self.running("x"), .pending(Self.pending, Self.ex)] {
            let fake = FakeAskServing()
            let model = AskModel(service: fake)
            model.phase = phase
            model.draft = "mine"
            XCTAssertFalse(model.submitExample("Queue something calmer", zone: "office"))
            await model.work?.value
            await Task.yield()
            XCTAssertEqual(fake.asks, [], "\(phase)")
            XCTAssertEqual(model.draft, "mine", "\(phase)")
            XCTAssertEqual(model.phase, phase)
        }
    }

    /// The field stays editable while an ask runs or a plan waits
    /// (centipede-5io), so Return there must send nothing and keep the text.
    func test_submitWhileRunningOrPendingSendsNothing() async {
        for phase: AskModel.Phase in [Self.running("x"), .pending(Self.pending, Self.ex)] {
            XCTAssertFalse(phase.canSubmit, "\(phase)")
            let fake = FakeAskServing()
            let model = AskModel(service: fake)
            model.phase = phase
            model.draft = "next one"
            model.submit(zone: "office")
            await model.work?.value
            await Task.yield()
            XCTAssertEqual(fake.asks, [], "\(phase)")
            XCTAssertEqual(model.draft, "next one", "\(phase)")
            XCTAssertEqual(model.phase, phase)
        }
    }

    func test_closingPopoverKeepsAsk() async {
        let fake = FakeAskServing()
        fake.holdAsk = true
        let model = AskModel(service: fake)
        do {
            let view = AskExchangeView(phase: model.phase)
            _ = view
            model.draft = "queue crescent"
            model.submit(zone: "office")
        }
        // The view is gone; the model (owned by the app) and its ask go on.
        await waitFor("running") { model.phase == Self.running("queue crescent") }
        fake.release()
        await waitFor("answered") {
            if case .answered(fake.askResult, _) = model.phase { return true }
            return false
        }
        XCTAssertEqual(fake.calls.filter { $0 == "ask" }.count, 1)
    }

    func test_pendingResultShowsPlan() async {
        let fake = FakeAskServing()
        fake.askResult = Self.pending
        let model = AskModel(service: fake)
        model.draft = "play crescent"
        model.submit(zone: "office")
        await waitFor("pending") {
            if case .pending(Self.pending, let ex) = model.phase { return ex.text == "play crescent" }
            return false
        }
    }

    func test_confirmSendsThePlanId() async {
        let fake = FakeAskServing()
        fake.confirmResult = AskResult(status: .done, actions: [AskAction(state: .ran, line: "Play “Crescent”")])
        let model = AskModel(service: fake)
        model.popoverAppeared()
        model.phase = .pending(Self.pending, Self.ex)
        model.confirm(.queue)
        await model.work?.value
        XCTAssertEqual(fake.confirms, [AskConfirmRequest(id: "plan-1", choice: .queue)])
        await waitFor("answered") { model.phase == .answered(fake.confirmResult, fake.confirmExchange) }
    }

    func test_confirmOfReplacedPlanShowsExpired() async {
        let fake = FakeAskServing()
        fake.confirmError = HubError(.notFound, "That plan expired or was replaced.")
        let model = AskModel(service: fake)
        model.phase = .pending(Self.pending, Self.ex)
        model.confirm(.run)
        await model.work?.value
        XCTAssertEqual(model.phase, .failed("That plan expired or was replaced.", exchange: Self.ex))
    }

    /// A refused Play keeps what already ran before the hold, so the
    /// failure still says it (the pending result's ran actions only).
    func test_failedConfirmKeepsWhatRan() async {
        let fake = FakeAskServing()
        fake.confirmError = HubError(.notFound, "That plan expired or was replaced.")
        let model = AskModel(service: fake)
        let ran = AskAction(state: .ran, line: "Queue “Blue” after the current track",
                            lead: "Queued after the current track", subject: "“Blue”")
        let held = AskAction(state: .pending, line: "Play “Crescent” now, replacing what's playing")
        let failed = AskAction(state: .failed, line: "Set the volume to 20", detail: "no output")
        let result = AskResult(status: .needsConfirmation, actions: [ran, failed, held], pending: Self.pending.pending)
        model.phase = .pending(result, Self.ex)
        model.confirm(.run)
        await model.work?.value
        XCTAssertEqual(model.phase, .failed("That plan expired or was replaced.", exchange: Self.ex, ran: [ran]))
    }

    /// Cancel goes back to the field, even when the service's `.finished`
    /// for the cancelled plan arrives after the confirm call returns.
    func test_cancelReturnsToReady() async {
        let fake = FakeAskServing()
        fake.confirmResult = AskResult(status: .done, actions: [AskAction(state: .dropped, line: "Play “Crescent”")])
        let model = AskModel(service: fake)
        model.popoverAppeared()
        model.phase = .pending(Self.pending, Self.ex)
        model.confirm(.cancel)
        XCTAssertEqual(model.phase, .ready)
        await model.work?.value
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(model.phase, .ready)
        XCTAssertEqual(fake.confirms, [AskConfirmRequest(id: "plan-1", choice: .cancel)])
    }

    func test_cancelThenAskShowsAnswer() async {
        let fake = FakeAskServing()
        fake.confirmResult = AskResult(status: .done, actions: [AskAction(state: .dropped, line: "Play “Crescent”")])
        let model = AskModel(service: fake)
        model.popoverAppeared()
        model.phase = .pending(Self.pending, Self.ex)
        model.confirm(.cancel)
        await model.work?.value

        let r2 = AskResult(status: .done, message: "Queued “Blue”.")
        fake.askResult = r2
        model.draft = "queue blue"
        model.submit(zone: nil)
        let ex2 = FakeAskServing.exchange("queue blue", reply: r2.message)
        await waitFor("answered") { model.phase == .answered(r2, ex2) }
    }

    func test_busyConfirmKeepsPlan() async {
        let fake = FakeAskServing()
        fake.confirmResult = .busy
        let model = AskModel(service: fake)
        model.phase = .pending(Self.pending, Self.ex)
        model.confirm(.run)
        await model.work?.value
        XCTAssertEqual(model.phase, .pending(Self.pending, Self.ex))
        XCTAssertEqual(model.confirmNote, "Another ask is still running.")
        // Cleared on the next confirm.
        fake.confirmResult = AskResult(status: .done)
        model.confirm(.run)
        XCTAssertNil(model.confirmNote)
        await model.work?.value
    }

    func test_emptyDraftIgnored() async {
        let fake = FakeAskServing()
        let model = AskModel(service: fake)
        model.draft = "   "
        model.submit(zone: "office")
        await model.work?.value
        XCTAssertFalse(fake.calls.contains("ask"))
        XCTAssertEqual(model.phase, .ready)
    }

    func test_notSignedInResultSignsOut() async {
        let fake = FakeAskServing()
        fake.askResult = .failed(.notSignedIn)
        let model = signedInModel(fake)
        model.enterAskMode()
        model.draft = "x"
        model.submit(zone: nil)
        await waitFor("signed out") { !model.signedIn }
        XCTAssertEqual(model.phase, Self.signInFailure("x"))
    }

    private static func signInFailure(_ text: String) -> AskModel.Phase {
        .failed(AskWording.text(for: .notSignedIn), code: .notSignedIn,
                exchange: FakeAskServing.exchange(text, reply: AskResult.failed(.notSignedIn).message))
    }

    /// An expired session: the failure (with Settings…) stays on screen
    /// until Escape or the popover closes; the shortcut goes at once; then
    /// Ask mode is shut. (No Done button since centipede-0h7.)
    func test_notSignedInResultStaysInAskModeUntilLeft() async {
        for leave in ["escape", "reopen"] {
            let fake = FakeAskServing()
            fake.askResult = .failed(.notSignedIn)
            let model = signedInModel(fake)
            var seen: [Bool] = []
            model.onSignedInChange = { seen.append($0) }
            model.enterAskMode()
            model.draft = "x"
            model.submit(zone: nil)
            await waitFor("signed out") { !model.signedIn }
            await model.work?.value
            XCTAssertTrue(model.inAskMode, leave)
            XCTAssertEqual(seen.last, false, leave)
            if case .failed(_, .notSignedIn, _, _) = model.phase {} else { XCTFail("phase \(model.phase)") }
            if leave == "escape" {
                XCTAssertTrue(model.handleEscape())
            } else {
                // A click reopens the popover on the player.
                model.popoverWillOpen(viaShortcut: false)
            }
            XCTAssertFalse(model.inAskMode, leave)
            model.enterAskMode()
            XCTAssertFalse(model.inAskMode, leave)
        }
    }

    func test_signingInClearsSignInFailure() {
        let model = AskModel(service: nil)
        model.phase = .failed(AskWording.text(for: .notSignedIn), code: .notSignedIn, exchange: Self.ex)
        model.signedIn = true
        XCTAssertEqual(model.phase, .ready)
        // Other failures stay.
        model.phase = .failed(AskWording.text(for: .planLimit), code: .planLimit, exchange: Self.ex)
        model.signedIn = true
        XCTAssertEqual(model.phase, .failed(AskWording.text(for: .planLimit), code: .planLimit, exchange: Self.ex))
    }

    func test_failureUsesTheWording() async {
        let fake = FakeAskServing()
        fake.askResult = .failed(.planLimit)
        let model = AskModel(service: fake)
        model.draft = "x"
        model.submit(zone: nil)
        await waitFor("failed") {
            if case .failed("You’ve hit your ChatGPT plan’s usage limit.", .planLimit, _, _) = model.phase { return true }
            return false
        }
    }

    /// The hub with no handler answers `not_signed_in` without publishing.
    func test_unpublishedAnswerIsShown() async {
        let fake = FakeAskServing()
        fake.publishes = false
        fake.askResult = .failed(.notSignedIn)
        let model = signedInModel(fake)
        model.draft = "x"
        model.submit(zone: nil)
        await model.work?.value
        XCTAssertFalse(model.signedIn)
        XCTAssertEqual(model.phase, .failed(AskWording.text(for: .notSignedIn), code: .notSignedIn,
                                            exchange: FakeAskServing.exchange("x")))
    }

    /// Opening the popover never leaves the ask field counted as focused
    /// (that would switch off Space/arrows/M).
    func test_appearedClearsFieldFocus() async {
        for service in [FakeAskServing() as (any AskServing)?, nil] {
            let model = AskModel(service: service)
            model.fieldFocused = true
            model.popoverAppeared()
            XCTAssertFalse(model.fieldFocused)
        }
    }

    func test_confirmingWhileInFlight() async {
        let fake = FakeAskServing()
        let model = AskModel(service: fake)
        model.phase = .pending(Self.pending, Self.ex)
        model.confirm(.run)
        XCTAssertTrue(model.confirming)
        model.confirm(.run)
        await model.work?.value
        XCTAssertFalse(model.confirming)
        XCTAssertEqual(fake.confirms.count, 1, "a second click sends nothing")
    }

    /// `busy` is never published; the call's own answer says so.
    func test_busyAnswerSaysSo() async {
        let fake = FakeAskServing()
        fake.askResult = .busy
        fake.publishes = false
        let model = AskModel(service: fake)
        model.draft = "x"
        model.submit(zone: nil)
        await waitFor("busy") {
            if case .failed(AskWording.busy, _, _, _) = model.phase { return true }
            return false
        }
    }

    /// Decision 19: the plan expiring (the service goes `.idle`) returns to the field.
    func test_planExpiryReturnsToReady() async {
        let fake = FakeAskServing()
        let model = AskModel(service: fake)
        model.popoverAppeared()
        fake.publish(.finished(Self.pending, Self.ex))
        await waitFor("pending") { model.phase == .pending(Self.pending, Self.ex) }
        fake.publish(.idle)
        await waitFor("ready") { model.phase == .ready }
    }

    /// An ask from the CLI shows up in the popover too.
    func test_followsAsksFromElsewhere() async {
        let fake = FakeAskServing()
        let model = AskModel(service: fake)
        model.popoverAppeared()
        fake.publish(.running(FakeAskServing.exchange("from the cli")))
        await waitFor("running") { model.phase == Self.running("from the cli") }
    }

    func test_followingMidAskShowsWholeTrail() async {
        let fake = FakeAskServing()
        let model = AskModel(service: nil)
        model.attach(fake)
        let ex = FakeAskServing.exchange("play something", done: ["Searched Roon"])
        XCTAssertEqual(ex.trail.done, ["Searched Roon"])
        fake.publish(.running(ex))
        await waitFor("running") { model.phase == .running(ex) }
    }

    /// Fixture builds: no service, so nothing is read and nothing is sent.
    func test_noServiceDoesNothing() async {
        let model = AskModel(service: nil)
        model.popoverAppeared()
        model.refreshSignedIn()
        model.draft = "x"
        model.submit(zone: "office")
        await model.work?.value
        XCTAssertEqual(model.phase, .ready)
        XCTAssertFalse(model.signedIn)
    }

    // MARK: Ask mode

    func test_enterAskModeNeedsSignIn() {
        let model = AskModel(service: nil)
        model.enterAskMode()
        XCTAssertFalse(model.inAskMode)
        model.signedIn = true
        model.enterAskMode()
        XCTAssertTrue(model.inAskMode)
        XCTAssertTrue(model.focusPending)
    }

    func test_toggleAskMode() {
        let model = signedInModel()
        model.toggleAskMode()
        XCTAssertTrue(model.inAskMode)
        model.toggleAskMode()
        XCTAssertFalse(model.inAskMode)
    }

    func test_reopenRule() {
        let r = AskResult(status: .done)
        let cases: [(AskModel.Phase, Bool)] = [
            (.ready, false),
            (.running(Self.ex), true),
            (.pending(Self.pending, Self.ex), true),
            (.answered(r, Self.ex), false),
        ]
        for (phase, expected) in cases {
            let model = signedInModel()
            model.enterAskMode()
            model.phase = phase
            model.popoverWillOpen(viaShortcut: false)
            XCTAssertEqual(model.inAskMode, expected, "\(phase)")

            let shortcut = signedInModel()
            shortcut.phase = phase
            shortcut.popoverWillOpen(viaShortcut: true)
            XCTAssertTrue(shortcut.inAskMode, "shortcut, \(phase)")
        }
        // Signed out: never.
        let signedOut = AskModel(service: nil)
        signedOut.phase = .running(Self.ex)
        signedOut.popoverWillOpen(viaShortcut: false)
        XCTAssertFalse(signedOut.inAskMode)
        signedOut.popoverWillOpen(viaShortcut: true)
        XCTAssertFalse(signedOut.inAskMode)
    }

    // MARK: Stop

    func test_canStopOnlyWhileAnAskRuns() {
        var confirming = AskTrail()
        confirming.confirming(queue: false)
        var queueing = AskTrail()
        queueing.confirming(queue: true)
        var choosing = AskTrail()
        choosing.choosing()
        XCTAssertTrue(Self.running("x").canStop)
        XCTAssertTrue(AskModel.Phase.running(AskExchange(text: "x", trail: choosing, reply: nil)).canStop,
                      "the ask's own picks can be stopped")
        XCTAssertFalse(AskModel.Phase.running(AskExchange(text: "x", trail: confirming, reply: "r")).canStop,
                       "a confirmed plan's run can't")
        XCTAssertFalse(AskModel.Phase.running(AskExchange(text: "x", trail: queueing, reply: "r")).canStop)
        XCTAssertFalse(AskModel.Phase.ready.canStop)
        XCTAssertFalse(AskModel.Phase.answered(AskResult(status: .done), Self.ex).canStop)
        XCTAssertFalse(AskModel.Phase.pending(Self.pending, Self.ex).canStop)
        XCTAssertFalse(AskModel.Phase.failed("x").canStop)
    }

    /// Stop ends the ask as answered "Stopped." with what ran; a new ask can go.
    func test_stopEndsTheRunningAskAsStopped() async {
        let fake = FakeAskServing()
        fake.holdAsk = true
        let model = signedInModel(fake)
        model.enterAskMode()
        model.draft = "queue crescent"
        XCTAssertTrue(model.submit(zone: "z1"))
        await waitFor("running") { model.phase.canStop }
        model.stop()
        await waitFor("answered") { if case .answered = model.phase { return true } else { return false } }
        XCTAssertEqual(fake.calls.filter { $0 == "stop" }.count, 1)
        guard case .answered(let result, let exchange) = model.phase else { return XCTFail("\(model.phase)") }
        XCTAssertEqual(result.message, AskWording.stopped)
        XCTAssertEqual(result.actions.map(\.state), [.ran], "what ran stays")
        XCTAssertEqual(exchange.text, "queue crescent")
        XCTAssertTrue(model.phase.canSubmit)
        XCTAssertTrue(model.inAskMode)
    }

    /// Without the activity stream (no handler), the ask's own answer ends it.
    func test_stopWithoutPublishing() async {
        let fake = FakeAskServing()
        fake.holdAsk = true
        fake.publishes = false
        let model = signedInModel(fake)
        model.draft = "x"
        model.submit(zone: nil)
        await waitFor("running") { model.phase.canStop }
        model.stop()
        await waitFor("answered") { if case .answered = model.phase { return true } else { return false } }
        guard case .answered(let result, _) = model.phase else { return XCTFail() }
        XCTAssertEqual(result.message, AskWording.stopped)
    }

    func test_stopDoesNothingUnlessStoppable() async {
        let fake = FakeAskServing()
        let model = signedInModel(fake)
        model.stop()
        var trail = AskTrail()
        trail.confirming(queue: false)
        model.phase = .running(AskExchange(text: "x", trail: trail, reply: nil))
        model.stop()
        model.phase = .pending(Self.pending, Self.ex)
        model.stop()
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(fake.calls.contains("stop"))
    }

    /// Escape while an ask runs stops it and stays in Ask mode.
    func test_escapeWhileRunningStopsAndStays() async {
        let fake = FakeAskServing()
        fake.holdAsk = true
        let model = signedInModel(fake)
        model.enterAskMode()
        model.draft = "x"
        model.submit(zone: nil)
        await waitFor("running") { model.phase.canStop }
        XCTAssertTrue(model.handleEscape())
        XCTAssertTrue(model.inAskMode)
        await waitFor("answered") { if case .answered = model.phase { return true } else { return false } }
        XCTAssertEqual(fake.calls.filter { $0 == "stop" }.count, 1)
        // Then Escape leaves as before.
        XCTAssertTrue(model.handleEscape())
        XCTAssertFalse(model.inAskMode)
    }

    /// A confirmed plan's run: Escape leaves Ask mode as before; nothing stops.
    func test_escapeDuringAPlanRunLeaves() async {
        let fake = FakeAskServing()
        let model = signedInModel(fake)
        model.enterAskMode()
        var trail = AskTrail()
        trail.confirming(queue: false)
        model.phase = .running(AskExchange(text: "x", trail: trail, reply: nil))
        XCTAssertTrue(model.handleEscape())
        XCTAssertFalse(model.inAskMode)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(fake.calls.contains("stop"))
    }

    func test_escapeLeavesAskModeFirst() {
        let model = signedInModel()
        model.enterAskMode()
        model.fieldFocused = true
        XCTAssertTrue(model.handleEscape())
        XCTAssertFalse(model.inAskMode)
        XCTAssertFalse(model.fieldFocused)
        XCTAssertFalse(model.handleEscape())
    }

    /// While a plan waits, Escape cancels it (same as Cancel) and stays in
    /// Ask mode; the next Escape leaves as before.
    func test_escapeCancelsAWaitingPlan() async {
        let fake = FakeAskServing()
        let model = signedInModel(fake)
        model.enterAskMode()
        model.phase = .pending(Self.pending, Self.ex)
        XCTAssertTrue(model.handleEscape())
        XCTAssertTrue(model.inAskMode, "Escape on a plan doesn't leave Ask mode")
        XCTAssertEqual(model.phase, .ready)
        await model.work?.value
        XCTAssertEqual(fake.confirms, [AskConfirmRequest(id: "plan-1", choice: .cancel)])
        XCTAssertTrue(model.handleEscape())
        XCTAssertFalse(model.inAskMode)
    }

    /// With no plan waiting Escape behaves as today: a running ask leaves
    /// Ask mode and keeps running; a confirm in flight isn't sent twice.
    func test_escapeWithoutAWaitingPlanLeaves() async {
        let fake = FakeAskServing()
        let model = signedInModel(fake)
        model.enterAskMode()
        // A finished answer (a running ask is stopped instead: centipede-9y8).
        let answered = AskModel.Phase.answered(AskResult(status: .done, message: "Queued."), Self.ex)
        model.phase = answered
        XCTAssertTrue(model.handleEscape())
        XCTAssertFalse(model.inAskMode)
        XCTAssertEqual(model.phase, answered)
        XCTAssertEqual(fake.confirms, [])
    }

    /// Escape while a confirm is in flight stays in Ask mode and sends nothing more.
    func test_escapeDuringAConfirmSendsNothing() async {
        let fake = FakeAskServing()
        let model = signedInModel(fake)
        model.enterAskMode()
        model.phase = .pending(Self.pending, Self.ex)
        model.confirm(.run)
        XCTAssertTrue(model.confirming)
        XCTAssertTrue(model.handleEscape())
        XCTAssertTrue(model.inAskMode)
        await model.work?.value
        XCTAssertEqual(fake.confirms.count, 1)
        XCTAssertEqual(fake.confirms.first?.choice, .run)
    }

    /// Return arms only once the plan has been on screen 0.75 s and the
    /// kept draft is empty, so a Return meant for a follow-up never plays it.
    func test_planArmedAfterASettleWithNoDraft() {
        let model = signedInModel()
        var clock = Date(timeIntervalSinceReferenceDate: 1000)
        model.now = { clock }
        XCTAssertFalse(model.planArmed, "no plan")
        model.phase = .pending(Self.pending, Self.ex)
        XCTAssertFalse(model.planArmed, "just shown")
        clock += 0.5
        XCTAssertFalse(model.planArmed)
        clock += 0.25
        XCTAssertTrue(model.planArmed, "0.75 s on screen")
        model.draft = "and then some whitney"
        XCTAssertFalse(model.planArmed, "a kept draft")
        model.draft = "  "
        XCTAssertTrue(model.planArmed, "blank counts as empty")
        model.phase = .ready
        XCTAssertFalse(model.planArmed)
    }

    func test_armedPureFunction() {
        let start = Date(timeIntervalSinceReferenceDate: 1000)
        XCTAssertFalse(AskPlan.armed(shownAt: nil, now: start, draft: ""))
        XCTAssertFalse(AskPlan.armed(shownAt: start, now: start + 0.74, draft: ""))
        XCTAssertTrue(AskPlan.armed(shownAt: start, now: start + 0.75, draft: ""))
        XCTAssertFalse(AskPlan.armed(shownAt: start, now: start + 10, draft: "x"))
    }

    /// Return before the plan is armed is refused; a click never is.
    func test_returnBeforeArmedRefused() async {
        let fake = FakeAskServing()
        let model = signedInModel(fake)
        var clock = Date(timeIntervalSinceReferenceDate: 1000)
        model.now = { clock }
        model.phase = .pending(Self.pending, Self.ex)
        model.confirmViaReturn()
        XCTAssertFalse(model.confirming)
        model.draft = "more"
        clock += 5
        model.confirmViaReturn()
        XCTAssertFalse(model.confirming, "a kept draft")
        XCTAssertEqual(fake.confirms, [])
        model.draft = ""
        model.confirmViaReturn()
        XCTAssertTrue(model.confirming)
        await model.work?.value
        XCTAssertEqual(fake.confirms, [AskConfirmRequest(id: "plan-1", choice: .run)])

        // A click right away is never gated.
        let clicked = FakeAskServing()
        let other = signedInModel(clicked)
        other.draft = "kept"
        other.phase = .pending(Self.pending, Self.ex)
        other.confirm(.run)
        await other.work?.value
        XCTAssertEqual(clicked.confirms.count, 1)
    }

    /// The field had focus when the plan came: it gets it back once a new
    /// ask can be sent (Cancel, or the plan's result).
    func test_focusComesBackAfterThePlan() {
        let model = signedInModel()
        model.enterAskMode()
        model.fieldFocused = true
        model.phase = .pending(Self.pending, Self.ex)
        XCTAssertFalse(model.focusPending)
        model.phase = .ready
        XCTAssertTrue(model.focusPending, "focus asked back")

        // Cancel ends the run too (centipede-8ef): the plan's buttons go, so
        // the field takes focus whether or not it had it before the plan.
        let unfocused = signedInModel()
        unfocused.enterAskMode()
        unfocused.fieldFocused = true
        unfocused.fieldFocused = false
        unfocused.phase = .pending(Self.pending, Self.ex)
        XCTAssertFalse(unfocused.focusPending, "not while the plan waits")
        unfocused.phase = .ready
        XCTAssertTrue(unfocused.focusPending, "the plan's end gives the field focus")

        let left = signedInModel()
        left.enterAskMode()
        left.fieldFocused = true
        left.phase = .pending(Self.pending, Self.ex)
        left.leaveAskMode()
        left.phase = .ready
        XCTAssertFalse(left.focusPending, "on the player: the keys stay on")
    }

    /// A run that ends (answered, failed, stopped) gives the field focus
    /// back in Ask mode, so the next ask needs no click (centipede-8ef).
    func test_focusComesBackWhenTheRunEnds() {
        let ends: [AskModel.Phase] = [
            .answered(AskResult(status: .done, message: "Queued."), Self.ex),
            .failed("Centipede couldn’t run that ask. Try again.", exchange: Self.ex),
            .answered(AskResult(status: .done, message: AskWording.stopped), Self.ex),
        ]
        for end in ends {
            let model = signedInModel()
            model.enterAskMode()
            model.fieldFocused = true
            model.phase = .running(Self.ex)
            model.fieldFocused = false  // a sent ask gives up focus
            XCTAssertFalse(model.focusPending, "nothing to type in while it runs")
            model.phase = end
            XCTAssertTrue(model.focusPending, "\(end)")
        }

        // Not on the player: the keys stay on.
        let player = signedInModel()
        player.phase = .running(Self.ex)
        player.phase = ends[0]
        XCTAssertFalse(player.focusPending)

        // The ending came before the view reported the sent ask's field
        // losing focus (a fast `busy` right after Return): a sent ask always
        // gave it up, so the focus is still asked for. The view settles it
        // at once when the field really has it (AskFieldEditingTests).
        let race = signedInModel()
        race.enterAskMode()
        race.fieldFocused = true
        race.phase = .running(Self.ex)
        XCTAssertTrue(race.fieldFocused, "precondition: the loss isn't reported yet")
        race.phase = .failed(AskWording.busy, exchange: Self.ex)
        XCTAssertTrue(race.focusPending)

        // A plan's end: its result (pending → answered) or its expiry
        // (pending → failed) gives the field focus too.
        for end in [ends[0], ends[1]] {
            let confirmed = signedInModel()
            confirmed.enterAskMode()
            confirmed.phase = .pending(Self.pending, Self.ex)
            XCTAssertFalse(confirmed.focusPending)
            confirmed.phase = end
            XCTAssertTrue(confirmed.focusPending, "pending → \(end)")
        }

        // A plan is not the end: its buttons have the keys.
        let plan = signedInModel()
        plan.enterAskMode()
        plan.phase = .running(Self.ex)
        plan.phase = .pending(Self.pending, Self.ex)
        XCTAssertFalse(plan.focusPending)
        XCTAssertFalse(plan.fieldFocused)

        // An answer on screen that changes (a CLI ask's) isn't a run ending.
        let shown = signedInModel()
        shown.enterAskMode()
        shown.phase = ends[0]
        shown.fieldFocused = true
        shown.fieldFocused = false
        shown.phase = ends[1]
        XCTAssertFalse(shown.focusPending)
    }

    /// The run ended while the popover was closed: a click opens the player,
    /// and the focus asked for the gone field must not keep the keys off.
    func test_runEndingWhileClosedLeavesTheKeysOnAfterAClick() {
        let model = signedInModel()
        model.enterAskMode()
        model.phase = .running(Self.ex)
        model.popoverDisappeared()
        model.phase = .answered(AskResult(status: .done), Self.ex)
        model.popoverWillOpen(viaShortcut: false)
        XCTAssertFalse(model.inAskMode)
        XCTAssertFalse(model.focusPending)
        XCTAssertTrue(PopoverKeys.enabled(fieldFocused: model.fieldFocused, focusPending: model.focusPending))
    }

    /// The plan hides the field: SwiftUI may never report the removed field
    /// losing focus, so the model clears it, and the popover keys work.
    func test_planClearsFieldFocus() {
        let model = signedInModel()
        model.enterAskMode()
        model.fieldFocused = true
        model.phase = .pending(Self.pending, Self.ex)
        XCTAssertFalse(model.fieldFocused)
        XCTAssertTrue(PopoverKeys.enabled(fieldFocused: model.fieldFocused, focusPending: model.focusPending))
    }

    /// When the plan was first shown, for its countdown: set once per plan,
    /// kept when the same plan comes back (a busy confirm).
    func test_planShownAt() {
        let model = signedInModel()
        var clock = Date(timeIntervalSinceReferenceDate: 1000)
        model.now = { clock }
        XCTAssertNil(model.planShownAt)
        model.phase = .pending(Self.pending, Self.ex)
        XCTAssertEqual(model.planShownAt, Date(timeIntervalSinceReferenceDate: 1000))
        clock += 30
        model.phase = .ready
        XCTAssertNil(model.planShownAt)
        model.phase = .pending(Self.pending, Self.ex)
        XCTAssertEqual(model.planShownAt, Date(timeIntervalSinceReferenceDate: 1000), "same plan: same start")
        let other = AskResult(status: .needsConfirmation,
                              pending: AskPending(id: "plan-2", lines: ["Play “Blue”"], canQueue: true, expiresInSec: 120))
        model.phase = .pending(other, Self.ex)
        XCTAssertEqual(model.planShownAt, Date(timeIntervalSinceReferenceDate: 1030))
    }

    func test_leavingClearsPendingFocus() {
        let model = signedInModel()
        model.enterAskMode()
        XCTAssertTrue(model.focusPending)
        model.leaveAskMode()
        XCTAssertFalse(model.focusPending)
        XCTAssertTrue(PopoverKeys.enabled(fieldFocused: model.fieldFocused, focusPending: model.focusPending))
    }

    func test_attachFollowsBeforeFirstOpen() async {
        let fake = FakeAskServing()
        let model = signedInModel()
        model.attach(fake)
        fake.publish(.running(Self.ex))
        await waitFor("running") { model.phase == .running(Self.ex) }
        model.popoverWillOpen(viaShortcut: false)
        XCTAssertTrue(model.inAskMode)
    }

    func test_ineligibleStateLeavesAskMode() {
        let model = signedInModel()
        model.enterAskMode()
        model.playerEligibilityChanged(false)
        XCTAssertFalse(model.inAskMode)
        model.playerEligibilityChanged(true)
        XCTAssertFalse(model.inAskMode)
    }

    func test_noAskModeWithoutAZone() {
        let model = signedInModel()
        XCTAssertTrue(model.playerEligible)
        model.playerEligibilityChanged(false)
        model.enterAskMode()
        XCTAssertFalse(model.inAskMode)
        model.popoverWillOpen(viaShortcut: true)
        XCTAssertFalse(model.inAskMode)
        model.phase = .running(Self.ex)
        model.popoverWillOpen(viaShortcut: false)
        XCTAssertFalse(model.inAskMode)
        model.playerEligibilityChanged(true)
        model.enterAskMode()
        XCTAssertTrue(model.inAskMode)
    }

    func test_signOutLeavesAskModeAndUnregistersHotkey() {
        let model = signedInModel()
        var seen: [Bool] = []
        model.onSignedInChange = { seen.append($0) }
        model.enterAskMode()
        model.signedIn = false
        XCTAssertFalse(model.inAskMode)
        XCTAssertEqual(seen.last, false)
    }

    // MARK: focus from the global shortcut

    func test_requestFocusPendsUntilTheFieldHasFocus() {
        let model = AskModel(service: nil)
        model.requestFocus()
        XCTAssertTrue(model.focusPending)
        model.fieldFocused = true
        XCTAssertFalse(model.focusPending)
    }

    func test_closingClearsPendingFocus() {
        let model = AskModel(service: nil)
        model.requestFocus()
        model.popoverDisappeared()
        XCTAssertFalse(model.focusPending)
    }

    func test_pendingFocusDisablesPopoverKeys() {
        XCTAssertTrue(PopoverKeys.enabled(fieldFocused: false, focusPending: false))
        XCTAssertFalse(PopoverKeys.enabled(fieldFocused: true, focusPending: false))
        XCTAssertFalse(PopoverKeys.enabled(fieldFocused: false, focusPending: true))
    }

    /// No field to type in (an ask running, a plan waiting): the shortcut's
    /// focus must not keep Space/arrows/M off.
    func test_noPendingFocusWithoutAField() {
        let noField: [AskModel.Phase] = [.running(Self.ex), .pending(Self.pending, Self.ex)]
        for phase in noField {
            let model = AskModel(service: nil)
            model.phase = phase
            model.requestFocus()
            XCTAssertFalse(model.focusPending, "\(phase)")

            let later = AskModel(service: nil)
            later.requestFocus()
            XCTAssertTrue(later.focusPending)
            later.phase = phase
            XCTAssertFalse(later.focusPending, "becoming \(phase)")
        }
    }

    func test_pendingFocusKeptForPhasesWithAField() {
        for phase: AskModel.Phase in [.ready, .answered(AskResult(status: .done), Self.ex), .failed("x")] {
            XCTAssertTrue(phase.canSubmit, "\(phase)")
            let model = AskModel(service: nil)
            model.phase = phase
            model.requestFocus()
            XCTAssertTrue(model.focusPending, "\(phase)")
        }
    }

    /// Our own fallback uses a curly apostrophe like the rest of Ask's wording.
    func test_describeFallbackIsCurly() {
        struct Odd: Error {}
        XCTAssertEqual(AskModel.describe(Odd()), "Centipede couldn’t run that ask. Try again.")
    }
}
