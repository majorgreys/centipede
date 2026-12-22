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
    private let stream: AsyncStream<AskActivity>
    private let cont: AsyncStream<AskActivity>.Continuation

    var signedIn = true
    var holdAsk = false
    /// False: answer without publishing, like the hub with no handler.
    var publishes = true
    var askResult = AskResult(status: .done, message: "Queued “Crescent”.",
                              actions: [AskAction(state: .ran, line: "Queue “Crescent” after the current track")])
    var confirmResult = AskResult(status: .done)
    var confirmError: Error?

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
        if publishes { cont.yield(.running(text: r.text)) }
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
        if publishes { cont.yield(.finished(askResult)) }
        return askResult
    }

    func confirm(_ r: AskConfirmRequest) async throws -> AskResult {
        record("confirm")
        lock.withLock { _confirms.append(r) }
        if let confirmError { throw confirmError }
        cont.yield(.finished(confirmResult))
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

    func test_initTouchesNothing() async {
        let fake = FakeAskServing()
        let model = AskModel(service: fake)
        await Task.yield()
        XCTAssertEqual(fake.calls, [])
        XCTAssertEqual(model.phase, .field)
    }

    func test_appearedReadsStatusOnly() async {
        let signedOut = FakeAskServing()
        signedOut.signedIn = false
        let model = AskModel(service: signedOut)
        model.popoverAppeared()
        await model.work?.value
        XCTAssertEqual(signedOut.calls.filter { $0 == "isSignedIn" }.count, 1)
        XCTAssertFalse(signedOut.calls.contains("ask"))
        XCTAssertFalse(signedOut.calls.contains("confirm"))
        XCTAssertEqual(model.phase, .signedOut)

        let signedIn = FakeAskServing()
        let other = AskModel(service: signedIn)
        other.phase = .signedOut
        other.popoverAppeared()
        await other.work?.value
        XCTAssertEqual(signedIn.calls.filter { $0 == "isSignedIn" }.count, 1)
        XCTAssertEqual(other.phase, .field)
    }

    /// Reopening the popover keeps a result or a pending plan on screen.
    func test_appearedKeepsResult() async {
        let fake = FakeAskServing()
        let model = AskModel(service: fake)
        model.phase = .pending(Self.pending)
        model.popoverAppeared()
        await model.work?.value
        XCTAssertEqual(model.phase, .pending(Self.pending))
    }

    func test_submitShowsRunningThenAnswered() async {
        let fake = FakeAskServing()
        fake.holdAsk = true
        let model = AskModel(service: fake)
        model.draft = "  x  "
        model.submit(zone: "office")
        XCTAssertEqual(model.draft, "")
        XCTAssertEqual(model.phase, .running("x"))
        await waitFor("the ask sent") { !fake.asks.isEmpty }
        XCTAssertEqual(fake.asks, [AskRequest(text: "x", zone: "office")])
        await waitFor("running published") { model.phase == .running("x") }

        fake.release()
        await waitFor("answered") { model.phase == .answered(fake.askResult) }
    }

    func test_closingPopoverKeepsAsk() async {
        let fake = FakeAskServing()
        fake.holdAsk = true
        let model = AskModel(service: fake)
        do {
            var draft = "queue crescent"
            let view = AskSection(phase: model.phase, draft: Binding(get: { draft }, set: { draft = $0 }))
            _ = view
            model.draft = draft
            model.submit(zone: "office")
        }
        // The view is gone; the model (owned by the app) and its ask go on.
        await waitFor("running") { model.phase == .running("queue crescent") }
        fake.release()
        await waitFor("answered") { model.phase == .answered(fake.askResult) }
        XCTAssertEqual(fake.calls.filter { $0 == "ask" }.count, 1)
    }

    func test_pendingResultShowsPlan() async {
        let fake = FakeAskServing()
        fake.askResult = Self.pending
        let model = AskModel(service: fake)
        model.draft = "play crescent"
        model.submit(zone: "office")
        await waitFor("pending") { model.phase == .pending(Self.pending) }
    }

    func test_confirmSendsThePlanId() async {
        let fake = FakeAskServing()
        fake.confirmResult = AskResult(status: .done, actions: [AskAction(state: .ran, line: "Play “Crescent”")])
        let model = AskModel(service: fake)
        model.popoverAppeared()
        await model.work?.value
        model.phase = .pending(Self.pending)
        model.confirm(.queue)
        await model.work?.value
        XCTAssertEqual(fake.confirms, [AskConfirmRequest(id: "plan-1", choice: .queue)])
        await waitFor("answered") { model.phase == .answered(fake.confirmResult) }
    }

    func test_confirmOfReplacedPlanShowsExpired() async {
        let fake = FakeAskServing()
        fake.confirmError = HubError(.notFound, "That plan expired or was replaced.")
        let model = AskModel(service: fake)
        model.phase = .pending(Self.pending)
        model.confirm(.run)
        await model.work?.value
        XCTAssertEqual(model.phase, .failed("That plan expired or was replaced."))
    }

    /// Cancel goes back to the field, even when the service's `.finished`
    /// for the cancelled plan arrives after the confirm call returns.
    func test_cancelReturnsToField() async {
        let fake = FakeAskServing()
        fake.confirmResult = AskResult(status: .done, actions: [AskAction(state: .dropped, line: "Play “Crescent”")])
        let model = AskModel(service: fake)
        model.popoverAppeared()
        await model.work?.value
        model.phase = .pending(Self.pending)
        model.confirm(.cancel)
        XCTAssertEqual(model.phase, .field)
        await model.work?.value
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(model.phase, .field)
        XCTAssertEqual(fake.confirms, [AskConfirmRequest(id: "plan-1", choice: .cancel)])
    }

    func test_emptyDraftIgnored() async {
        let fake = FakeAskServing()
        let model = AskModel(service: fake)
        model.draft = "   "
        model.submit(zone: "office")
        await model.work?.value
        XCTAssertFalse(fake.calls.contains("ask"))
        XCTAssertEqual(model.phase, .field)
    }

    func test_notSignedInResultShowsSignedOut() async {
        let fake = FakeAskServing()
        fake.askResult = .failed(.notSignedIn)
        let model = AskModel(service: fake)
        model.draft = "x"
        model.submit(zone: nil)
        await waitFor("signed out") { model.phase == .signedOut }
    }

    func test_failureUsesTheWording() async {
        let fake = FakeAskServing()
        fake.askResult = .failed(.planLimit)
        let model = AskModel(service: fake)
        model.draft = "x"
        model.submit(zone: nil)
        await waitFor("failed") {
            model.phase == .failed("You've hit your ChatGPT plan's usage limit.", code: .planLimit)
        }
    }

    /// The hub with no handler answers `not_signed_in` without publishing.
    func test_unpublishedAnswerIsShown() async {
        let fake = FakeAskServing()
        fake.publishes = false
        fake.askResult = .failed(.notSignedIn)
        let model = AskModel(service: fake)
        model.draft = "x"
        model.submit(zone: nil)
        await model.work?.value
        XCTAssertEqual(model.phase, .signedOut)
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
        model.phase = .pending(Self.pending)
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
        let model = AskModel(service: fake)
        model.draft = "x"
        model.submit(zone: nil)
        await waitFor("busy") { model.phase == .failed(AskWording.busy) }
    }

    /// Decision 19: the plan expiring (the service goes `.idle`) returns to the field.
    func test_planExpiryReturnsToField() async {
        let fake = FakeAskServing()
        let model = AskModel(service: fake)
        model.popoverAppeared()
        await model.work?.value
        fake.publish(.finished(Self.pending))
        await waitFor("pending") { model.phase == .pending(Self.pending) }
        fake.publish(.idle)
        await waitFor("field") { model.phase == .field }
    }

    /// An ask from the CLI shows up in the popover too.
    func test_followsAsksFromElsewhere() async {
        let fake = FakeAskServing()
        let model = AskModel(service: fake)
        model.popoverAppeared()
        await model.work?.value
        fake.publish(.running(text: "from the cli"))
        await waitFor("running") { model.phase == .running("from the cli") }
    }

    func test_dismissReturnsToField() {
        let model = AskModel(service: nil)
        model.phase = .failed("x")
        model.dismiss()
        XCTAssertEqual(model.phase, .field)
    }

    /// Fixture builds: no service, so nothing is read and nothing is sent.
    func test_noServiceDoesNothing() async {
        let model = AskModel(service: nil)
        model.popoverAppeared()
        model.draft = "x"
        model.submit(zone: "office")
        await model.work?.value
        XCTAssertEqual(model.phase, .field)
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

    /// No field to focus (not signed in, an ask running, a plan waiting):
    /// the shortcut's focus must not keep Space/arrows/M off.
    func test_noPendingFocusWithoutAField() {
        let noField: [AskModel.Phase] = [.signedOut, .running("x"), .pending(Self.pending)]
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
        for phase: AskModel.Phase in [.field, .answered(AskResult(status: .done)), .failed("x")] {
            let model = AskModel(service: nil)
            model.phase = phase
            model.requestFocus()
            XCTAssertTrue(model.focusPending, "\(phase)")
        }
    }
}
