import Foundation
import Observation
import CentipedeAsk
import CentipedeHub

/// What Ask mode needs: asks and confirms go through the
/// hub (which resolves the zone), activity and sign-in state come from the
/// `AskService`. Tests use a fake.
protocol AskServing: Sendable {
    func ask(_ r: AskRequest) async throws -> AskResult
    func confirm(_ r: AskConfirmRequest) async throws -> AskResult
    /// Ends the running ask early (Stop); a confirmed plan's run goes on.
    func stop() async
    func activity() -> AsyncStream<AskActivity>
    /// Reads `chatgpt.json` only; no network.
    func isSignedIn() async -> Bool
}

#if !CENTIPEDE_FIXTURES
/// The real app's: the embedded hub and the `AskService` it hands asks to.
struct LiveAskServing: AskServing {
    let hub: Hub
    let service: AskService

    func ask(_ r: AskRequest) async throws -> AskResult { try await hub.ask(r) }
    func confirm(_ r: AskConfirmRequest) async throws -> AskResult { try await hub.askConfirm(r) }
    func stop() async { await service.stop() }
    func activity() -> AsyncStream<AskActivity> { service.activity() }
    func isSignedIn() async -> Bool { await service.askHealth().signedIn }
}
#endif

/// The popover's ask state. Owned by `AppModel`, so it outlives the popover:
/// an ask keeps running (in `AskService`) when the popover closes, and
/// reopening shows its result or the pending plan. Never logs the ask text
/// or the model's answer.
@MainActor
@Observable
final class AskModel {
    enum Phase: Equatable {
        case ready
        case running(AskExchange)
        case answered(AskResult, AskExchange)
        case pending(AskResult, AskExchange)
        /// The words to show, the ask's error code when there is one
        /// (`planLimit` adds the View ChatGPT usage link), the exchange it
        /// ended, and what had already run before it (a refused Play keeps
        /// the steps that ran before the hold).
        case failed(String, code: AskErrorCode? = nil, exchange: AskExchange? = nil, ran: [AskAction] = [])

        /// A new ask can be sent in this phase. The field takes typing in
        /// every phase: disabling it while it was being edited left the sent
        /// text on screen after `submit` cleared the draft (centipede-5io).
        var canSubmit: Bool {
            switch self {
            case .ready, .answered, .failed: true
            case .running, .pending: false
            }
        }

        /// Stop can end what runs: an ask, its model work or its own picks,
        /// but not a confirmed plan's run (Play / Queue instead), which the
        /// user just chose. Covers an ask from the CLI too.
        var canStop: Bool {
            guard case .running(let exchange) = self else { return false }
            return !exchange.trail.isConfirming
        }
    }

    var phase: Phase = .ready {
        didSet {
            // Nothing to send yet: the shortcut's focus must not keep the keys off.
            if !phase.canSubmit { focusPending = false }
            if phase != oldValue { confirmNote = nil }
            if let text = AskAnnouncement.text(from: oldValue, to: phase) { announce(text) }
            if case .pending(let result, _) = phase {
                // The field is hidden while a plan waits, and SwiftUI may
                // never report the removed field losing focus. It gets
                // focus back once a new ask can be sent.
                fieldFocused = false
                if let id = result.pending?.id, id != shownPlan?.id {
                    shownPlan = (id, now())
                    scheduleArm()
                }
                planShownAt = shownPlan?.at
            } else {
                planShownAt = nil
            }
            // A run that ends (answered, failed, stopped, a plan's Cancel or
            // result) gives the field focus back, so the next ask needs no
            // click (centipede-8ef). Not while a plan waits: its buttons have
            // the keys. After a run `fieldFocused` may be stale (the ending
            // came before the view reported the sent ask's field losing
            // focus), so it's asked for anyway; the view settles it at once
            // when the field really has it (`AskModeView`).
            if !oldValue.canSubmit, phase.canSubmit, inAskMode { requestFocus() }
        }
    }
    var draft = ""
    /// Speaks a phase change to VoiceOver (`AskAnnouncement`); tests set it.
    @ObservationIgnored var announce: (String) -> Void = { AskAnnouncement.post($0) }
    /// The clock for `planShownAt`; tests set it.
    @ObservationIgnored var now: () -> Date = Date.init
    /// When the waiting plan was first shown here, for its expiry countdown
    /// (its `expiresInSec` counts from about then); nil with no plan waiting.
    private(set) var planShownAt: Date?
    /// The last plan shown and when: the same plan back (a busy confirm)
    /// keeps its start.
    @ObservationIgnored private var shownPlan: (id: String, at: Date)?
    /// Bumped once a plan's arm delay has passed, so `planArmed` is re-read.
    private var armTick = 0
    @ObservationIgnored private var armTask: Task<Void, Never>?

    private func scheduleArm() {
        armTask?.cancel()
        armTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(AskPlan.armDelay))
            guard !Task.isCancelled else { return }
            self?.armTick += 1
        }
    }
    /// True while the ask field has keyboard focus: the popover's bare-key
    /// shortcuts (Space, arrows, M) stand down so typing reaches the field.
    var fieldFocused = false {
        didSet { if fieldFocused { focusPending = false } }
    }
    /// The global shortcut asked for the field: it takes focus as soon as it
    /// shows, and Space/arrows/M stay off until it has, so typing straight
    /// after the shortcut never reaches the playback keys.
    private(set) var focusPending = false
    /// The popover shows Ask mode (the ask view) instead of the player.
    private(set) var inAskMode = false
    /// Whether ChatGPT sign-in is saved. Ask mode needs it; signing out
    /// leaves Ask mode, except when an ask found the session gone: its
    /// failure stays on screen until Escape or the popover closes (a click
    /// reopens it on the player, and Ask mode can't be entered signed out).
    /// Signing in clears that failure.
    var signedIn = false {
        didSet {
            if signedIn {
                if case .failed(_, .notSignedIn, _, _) = phase { phase = .ready }
            } else if !keepAskModeOnSignOut {
                leaveAskMode()
            }
            onSignedInChange?(signedIn)
        }
    }
    /// Set while an ask's `notSignedIn` result signs the model out.
    @ObservationIgnored private var keepAskModeOnSignOut = false
    /// The app re-applies the global shortcut (it is off while signed out).
    @ObservationIgnored var onSignedInChange: ((Bool) -> Void)?
    /// Under the plan's buttons after a confirm the service refused as busy;
    /// cleared on the next confirm or phase change.
    private(set) var confirmNote: String?

    /// The last value `playerEligibilityChanged` got: a zone is on screen.
    /// True until the first call.
    private(set) var playerEligible = true

    /// Opens Ask mode with the field focused. Needs sign-in and a zone on screen.
    func enterAskMode() {
        guard signedIn, playerEligible else { return }
        inAskMode = true
        requestFocus()
    }

    /// Back to the player. SwiftUI may never report the removed field losing
    /// focus, so focus is cleared here.
    func leaveAskMode() {
        inAskMode = false
        fieldFocused = false
        focusPending = false
    }

    /// The pill.
    func toggleAskMode() {
        if inAskMode { leaveAskMode() } else { enterAskMode() }
    }

    /// Before the popover shows. The shortcut opens Ask mode; a click opens
    /// it only while an ask runs or a plan waits.
    func popoverWillOpen(viaShortcut: Bool) {
        if viaShortcut {
            enterAskMode()
            return
        }
        switch phase {
        case .running, .pending: inAskMode = signedIn && playerEligible
        default: inAskMode = false
        }
        // A run that ended while the popover was closed asked for the field;
        // on the player that focus would only keep the keys off.
        if !inAskMode { focusPending = false }
    }

    /// Escape in Ask mode stops a running ask, cancels a waiting plan (as
    /// Cancel does), else leaves Ask mode; false when not in it (the popover
    /// closes).
    func handleEscape() -> Bool {
        guard inAskMode else { return false }
        if phase.canStop {
            stop()
            return true
        }
        if case .pending = phase {
            confirm(.cancel)  // ignored while a confirm is in flight
            return true
        }
        leaveAskMode()
        return true
    }

    /// The player went somewhere Ask can't follow (no zone on screen).
    func playerEligibilityChanged(_ eligible: Bool) {
        playerEligible = eligible
        if !eligible { leaveAskMode() }
    }

    /// The global shortcut opened the popover.
    func requestFocus() { focusPending = phase.canSubmit }

    /// The popover closed: a pending focus goes with it.
    func popoverDisappeared() { focusPending = false }

    @ObservationIgnored private var service: (any AskServing)?
    @ObservationIgnored private var following: Task<Void, Never>?
    /// The latest call's task, so tests can wait for it.
    @ObservationIgnored private(set) var work: Task<Void, Never>?
    /// A confirm is in flight: the plan's buttons are disabled, and a second
    /// click must not send another (the plan is used up, so it would answer
    /// "expired" over the real result).
    private(set) var confirming = false
    /// Cancel went back to the field at once; swallow the service's
    /// `.finished` for the dropped plan when it arrives.
    @ObservationIgnored private var swallowCancelled = false

    /// Touches nothing: no status read, no subscription.
    init(service: (any AskServing)?) {
        self.service = service
    }

    /// The real app builds its `AskService` with the hub, after this model
    /// exists. Set once. Follows the activity at once, so an ask from the
    /// CLI before the popover first opens is already on screen.
    func attach(_ service: any AskServing) {
        guard self.service == nil else { return }
        self.service = service
        follow(service)
    }

    /// Reads whether the user is signed in (`chatgpt.json` only; no network).
    func refreshSignedIn() {
        guard let service else { return }
        work = Task {
            signedIn = await service.isSignedIn()
        }
    }

    /// The popover opened. A result or plan on screen stays.
    func popoverAppeared() {
        // Nothing has focus when the popover opens (see
        // `StatusItemController.clearInitialFocus`); a stale true would keep
        // Space/arrows/M off. The shortcut's focus comes from `focusPending`.
        fieldFocused = false
        guard let service else { return }
        follow(service)
    }

    /// Sends the draft (trimmed; empty is ignored) for `zone`, nil meaning
    /// the hub's now-playing default. Ignored while an ask runs or a plan
    /// waits: the draft stays for later. True when it sent.
    @discardableResult
    func submit(zone: String?) -> Bool {
        guard send(draft, zone: zone) else { return false }
        draft = ""
        return true
    }

    /// An example row on the ready screen: sends `text` at once, as Return
    /// sends the draft, and ignored in the same phases. The draft stays.
    @discardableResult
    func submitExample(_ text: String, zone: String?) -> Bool {
        send(text, zone: zone)
    }

    private func send(_ raw: String, zone: String?) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let service, phase.canSubmit, !text.isEmpty else { return false }
        follow(service)
        let sent = AskExchange(text: text, trail: AskTrail(), reply: nil)
        phase = .running(sent)
        work = Task {
            do {
                // The service publishes everything but `busy` on the
                // activity stream; with no handler the hub answers without
                // publishing, so a phase still running takes the answer.
                let result = try await service.ask(AskRequest(text: text, zone: zone))
                if result.status == .busy {
                    phase = .failed(AskWording.busy, exchange: sent)
                } else if case .running(let exchange) = phase {
                    show(result, exchange)
                }
            } catch {
                phase = .failed(Self.describe(error), exchange: currentExchange)
            }
        }
        return true
    }

    /// The Stop button (or Escape) while an ask runs. The service ends it
    /// as `done` "Stopped." with the picks that ran, which arrives like any
    /// answer (activity, or the ask's own result); it isn't a failure.
    func stop() {
        guard let service, phase.canStop else { return }
        Task { await service.stop() }
    }

    /// Return may confirm the waiting plan (`AskPlan.armed`); the plan's
    /// default-action shortcut is only on while this is true.
    var planArmed: Bool {
        _ = armTick  // observed: flips when the arm delay has passed
        guard case .pending = phase else { return false }
        return AskPlan.armed(shownAt: planShownAt, now: now(), draft: draft)
    }

    /// Return on the plan: Play now (or Go ahead) once armed, else nothing.
    func confirmViaReturn() {
        guard planArmed else { return }
        confirm(.run)
    }

    /// Play / Queue instead / Cancel on the pending plan.
    func confirm(_ choice: AskChoice) {
        guard let service, !confirming, case .pending(let result, let exchange) = phase,
              let pending = result.pending else { return }
        follow(service)
        confirming = true
        confirmNote = nil
        if choice == .cancel {
            phase = .ready
            swallowCancelled = true
        }
        work = Task {
            defer { confirming = false }
            do {
                let answer = try await service.confirm(AskConfirmRequest(id: pending.id, choice: choice))
                if answer.status == .busy {
                    // Nothing was published; the plan and its buttons stay.
                    swallowCancelled = false
                    phase = .pending(result, exchange)
                    confirmNote = AskWording.busy
                }
            } catch {
                // Nothing was published for a refused confirm.
                if choice == .cancel {
                    swallowCancelled = false
                } else {
                    phase = .failed(Self.describe(error), exchange: exchange,
                                    ran: result.actions.filter { $0.state == .ran })
                }
            }
        }
    }

    // MARK: Activity

    private func follow(_ service: any AskServing) {
        guard following == nil else { return }
        let stream = service.activity()
        following = Task { [weak self] in
            for await activity in stream {
                guard let self else { return }
                self.apply(activity)
            }
        }
    }

    private func apply(_ activity: AskActivity) {
        switch activity {
        case .idle:
            // The plan expired (Decision 19). Only a plan goes: a result on
            // screen stays, and a just-sent ask's `.running` is on its way.
            if case .pending = phase { phase = .ready }
        case .running(let exchange):
            phase = .running(exchange)
        case .finished(let result, let exchange):
            if swallowCancelled {
                swallowCancelled = false
                return
            }
            show(result, exchange)
        }
    }

    private var currentExchange: AskExchange? {
        switch phase {
        case .ready: nil
        case .running(let ex), .answered(_, let ex), .pending(_, let ex): ex
        case .failed(_, _, let ex, _): ex
        }
    }

    private func show(_ result: AskResult, _ exchange: AskExchange) {
        switch result.status {
        case .done: phase = .answered(result, exchange)
        case .needsConfirmation: phase = .pending(result, exchange)
        case .busy: phase = .failed(AskWording.busy, exchange: exchange)
        case .failed:
            let code = result.error ?? .model
            phase = .failed(AskWording.text(for: code), code: code, exchange: exchange)
            if code == .notSignedIn {
                // The session is gone: the shortcut goes at once, but the
                // failure (with Settings…) stays until Escape or the popover closes.
                keepAskModeOnSignOut = true
                signedIn = false
                keepAskModeOnSignOut = false
            }
        }
    }

    /// A thrown hub error's own message (e.g. "That plan expired or was
    /// replaced."); never the ask text.
    static func describe(_ error: Error) -> String {
        if let e = error as? HubError { return e.message }
        return "Centipede couldn’t run that ask. Try again."
    }
}
