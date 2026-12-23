import Foundation
import os
import CentipedeCore
import CentipedeHub
import CentipedeTools
import OpenAIResponses

private let log = Logger(subsystem: CentipedeLog.subsystem, category: "ask")

/// Runs one model turn. `ChatGPTProvider` in the app; a scripted one in tests.
public protocol AskProvider: Sendable {
    func turn(_ request: TurnRequest) async throws -> TurnResult
}

extension ChatGPTProvider: AskProvider {}

public struct AskBudgets: Sendable {
    public var rounds: Int
    public var askTime: Duration
    public var planTime: Duration

    public init(rounds: Int = 3, askTime: Duration = .seconds(60), planTime: Duration = .seconds(30)) {
        self.rounds = rounds; self.askTime = askTime; self.planTime = planTime
    }

    /// The time to run a plan: a matched play takes about 1 s, so 2 s a pick,
    /// and never less than `planTime`.
    func planTime(forPicks count: Int) -> Duration { max(planTime, .seconds(2 * count)) }
}

/// What one ask came to. `choice` is set when the model chose (possibly
/// nothing); the service decides whether to play the picks now or hold them.
public struct AskLoopOutcome: Sendable {
    public var result: AskResult
    public var choice: AskPicks?
    public var zone: String
    /// The zone was playing (or loading) when the ask started.
    public var zoneWasPlaying: Bool
}

/// One ask: the model looks music up with read-only tools and ends by calling
/// `choose`. No tool the model can call changes anything.
public struct AskLoop: Sendable {
    let hub: any HubAPI
    let configDir: URL
    let provider: any AskProvider
    let model: String
    let budgets: AskBudgets
    let today: @Sendable () -> Date
    let moods: [String]?
    let onStep: @Sendable (AskLoopStep) -> Void

    /// `moods` nil reads the user's mood names from `CentipedePaths.moodsDir`.
    /// `onStep` is called synchronously as each offered tool starts and ends,
    /// and when a valid `choose` arrives.
    public init(hub: any HubAPI, configDir: URL, provider: any AskProvider, model: String,
                budgets: AskBudgets = AskBudgets(), today: @escaping @Sendable () -> Date = { Date() },
                moods: [String]? = nil, onStep: @escaping @Sendable (AskLoopStep) -> Void = { _ in }) {
        self.hub = hub; self.configDir = configDir; self.provider = provider
        self.model = model; self.budgets = budgets; self.today = today; self.moods = moods
        self.onStep = onStep
    }

    public func run(text: String, zone: String) async -> AskLoopOutcome {
        let progress = Progress()
        let started = ContinuousClock.now
        log.info("ask started")

        // Raced in unstructured tasks, so a hub or model call that ignores
        // cancellation can't hold the result past the budget.
        let askTime = budgets.askTime
        let finish: Result<AskFinish, Error> = await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<Result<AskFinish, Error>, Never>) in
                progress.onEnd(done)
                progress.setTimer(Task {
                    do { try await Task.sleep(for: askTime) } catch { return }
                    progress.end(.success(.timeout))
                })
                progress.setWork(Task {
                    do {
                        try await self.work(text: text, zone: zone, progress: progress)
                        progress.end(.success(.done))
                    } catch {
                        progress.end(.failure(error))
                    }
                })
            }
        } onCancel: {
            progress.end(.failure(CancellationError()))
        }

        let state = progress.snapshot()
        var outcome = AskLoopOutcome(result: AskResult(status: .done), choice: nil, zone: zone,
                                     zoneWasPlaying: state.zoneWasPlaying)
        switch finish {
        case .success(.done):
            outcome.choice = state.choice
            let reply = state.choice?.reply ?? ""
            let picked = !(state.choice?.picks.isEmpty ?? true)
            // "Nothing to play" only when nothing was picked; picks with no reply get no message.
            outcome.result = AskResult(status: .done,
                                       message: reply.isEmpty ? (picked ? nil : AskWording.noPick) : reply)
        case .success(.timeout):
            outcome.result = .failed(.timeout)
        case .failure(let error):
            outcome.result = .failed(AskErrorMapping.code(for: error))
        }
        let ms = (ContinuousClock.now - started).milliseconds
        if case .failure(let error) = finish, error is CancellationError {
            log.info("ask finished: stopped rounds=\(state.rounds, privacy: .public) ms=\(ms, privacy: .public)")
            return outcome
        }
        log.info("ask finished: status=\(outcome.result.status.rawValue, privacy: .public) error=\(outcome.result.error?.rawValue ?? "none", privacy: .public) rounds=\(state.rounds, privacy: .public) picks=\(outcome.choice?.picks.count ?? 0, privacy: .public) ms=\(ms, privacy: .public)")
        return outcome
    }

    // MARK: the loop

    private func work(text: String, zone: String, progress: Progress) async throws {
        let zones = try? await hub.zones()
        let queue = try? await hub.queue(zone: zone, limit: AskFirstMessage.upNextLimit + 1)
        let info = zones?.first { $0.id == zone }
        progress.setZoneWasPlaying(info?.state == "playing" || info?.state == "loading")

        let moods = self.moods ?? MoodReader(directory: CentipedePaths.moodsDir).availableNames()
        let lookups = AskTools.offered(configDir: configDir, moods: moods)
        let byName = Dictionary(lookups.map { ($0.spec.name, $0) }, uniquingKeysWith: { a, _ in a })
        let env = ToolEnvironment(hub: hub, configDir: configDir)

        var input: [InputItem] = [.userText(AskFirstMessage.build(
            zones: zones, queue: queue, zone: zone, today: today(), moods: moods, ask: text))]
        let rounds = max(1, budgets.rounds)
        for round in 1...rounds {
            try Task.checkCancellation()
            progress.setRounds(round)
            // The last round can only choose.
            let specs = round == rounds ? [AskChoose.spec] : lookups.map(\.spec) + [AskChoose.spec]
            let turn = try await provider.turn(TurnRequest(
                model: model, instructions: AskInstructions.text, input: input,
                namespace: AskInstructions.namespace, namespaceDescription: AskInstructions.namespaceDescription,
                tools: specs, reasoningEffort: "low", includeEncryptedReasoning: true, parallelToolCalls: true,
                toolChoice: .string("required")))
            try Task.checkCancellation()
            input += turn.reasoning.map { InputItem.raw($0) }

            if turn.calls.isEmpty {
                // A text-only turn means nothing fits.
                let reply = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
                progress.choose(AskPicks(picks: [], reply: reply))
                return
            }

            // `choose` ends the ask; when it's there, nothing else in the turn runs.
            let chooseCall = turn.calls.first { $0.name == AskChoose.name }
            var chooseError: AskChooseError?
            if let chooseCall {
                switch AskChoose.parse(chooseCall.arguments) {
                case .success(let choice):
                    log.info("ask: chose \(choice.picks.count, privacy: .public) picks in round \(round, privacy: .public)")
                    onStep(.choosing)
                    progress.choose(choice)
                    return
                case .failure(let error):
                    log.info("ask: choose rejected")
                    chooseError = error
                }
            }
            for call in turn.calls {
                try Task.checkCancellation()
                input.append(.functionCall(callId: call.callId, namespace: call.namespace,
                                           name: call.name, arguments: call.arguments))
                let output: String
                if call.callId == chooseCall?.callId, let chooseError {
                    output = AskOutputTrim.render(.failure(chooseError.message), maxItems: 0)
                } else if chooseCall != nil {
                    output = AskOutputTrim.render(.failure("Not run: choose was called."), maxItems: 0)
                } else if let tool = byName[call.name] {
                    let started = ContinuousClock.now
                    onStep(.toolStarted(call.name))
                    output = await AskTools.run(tool, arguments: call.arguments, env: env)
                    onStep(.toolEnded(call.name))
                    log.info("ask: ran \(call.name, privacy: .public) ms=\((ContinuousClock.now - started).milliseconds, privacy: .public)")
                } else {
                    // The name is the model's own text here, so it isn't logged.
                    log.info("ask: rejected a call to a tool that wasn't offered")
                    output = AskOutputTrim.render(.failure("Unknown tool: \(call.name)"), maxItems: 0)
                }
                input.append(.functionCallOutput(callId: call.callId, output: output))
            }
        }
        log.info("ask: no valid choose within \(rounds, privacy: .public) rounds")
    }
}

extension Duration {
    var milliseconds: Int64 { components.seconds * 1000 + components.attoseconds / 1_000_000_000_000_000 }
}

// MARK: - progress

/// How the ask's work and its timer race ended.
private enum AskFinish: Sendable { case done, timeout }

/// The ask's running state, shared between the work, the timer and `run`.
private final class Progress: @unchecked Sendable {
    struct Snapshot {
        var choice: AskPicks?
        var zoneWasPlaying = false
        var rounds = 0
    }

    private struct State {
        var snapshot = Snapshot()
        /// Set once, by the first of the work, the timer or a cancel.
        var end: Result<AskFinish, Error>?
        var waiter: CheckedContinuation<Result<AskFinish, Error>, Never>?
        var work: Task<Void, Never>?
        var timer: Task<Void, Never>?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func snapshot() -> Snapshot { lock.withLock { $0.snapshot } }

    /// Updates are ignored once the ask has ended.
    private func update(_ change: (inout Snapshot) -> Void) {
        lock.withLock { s in if s.end == nil { change(&s.snapshot) } }
    }

    func setRounds(_ n: Int) { update { $0.rounds = n } }
    func setZoneWasPlaying(_ playing: Bool) { update { $0.zoneWasPlaying = playing } }
    func choose(_ choice: AskPicks) { update { $0.choice = choice } }

    /// `done` is resumed with the end, now if it has come already.
    func onEnd(_ done: CheckedContinuation<Result<AskFinish, Error>, Never>) {
        let end = lock.withLock { s -> Result<AskFinish, Error>? in
            if s.end == nil { s.waiter = done }
            return s.end
        }
        if let end { done.resume(returning: end) }
    }

    func setWork(_ task: Task<Void, Never>) {
        let ended = lock.withLock { s -> Bool in s.work = task; return s.end != nil }
        if ended { task.cancel() }
    }

    func setTimer(_ task: Task<Void, Never>) {
        let ended = lock.withLock { s -> Bool in s.timer = task; return s.end != nil }
        if ended { task.cancel() }
    }

    /// The first call ends the ask: later updates are ignored and the work
    /// and timer are cancelled.
    func end(_ result: Result<AskFinish, Error>) {
        let taken = lock.withLock { s -> (CheckedContinuation<Result<AskFinish, Error>, Never>?, Task<Void, Never>?, Task<Void, Never>?)? in
            guard s.end == nil else { return nil }
            s.end = result
            defer { s.waiter = nil }
            return (s.waiter, s.work, s.timer)
        }
        guard let taken else { return }
        taken.1?.cancel()
        taken.2?.cancel()
        taken.0?.resume(returning: result)
    }
}
