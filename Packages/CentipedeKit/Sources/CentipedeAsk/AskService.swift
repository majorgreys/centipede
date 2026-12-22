import Foundation
import os
import CentipedeCore
import CentipedeHub
import CentipedeTools

private let log = Logger(subsystem: CentipedeLog.subsystem, category: "ask")

/// What the ask service is doing, for the popover. In-process only; never encoded.
public enum AskActivity: Sendable, Equatable {
    case idle
    case running(text: String)
    case finished(AskResult)
}

/// Lists the models the signed-in account can use. `ChatGPTProvider` in the app.
public protocol ModelListing: Sendable {
    func listModels() async throws -> [ChatGPTModel]
}

extension ChatGPTProvider: ModelListing {}

/// Runs asks one at a time, keeps the plan an ask held back, and runs or
/// drops it when the user confirms. Asks and plan runs happen in tasks the
/// service owns, so a caller that goes away (a closed popover, a dropped HTTP
/// client) never cancels one half way.
public actor AskService: AskHandling {
    /// For the Settings service (Decision 16): the same auth and provider.
    public nonisolated let auth: ChatGPTAuth
    public nonisolated let provider: ChatGPTProvider?

    private let hub: any HubAPI
    private let configDir: URL
    private let models: any AskProvider & ModelListing
    private let budgets: AskBudgets
    private let planLifetime: Duration
    private let now: @Sendable () -> ContinuousClock.Instant
    private let bus = EventBus<AskActivity>(replayLatest: true)

    private var running = false
    private var plan: AskPlan?
    private var expiry: Task<Void, Never>?

    /// No I/O.
    public init(
        hub: any HubAPI, configDir: URL, auth: ChatGPTAuth, provider: any AskProvider & ModelListing,
        budgets: AskBudgets = .init(), planLifetime: Duration = .seconds(120),
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
    ) {
        self.hub = hub
        self.configDir = configDir
        self.auth = auth
        self.models = provider
        self.provider = provider as? ChatGPTProvider
        self.budgets = budgets
        self.planLifetime = planLifetime
        self.now = now
        bus.publish(.idle)
    }

    public nonisolated func activity() -> AsyncStream<AskActivity> {
        bus.subscribe()
    }

    /// Reads `chatgpt.json` only; no network.
    public func askHealth() async -> AskHealth {
        switch await auth.status() {
        case .signedOut: return AskHealth(signedIn: false)
        case .signedIn(_, _, _, let model): return AskHealth(signedIn: true, model: model)
        }
    }

    // MARK: ask

    /// Runs one ask on `request.zone` (the hub has already resolved it).
    /// Replaces any pending plan.
    public func ask(_ request: AskRequest) async -> AskResult {
        guard !running else { return .busy }
        running = true
        dropPlan()
        bus.publish(.running(text: request.text))

        let work = Task { [hub, configDir, auth, models, budgets] in
            await Self.perform(text: request.text, zone: request.zone, hub: hub, configDir: configDir,
                               auth: auth, provider: models, budgets: budgets)
        }
        let finish = await work.value

        running = false
        let result: AskResult
        switch finish {
        case .failed(let code):
            result = .failed(code)
        case .outcome(let outcome, let text) where !outcome.held.isEmpty:
            let plan = AskPlan(id: UUID().uuidString, zone: outcome.zone, calls: outcome.held, createdAt: now(),
                               snapshot: outcome.snapshot, ledger: outcome.ledger, titles: outcome.titles, text: text)
            self.plan = plan
            scheduleExpiry(plan.id)
            result = AskResult(
                status: .needsConfirmation, message: outcome.result.message, actions: outcome.result.actions,
                pending: AskPending(id: plan.id, lines: plan.calls.map(\.line), canQueue: plan.canQueue,
                                    expiresInSec: Int(planLifetime.components.seconds), hasPlay: plan.hasPlay))
        case .outcome(let outcome, _):
            result = outcome.result
        }
        bus.publish(.finished(result))
        return result
    }

    private enum Finish: Sendable {
        case failed(AskErrorCode)
        case outcome(AskLoopLegacyOutcome, text: String)
    }

    /// Resolves the model, then runs the loop. Runs in the service's own task.
    private static func perform(
        text: String, zone: String?, hub: any HubAPI, configDir: URL, auth: ChatGPTAuth,
        provider: any AskProvider & ModelListing, budgets: AskBudgets
    ) async -> Finish {
        guard case .signedIn(_, _, _, let saved) = await auth.status() else {
            log.info("ask: not signed in")
            return .failed(.notSignedIn)
        }
        let model: String
        if let saved, !saved.isEmpty {
            model = saved
        } else {
            // Decision 17: no saved choice, so pick by the default rule and keep it.
            do {
                guard let picked = ChatGPTModelDefault.pick(try await provider.listModels()) else {
                    log.error("ask: no models listed")
                    return .failed(.model)
                }
                model = picked.slug
                do { try await auth.setModel(model) } catch { log.error("ask: couldn't save the default model") }
            } catch {
                let code = AskErrorMapping.code(for: error)
                log.error("ask: listing models failed: \(code.rawValue, privacy: .public)")
                return .failed(code)
            }
        }
        // The hub always resolves the zone before calling (Decision 9); never pick one here.
        guard let zone else {
            log.error("ask: no zone given")
            return .failed(.model)
        }
        let outcome = await AskLoopLegacy(hub: hub, configDir: configDir, provider: provider, model: model, budgets: budgets)
            .run(text: text, zone: zone)
        return .outcome(outcome, text: text)
    }

    // MARK: confirm

    /// Runs, queues or drops the pending plan. Throws `404` for an unknown or
    /// expired plan id and `400` for `queue` on a plan with no `play_now` play.
    public func confirm(_ request: AskConfirmRequest) async throws -> AskResult {
        guard !running else { return .busy }
        guard let plan, plan.id == request.id else { throw HubError.planGone }
        if now() - plan.createdAt >= planLifetime {
            dropPlan()
            bus.publish(.idle)
            throw HubError.planGone
        }

        let run: [HeldCall]
        var dropped: [HeldCall] = []
        switch request.choice {
        case .cancel:
            dropPlan()
            log.info("ask plan cancelled: steps=\(plan.calls.count, privacy: .public)")
            let result = AskResult(status: .done, actions: plan.calls.map { AskAction(state: .dropped, line: $0.line) })
            bus.publish(.finished(result))
            return result
        case .queue:
            guard plan.canQueue else { throw HubError(.badRequest, "This plan has nothing to queue instead.") }
            (run, dropped) = plan.queued()
        case .run:
            run = plan.calls
        }

        dropPlan()
        running = true
        bus.publish(.running(text: plan.text))
        let judge = request.choice == .queue
        let work = Task { [hub, configDir, budgets] in
            await PlanRunner.run(run, plan: plan, judge: judge, hub: hub, configDir: configDir,
                                 planTime: budgets.planTime)
        }
        let actions = await work.value + dropped.map { AskAction(state: .dropped, line: $0.line) }
        running = false
        let noneRan = !actions.contains { $0.state == .ran }
        let result = AskResult(status: .done, message: noneRan ? AskWording.noneRan : nil, actions: actions)
        bus.publish(.finished(result))
        return result
    }

    // MARK: the pending plan

    private func dropPlan() {
        plan = nil
        expiry?.cancel()
        expiry = nil
    }

    private func scheduleExpiry(_ id: String) {
        let lifetime = planLifetime
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: lifetime) } catch { return }
            await self?.expire(id)
        }
    }

    /// Returns the popover to the ask field (Decision 19) if the plan is still the same.
    private func expire(_ id: String) {
        guard plan?.id == id else { return }
        plan = nil
        expiry = nil
        log.info("ask plan expired")
        bus.publish(.idle)
    }
}

// MARK: - running a plan

/// Runs a confirmed plan's calls in order, with no model rounds, within the
/// plan's time budget. A step that fails is reported and the rest still run.
private enum PlanRunner {
    static func run(
        _ steps: [HeldCall], plan: AskPlan, judge: Bool, hub: any HubAPI, configDir: URL, planTime: Duration
    ) async -> [AskAction] {
        let started = ContinuousClock.now
        defer {
            let ms = (ContinuousClock.now - started).milliseconds
            log.info("ask plan ran: steps=\(steps.count, privacy: .public) judged=\(judge, privacy: .public) ms=\(ms, privacy: .public)")
        }

        let zones: [ZoneInfo]
        do {
            zones = try await hub.zones()
        } catch {
            log.error("ask plan: couldn't read the zones")
            return steps.map { AskAction(state: .failed, line: $0.line, detail: "couldn't read the zones") }
        }
        guard zones.contains(where: { $0.id == plan.zone }) else {
            log.info("ask plan: the zone is gone")
            return steps.map { AskAction(state: .failed, line: $0.line, detail: "zone is gone") }
        }

        let progress = StepProgress(count: steps.count)
        let env = ToolEnvironment(hub: hub, configDir: configDir)
        // Raced in unstructured tasks, so a hub call that never returns can't
        // hold the result past the budget.
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let timer = Task {
                do { try await Task.sleep(for: planTime) } catch { return }
                if progress.finish() {
                    progress.cancelWork()
                    log.info("ask plan: out of time")
                    done.resume()
                }
            }
            progress.setWork(Task {
                // The ask's own snapshot and ledger; only steps that ran are recorded.
                var ledger = plan.ledger
                for (i, step) in steps.enumerated() {
                    if Task.isCancelled { break }
                    if judge, AskToolsLegacy.kind(step.name, step.args, in: plan.snapshot, ledger: ledger) == .interrupt {
                        progress.set(i, AskAction(state: .dropped, line: step.line))
                        continue
                    }
                    guard let tool = ToolCatalog.named(step.name) else {
                        progress.set(i, AskAction(state: .failed, line: step.line, detail: "Unknown tool."))
                        continue
                    }
                    // The budget may have run out between steps: no step may start after `finish()`.
                    guard progress.started(i) else { break }
                    let result = await tool.run(step.args, env)
                    switch result {
                    case .json:
                        ledger.record(name: step.name, args: step.args, in: plan.snapshot)
                        progress.set(i, AskAction(state: .ran, line: step.line))
                        log.info("ask plan: ran \(step.name, privacy: .public)")
                    case .failure(let message):
                        progress.set(i, AskAction(state: .failed, line: step.line, detail: message))
                        log.info("ask plan: \(step.name, privacy: .public) failed")
                    }
                }
                if progress.finish() {
                    timer.cancel()
                    done.resume()
                }
            })
        }
        return progress.actions(steps.map(\.line))
    }
}

/// The plan run's per-step results, shared between the steps and the timer.
final class StepProgress: @unchecked Sendable {
    private struct State {
        var actions: [AskAction?]
        var finished = false
        var work: Task<Void, Never>?
        var cancelled = false
        /// The step whose hub call has been sent and not answered.
        var inFlight: Int?
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(count: Int) {
        lock = OSAllocatedUnfairLock(initialState: State(actions: Array(repeating: nil, count: count)))
    }

    /// Marks step `i` as sent, unless the run has already finished (the
    /// budget ran out): then false, and the step must not be sent, since
    /// `actions` reports it dropped. Checked under the lock `finish()` takes.
    func started(_ i: Int) -> Bool {
        lock.withLock { s in
            guard !s.finished else { return false }
            s.inFlight = i
            return true
        }
    }

    /// Ignored once the run has finished (a step that outlives the budget).
    func set(_ i: Int, _ action: AskAction) {
        lock.withLock { s in
            guard !s.finished else { return }
            s.actions[i] = action
            if s.inFlight == i { s.inFlight = nil }
        }
    }

    func setWork(_ task: Task<Void, Never>) {
        let cancel = lock.withLock { s -> Bool in s.work = task; return s.cancelled }
        if cancel { task.cancel() }
    }

    func cancelWork() {
        let task = lock.withLock { s -> Task<Void, Never>? in s.cancelled = true; return s.work }
        task?.cancel()
    }

    /// True for the first caller only.
    func finish() -> Bool {
        lock.withLock { s in
            if s.finished { return false }
            s.finished = true
            return true
        }
    }

    /// After a timeout: the step whose call was sent is `failed` (it may
    /// still land); steps never started are `dropped`.
    func actions(_ lines: [String]) -> [AskAction] {
        lock.withLock { s in
            s.actions.enumerated().map { i, a in
                if let a { return a }
                if i == s.inFlight { return AskAction(state: .failed, line: lines[i], detail: AskWording.noAnswerInTime) }
                return AskAction(state: .dropped, line: lines[i], detail: AskWording.outOfTime)
            }
        }
    }
}
