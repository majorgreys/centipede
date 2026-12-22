import Foundation
import Observation
import CentipedeAsk
import CentipedeHub

/// What the popover's ask section needs: asks and confirms go through the
/// hub (which resolves the zone), activity and sign-in state come from the
/// `AskService`. Tests use a fake.
protocol AskServing: Sendable {
    func ask(_ r: AskRequest) async throws -> AskResult
    func confirm(_ r: AskConfirmRequest) async throws -> AskResult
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
        case field
        case signedOut
        case running(String)
        case answered(AskResult)
        case pending(AskResult)
        /// The words to show, and the ask's error code when there is one
        /// (`planLimit` adds the Usage link).
        case failed(String, code: AskErrorCode? = nil)

        /// The ask section shows the "Ask…" field in this phase.
        var showsField: Bool {
            switch self {
            case .field, .answered, .failed: true
            case .signedOut, .running, .pending: false
            }
        }
    }

    var phase: Phase = .field {
        // No field to focus: the shortcut's focus must not keep the keys off.
        didSet { if !phase.showsField { focusPending = false } }
    }
    var draft = ""
    /// True while the ask field has keyboard focus: the popover's bare-key
    /// shortcuts (Space, arrows, M) stand down so typing reaches the field.
    var fieldFocused = false {
        didSet { if fieldFocused { focusPending = false } }
    }
    /// The global shortcut asked for the field: it takes focus as soon as it
    /// shows, and Space/arrows/M stay off until it has, so typing straight
    /// after the shortcut never reaches the playback keys.
    private(set) var focusPending = false

    /// The global shortcut opened the popover.
    func requestFocus() { focusPending = phase.showsField }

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
    /// exists. Set once.
    func attach(_ service: any AskServing) {
        guard self.service == nil else { return }
        self.service = service
    }

    /// The popover opened: start following the service and read whether
    /// the user is signed in (no network). A result or plan on screen stays.
    func popoverAppeared() {
        // Nothing has focus when the popover opens (see
        // `StatusItemController.clearInitialFocus`); a stale true would keep
        // Space/arrows/M off.
        fieldFocused = false
        guard let service else { return }
        follow(service)
        work = Task {
            let signedIn = await service.isSignedIn()
            switch phase {
            case .field, .signedOut: phase = signedIn ? .field : .signedOut
            default: break
            }
        }
    }

    /// Sends the draft (trimmed; empty is ignored) for `zone`, nil meaning
    /// the hub's now-playing default.
    func submit(zone: String?) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let service, !text.isEmpty else { return }
        follow(service)
        draft = ""
        phase = .running(text)
        work = Task {
            do {
                // The service publishes everything but `busy` on the
                // activity stream; with no handler the hub answers without
                // publishing, so a phase still running takes the answer.
                let result = try await service.ask(AskRequest(text: text, zone: zone))
                if result.status == .busy {
                    phase = .failed(AskWording.busy)
                } else if case .running = phase {
                    show(result)
                }
            } catch {
                phase = .failed(Self.describe(error))
            }
        }
    }

    /// Play / Queue instead / Cancel on the pending plan.
    func confirm(_ choice: AskChoice) {
        guard let service, !confirming, case .pending(let result) = phase, let pending = result.pending else { return }
        follow(service)
        confirming = true
        if choice == .cancel {
            phase = .field
            swallowCancelled = true
        }
        work = Task {
            defer { confirming = false }
            do {
                let result = try await service.confirm(AskConfirmRequest(id: pending.id, choice: choice))
                if result.status == .busy {
                    swallowCancelled = false
                    phase = .failed(AskWording.busy)
                }
            } catch {
                // Nothing was published for a refused confirm.
                if choice == .cancel {
                    swallowCancelled = false
                } else {
                    phase = .failed(Self.describe(error))
                }
            }
        }
    }

    /// Closes a result or a failure; back to the field.
    func dismiss() {
        phase = .field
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
            if case .pending = phase { phase = .field }
        case .running(let text):
            phase = .running(text)
        case .finished(let result):
            if swallowCancelled {
                swallowCancelled = false
                return
            }
            show(result)
        }
    }

    private func show(_ result: AskResult) {
        switch result.status {
        case .done: phase = .answered(result)
        case .needsConfirmation: phase = .pending(result)
        case .busy: phase = .failed(AskWording.busy)
        case .failed:
            let code = result.error ?? .model
            phase = code == .notSignedIn ? .signedOut : .failed(AskWording.text(for: code), code: code)
        }
    }

    /// A thrown hub error's own message (e.g. "That plan expired or was
    /// replaced."); never the ask text.
    private static func describe(_ error: Error) -> String {
        if let e = error as? HubError { return e.message }
        return "Centipede couldn't run that ask. Try again."
    }
}
