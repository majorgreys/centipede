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

/// A call the confirm rule held back, ready to run as it stands (zone and
/// output already injected).
public struct HeldCall: Sendable, Equatable {
    public var name: String
    public var args: [String: JSONValue]
    public var line: String
    public var kind: CallKind

    public init(name: String, args: [String: JSONValue], line: String, kind: CallKind) {
        self.name = name; self.args = args; self.line = line; self.kind = kind
    }
}

/// What one ask came to. `result.pending` is always nil: the service turns
/// `held` into the plan. `snapshot` and `ledger` are the ask's own, for
/// judging and recording the held calls when the plan runs.
public struct AskLoopOutcome: Sendable {
    public var result: AskResult
    public var held: [HeldCall]
    public var zone: String
    public var snapshot: ZoneSnapshot
    public var ledger: VolumeLedger
    public var titles: AskTitles
}

public struct AskBudgets: Sendable {
    public var rounds: Int
    public var askTime: Duration
    public var planTime: Duration

    public init(rounds: Int = 5, askTime: Duration = .seconds(60), planTime: Duration = .seconds(30)) {
        self.rounds = rounds; self.askTime = askTime; self.planTime = planTime
    }
}

/// One ask: model turn → run or hold its tool calls → repeat, within the
/// round and time budgets. Reads always run; changes run until the first
/// interrupting call, and every acting call from then on is held.
public struct AskLoop: Sendable {
    let hub: any HubAPI
    let configDir: URL
    let provider: any AskProvider
    let model: String
    let budgets: AskBudgets

    public init(hub: any HubAPI, configDir: URL, provider: any AskProvider, model: String,
                budgets: AskBudgets = AskBudgets()) {
        self.hub = hub; self.configDir = configDir; self.provider = provider
        self.model = model; self.budgets = budgets
    }

    public func run(text: String, zone: String) async -> AskLoopOutcome {
        let progress = Progress(zone: zone)
        let started = ContinuousClock.now
        log.info("ask started")

        // Raced in unstructured tasks, as `PlanRunner` does, so a hub call
        // that ignores cancellation can't hold the result past the budget.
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

        let outcome: AskLoopOutcome
        switch finish {
        case .success(.done):
            outcome = progress.outcome()
        case .success(.timeout):
            outcome = progress.failed(.timeout)
        case .failure(let error):
            outcome = progress.failed(AskErrorMapping.code(for: error))
        }
        let ms = (ContinuousClock.now - started).milliseconds
        log.info("ask finished: status=\(outcome.result.status.rawValue, privacy: .public) error=\(outcome.result.error?.rawValue ?? "none", privacy: .public) rounds=\(progress.rounds, privacy: .public) held=\(outcome.held.count, privacy: .public) ms=\(ms, privacy: .public)")
        return outcome
    }

    // MARK: the loop

    private func work(text: String, zone: String, progress: Progress) async throws {
        let offered = AskToolsLegacy.offered(configDir: configDir)
        let tools = Dictionary(offered.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        let specs = AskToolsLegacy.specs(offered)

        let zones = try? await hub.zones()
        let snapshot = await Self.snapshot(zones: zones, hub: hub, zone: zone, configDir: configDir)
        progress.start(snapshot: snapshot, zones: zones ?? [])
        let summary = await Self.zoneSummary(zones: zones, hub: hub, zone: zone)
        let output = AskToolsLegacy.pinnedOutput(zone: zone, in: snapshot)
        let env = ToolEnvironment(hub: hub, configDir: configDir)

        var input: [InputItem] = [.userText("\(summary)\n\nAsk: \(text)")]
        for round in 1...max(1, budgets.rounds) {
            try Task.checkCancellation()
            progress.setRounds(round)
            let turn = try await provider.turn(TurnRequest(
                model: model, instructions: AskInstructions.text, input: input,
                namespace: AskInstructions.namespace, namespaceDescription: AskInstructions.namespaceDescription,
                tools: specs, reasoningEffort: "low", includeEncryptedReasoning: true, parallelToolCalls: nil))
            try Task.checkCancellation()
            input += turn.reasoning.map { InputItem.raw($0) }
            if turn.calls.isEmpty {
                let message = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
                progress.finish(message: message.isEmpty ? nil : message)
                return
            }
            for call in turn.calls {
                try Task.checkCancellation()
                // The model's own arguments go back in the history, never the injected ones.
                input.append(.functionCall(callId: call.callId, namespace: call.namespace,
                                           name: call.name, arguments: call.arguments))
                let result = await handle(call, tools: tools, zone: zone, output: output, env: env, progress: progress)
                input.append(.functionCallOutput(callId: call.callId, output: result))
            }
        }
        progress.stoppedAtBudget("Stopped after \(budgets.rounds) steps.")
    }

    /// Runs or holds one call and returns the text the model gets for it.
    private func handle(
        _ call: FunctionCall, tools: [String: ToolDefinition], zone: String, output: String?,
        env: ToolEnvironment, progress: Progress
    ) async -> String {
        guard let tool = tools[call.name] else {
            // The name is the model's own text here, so it isn't logged.
            log.info("ask: rejected a call to a tool that wasn't offered")
            return AskOutputTrim.renderLegacy(.failure("Unknown tool: \(call.name)"))
        }
        guard let parsed = Self.parseArguments(call.arguments) else {
            log.info("ask: rejected call to \(call.name, privacy: .public) (bad arguments)")
            return AskOutputTrim.renderLegacy(.failure("The arguments are not a JSON object."))
        }
        let args = AskToolsLegacy.injectZone(parsed, zone: zone, output: output, into: tool)
        let (snapshot, ledger, titles, holding) = progress.judgeState()
        let kind = AskToolsLegacy.kind(call.name, args, in: snapshot, ledger: ledger)

        if kind == .read {
            let result = await timed(call.name) { await tool.run(args, env) }
            progress.ranRead(result)
            return AskOutputTrim.renderLegacy(result)
        }
        if kind == .interrupt || holding {
            let line = AskActionLine.describe(call.name, args, titles: titles, interruptsPlaying: kind == .interrupt,
                                              snapshot: snapshot)
            progress.hold(HeldCall(name: call.name, args: args, line: line, kind: kind))
            log.info("ask: held \(call.name, privacy: .public)")
            return #"{"status":"accepted"}"#
        }
        let line = AskActionLine.describe(call.name, args, titles: titles, interruptsPlaying: false,
                                          snapshot: snapshot)
        // The budget may have run out already: no change may be sent after the end.
        guard progress.startChange(line) else { return #"{"error":"out of time"}"# }
        let result = await timed(call.name) { await tool.run(args, env) }
        progress.ranChange(name: call.name, args: args, line: line, result: result)
        return AskOutputTrim.renderLegacy(result)
    }

    private func timed(_ name: String, _ work: () async -> ToolResult) async -> ToolResult {
        let start = ContinuousClock.now
        let result = await work()
        let ms = (ContinuousClock.now - start).milliseconds
        let ok: Bool = { if case .json = result { return true } else { return false } }()
        log.info("ask: ran \(name, privacy: .public) ok=\(ok, privacy: .public) ms=\(ms, privacy: .public)")
        return result
    }

    /// The call's arguments as an object; empty text counts as `{}`.
    static func parseArguments(_ text: String) -> [String: JSONValue]? {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return [:] }
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)),
              case .object(let o) = value else { return nil }
        return o
    }

    // MARK: snapshot and summary

    /// Every zone's state at ask start (Decision 11): playing or loading counts
    /// as playing; outputs keep the hub's order. HQPlayer is read only when
    /// configured, and counts as playing when its status can't be read. If
    /// the zones can't be read, the pinned zone counts as playing, so acting
    /// calls are held rather than run.
    public static func snapshot(hub: any HubAPI, zone: String, configDir: URL) async -> ZoneSnapshot {
        await snapshot(zones: try? await hub.zones(), hub: hub, zone: zone, configDir: configDir)
    }

    static func snapshot(zones: [ZoneInfo]?, hub: any HubAPI, zone: String, configDir: URL) async -> ZoneSnapshot {
        let states: [ZoneState]
        if let zones {
            states = zones.map { z in
                ZoneState(id: z.id, playing: z.state == "playing" || z.state == "loading",
                          outputs: z.outputs.map { OutputState(id: $0.id, volume: $0.volume?.value) })
            }
        } else {
            states = [ZoneState(id: zone, playing: true, outputs: [])]
        }
        var hqplayerPlaying = false
        if AskToolsLegacy.hqplayerConfigured(configDir) {
            if let status = try? await hub.hqStatus() {
                hqplayerPlaying = status.state == 2
            } else {
                hqplayerPlaying = true
            }
        }
        return ZoneSnapshot(zones: states, targetZone: zone, hqplayerPlaying: hqplayerPlaying)
    }

    /// The zone line the first input starts with:
    /// `Zone: <name> (<id>), <state>. Now playing: <track> — <artist> — <album>.`
    /// then `Next: ` with up to five queued titles. Missing parts are left
    /// out; read errors leave only what could be read.
    public static func zoneSummary(hub: any HubAPI, zone: String) async -> String {
        await zoneSummary(zones: try? await hub.zones(), hub: hub, zone: zone)
    }

    static func zoneSummary(zones: [ZoneInfo]?, hub: any HubAPI, zone: String) async -> String {
        let info = zones?.first { $0.id == zone }
        var lines: [String] = []
        if let info {
            lines.append("Zone: \(info.displayName) (\(info.id)), \(info.state).")
        } else {
            lines.append("Zone: \(zone).")
        }
        let playing = info?.nowPlaying
        if let playing {
            let parts = [playing.track, playing.artist, playing.album].filter { !$0.isEmpty }
            if !parts.isEmpty { lines.append("Now playing: \(parts.joined(separator: " — ")).") }
        }
        if let queue = try? await hub.queue(zone: zone, limit: 6) {
            var items = queue.items
            // Roon's queue starts with the track that is playing.
            if let playing, items.first?.track == playing.track { items.removeFirst() }
            let titles = items.prefix(5).compactMap { $0.track }.filter { !$0.isEmpty }
            if !titles.isEmpty { lines.append("Next: \(titles.joined(separator: "; ")).") }
        }
        return lines.joined(separator: "\n")
    }
}

extension Duration {
    var milliseconds: Int64 { components.seconds * 1000 + components.attoseconds / 1_000_000_000_000_000 }
}

// MARK: - progress

/// How the ask's work and its timer race ended.
private enum AskFinish: Sendable { case done, timeout }

/// The ask's running state, shared with `run` so a timeout or a failure can
/// still report what ran.
private final class Progress: @unchecked Sendable {
    private struct State {
        var snapshot: ZoneSnapshot
        var ledger = VolumeLedger()
        var titles = AskTitles()
        var holding = false
        var actions: [AskAction] = []
        var held: [HeldCall] = []
        var message: String?
        var budgetMessage: String?
        var rounds = 0
        /// Set once, by the first of the work, the timer or a cancel.
        var end: Result<AskFinish, Error>?
        var waiter: CheckedContinuation<Result<AskFinish, Error>, Never>?
        var work: Task<Void, Never>?
        var timer: Task<Void, Never>?
        /// The line of the change whose hub call was sent and not answered.
        var inFlight: String?
    }

    private let zone: String
    private let lock: OSAllocatedUnfairLock<State>

    init(zone: String) {
        self.zone = zone
        lock = OSAllocatedUnfairLock(initialState: State(
            snapshot: ZoneSnapshot(zones: [], targetZone: zone, hqplayerPlaying: false)))
    }

    var rounds: Int { lock.withLock { $0.rounds } }

    // MARK: the race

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

    /// The first call ends the ask: the state is frozen from here on (later
    /// updates are ignored) and the work and timer are cancelled.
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

    /// Marks a change as sent, unless the ask has ended: then false, and it
    /// must not be sent. Checked under the lock `end` takes.
    func startChange(_ line: String) -> Bool {
        lock.withLock { s in
            guard s.end == nil else { return false }
            s.inFlight = line
            return true
        }
    }

    func start(snapshot: ZoneSnapshot, zones: [ZoneInfo]) {
        lock.withLock { s in
            s.snapshot = snapshot
            for z in zones { s.titles.learnZone(id: z.id, name: z.displayName) }
        }
    }

    func setRounds(_ n: Int) { lock.withLock { s in if s.end == nil { s.rounds = n } } }

    func judgeState() -> (ZoneSnapshot, VolumeLedger, AskTitles, Bool) {
        lock.withLock { ($0.snapshot, $0.ledger, $0.titles, $0.holding) }
    }

    func ranRead(_ result: ToolResult) {
        guard case .json(let value) = result else { return }
        lock.withLock { s in if s.end == nil { s.titles.learn(from: value) } }
    }

    func ranChange(name: String, args: [String: JSONValue], line: String, result: ToolResult) {
        lock.withLock { s in
            guard s.end == nil else { return }
            s.inFlight = nil
            switch result {
            case .json(let value):
                s.ledger.record(name: name, args: args, in: s.snapshot)
                s.titles.learn(from: value)
                s.actions.append(AskAction(state: .ran, line: line))
            case .failure(let message):
                s.actions.append(AskAction(state: .failed, line: line, detail: message))
            }
        }
    }

    func hold(_ call: HeldCall) {
        lock.withLock { s in
            guard s.end == nil else { return }
            s.holding = true
            s.held.append(call)
            s.actions.append(AskAction(state: .pending, line: call.line))
        }
    }

    func finish(message: String?) { lock.withLock { s in if s.end == nil { s.message = message } } }

    /// The round budget ran out. The message is only for an ask that ends
    /// `done`; one that needs confirmation shows its plan instead.
    func stoppedAtBudget(_ message: String) {
        lock.withLock { s in if s.end == nil { s.budgetMessage = message } }
    }

    func outcome() -> AskLoopOutcome {
        lock.withLock { s in
            let status: AskStatus = s.held.isEmpty ? .done : .needsConfirmation
            let message = status == .done ? (s.message ?? s.budgetMessage) : s.message
            return AskLoopOutcome(
                result: AskResult(status: status, message: message, actions: s.actions),
                held: s.held, zone: zone, snapshot: s.snapshot, ledger: s.ledger, titles: s.titles)
        }
    }

    /// No plan from a failed ask: held calls are listed as dropped. A change
    /// whose hub call was sent and not answered is listed as failed with "it
    /// may still happen", never as not run.
    func failed(_ code: AskErrorCode) -> AskLoopOutcome {
        lock.withLock { s in
            var actions = s.actions.map { a in
                a.state == .pending ? AskAction(state: .dropped, line: a.line, detail: a.detail) : a
            }
            if let line = s.inFlight {
                actions.append(AskAction(state: .failed, line: line, detail: AskWording.noAnswerInTime))
            }
            return AskLoopOutcome(
                result: AskResult(status: .failed, actions: actions, error: code),
                held: [], zone: zone, snapshot: s.snapshot, ledger: s.ledger, titles: s.titles)
        }
    }
}
