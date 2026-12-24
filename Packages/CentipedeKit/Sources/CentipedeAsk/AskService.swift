import Foundation
import os
import CentipedeCore
import CentipedeHub
import CentipedeTools

private let log = Logger(subsystem: CentipedeLog.subsystem, category: "ask")

/// What the ask service is doing, for the popover. In-process only; never encoded.
/// `running` carries the whole trail so far, so a late subscriber (the bus
/// replays only the latest event) sees every step.
public enum AskActivity: Sendable, Equatable {
    case idle
    case running(AskExchange)
    case finished(AskResult, AskExchange)
}

/// Folds the loop's steps into one ask's exchange and publishes each as
/// `.running`. Called synchronously from the loop, so the events keep their
/// order with no actor hop. Steps after `finish` are dropped, so a late one
/// can't follow the `.finished` event.
final class StepRelay: Sendable {
    private struct State {
        var exchange: AskExchange
        var finished = false
    }

    private let bus: EventBus<AskActivity>
    private let state: OSAllocatedUnfairLock<State>

    init(text: String, bus: EventBus<AskActivity>) {
        self.bus = bus
        state = OSAllocatedUnfairLock(initialState: State(exchange: AskExchange(text: text, trail: AskTrail(), reply: nil)))
    }

    func step(_ step: AskLoopStep) {
        state.withLock { s in
            guard !s.finished else { return }
            switch step {
            case .toolStarted(let name): s.exchange.trail.toolStarted(name)
            case .toolEnded(let name): s.exchange.trail.toolEnded(name)
            case .choosing: s.exchange.trail.choosing()
            }
            bus.publish(.running(s.exchange))
        }
    }

    /// Ends the trail and returns the finished exchange.
    func finish(reply: String?) -> AskExchange {
        state.withLock { s in
            if !s.finished {
                s.finished = true
                s.exchange.trail.finish()
                s.exchange.reply = reply
            }
            return s.exchange
        }
    }
}

/// Lists the models the signed-in account can use. `ChatGPTProvider` in the app.
public protocol ModelListing: Sendable {
    func listModels() async throws -> [ChatGPTModel]
}

extension ChatGPTProvider: ModelListing {}

/// Runs asks one at a time, keeps the plan an ask held back, and runs or
/// drops it when the user confirms. Asks and plan runs happen in tasks the
/// service owns, so a caller that goes away (a closed popover, a dropped HTTP
/// client) never cancels one half way; only `stop` ends an ask early.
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
    /// Cancels what the running ask is doing now (the loop, then its picks);
    /// nil while a confirmed plan runs, which `stop` leaves alone.
    private var stopWork: (@Sendable () -> Void)?
    /// `stop` was called during the running ask.
    private var stopped = false
    /// The stop cut something short: the loop, or the ask's picks. A stop
    /// that lands after the picks all ran leaves the result alone.
    private var cut = false
    /// Tests only: runs after an ask's own picks ran, before its result.
    private var afterPicks: (@Sendable () async -> Void)?

    func setAfterPicks(_ hook: (@Sendable () async -> Void)?) { afterPicks = hook }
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
        stopped = false
        cut = false
        dropPlan()
        let relay = StepRelay(text: request.text, bus: bus)
        bus.publish(.running(AskExchange(text: request.text, trail: AskTrail(), reply: nil)))

        let work = Task { [hub, configDir, auth, models, budgets] in
            await Self.perform(text: request.text, zone: request.zone, hub: hub, configDir: configDir,
                               auth: auth, provider: models, budgets: budgets, onStep: relay.step)
        }
        stopWork = { work.cancel() }
        let finish = await work.value

        var result: AskResult
        var exchange: AskExchange
        switch finish {
        case _ where stopped:
            // Whatever the loop came to, nothing more runs.
            cut = true
            result = AskResult(status: .done)
            exchange = relay.finish(reply: nil)
        case .failed(let code):
            result = .failed(code)
            exchange = relay.finish(reply: result.message)
        case .outcome(let outcome):
            // `settle` keeps the loop's message, so the reply is known before it runs.
            exchange = relay.finish(reply: outcome.result.message)
            result = await settle(outcome, exchange: exchange)
        }
        if cut {
            // Not a failure: the picks that ran stay as ran actions, and
            // "Stopped." takes the place of the model's reply.
            log.info("ask stopped: ran=\(result.actions.filter { $0.state == .ran }.count, privacy: .public)")
            result = AskResult(status: .done, message: AskWording.stopped, actions: result.actions)
            exchange.reply = AskWording.stopped
        }
        stopWork = nil
        running = false
        bus.publish(.finished(result, exchange))
        return result
    }

    private enum Finish: Sendable {
        case failed(AskErrorCode)
        case outcome(AskLoopOutcome)
    }

    /// Resolves the model, then runs the loop. Runs in the service's own task.
    private static func perform(
        text: String, zone: String?, hub: any HubAPI, configDir: URL, auth: ChatGPTAuth,
        provider: any AskProvider & ModelListing, budgets: AskBudgets,
        onStep: @escaping @Sendable (AskLoopStep) -> Void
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
                // A stop isn't an error; `ask` ignores the result.
                if Task.isCancelled { return .failed(.model) }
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
        let outcome = await AskLoop(hub: hub, configDir: configDir, provider: provider, model: model,
                                    budgets: budgets, onStep: onStep)
            .run(text: text, zone: zone)
        return .outcome(outcome)
    }

    /// What the ask's picks come to: held when the first one would replace
    /// what's playing, otherwise played now. A held plan keeps `exchange`.
    private func settle(_ outcome: AskLoopOutcome, exchange: AskExchange) async -> AskResult {
        guard outcome.result.status == .done, let choice = outcome.choice, let first = choice.picks.first else {
            return outcome.result
        }
        let message = outcome.result.message
        if outcome.zoneWasPlaying, first.action == .playNow || first.action == .startRadio {
            let plan = AskPlan(id: UUID().uuidString, zone: outcome.zone, picks: choice.picks, createdAt: now(),
                               exchange: exchange)
            self.plan = plan
            scheduleExpiry(plan.id)
            let actions = plan.picks.enumerated().map { i, p in
                AskActionLine.action(p, replacing: i == 0, state: .pending)
            }
            return AskResult(
                status: .needsConfirmation, message: message,
                actions: actions,
                pending: AskPending(id: plan.id, lines: actions.map(\.line), canQueue: plan.canQueue,
                                    expiresInSec: Int(planLifetime.components.seconds), hasPlay: true,
                                    parts: plan.picks.enumerated().map { i, p in AskActionLine.parts(p, replacing: i == 0) }))
        }
        let actions = await runPicks(choice.picks, zone: outcome.zone, replacing: false, stoppable: true)
        await afterPicks?()
        return AskResult(status: .done, message: message, actions: actions)
    }

    /// In a task the service owns, so a caller that goes away can't cancel it
    /// half way. An ask's own picks (`stoppable`) end early on `stop`.
    private func runPicks(_ picks: [AskPick], zone: String, replacing: Bool, stoppable: Bool) async -> [AskAction] {
        let work = Task { [hub, budgets] in
            await AskPickRunner.runReporting(picks, zone: zone, hub: hub,
                                             planTime: budgets.planTime(forPicks: picks.count), replacing: replacing)
        }
        if stoppable { stopWork = { work.cancel() } }
        let run = await work.value
        // `stopWork` may still point at the finished task: a stop now cuts nothing.
        if stoppable, run.stopped { cut = true }
        return run.actions
    }

    // MARK: stop

    /// Ends the running ask early (the popover's Stop): the model's work and
    /// any of its picks not yet sent are cancelled, picks already played stay,
    /// and the ask answers `done` with "Stopped.". A confirmed plan's run
    /// isn't stopped (the user just chose Play), and with nothing running this
    /// does nothing.
    public func stop() {
        guard running, !stopped, let stopWork else { return }
        stopped = true
        stopWork()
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

        let run: [AskPick]
        var dropped: [AskPick] = []
        var replacing = true
        switch request.choice {
        case .cancel:
            dropPlan()
            log.info("ask plan cancelled: picks=\(plan.picks.count, privacy: .public)")
            let result = AskResult(status: .done, actions: plan.picks.enumerated().map { i, p in
                AskActionLine.action(p, replacing: i == 0, state: .dropped)
            })
            bus.publish(.finished(result, plan.exchange))
            return result
        case .queue:
            guard plan.canQueue else { throw HubError(.badRequest, "This plan has nothing to queue instead.") }
            (run, dropped) = plan.queued()
            replacing = false
        case .run:
            run = plan.picks
        }

        dropPlan()
        running = true
        var exchange = plan.exchange
        exchange.trail.confirming(queue: request.choice == .queue)
        bus.publish(.running(exchange))
        let actions = await runPicks(run, zone: plan.zone, replacing: replacing, stoppable: false)
            + dropped.map { AskActionLine.action($0, replacing: false, state: .dropped) }
        running = false
        let result = AskResult(status: .done, message: Self.confirmMessage(actions), actions: actions)
        exchange.trail.finish()
        bus.publish(.finished(result, exchange))
        return result
    }

    /// A confirmed plan's own message when nothing ran and that's a failure
    /// (`noneRan`): "None of the steps ran.", or "Done 0 of N." when a pick
    /// may still land beside the failure (centipede-2yy), as the app says.
    static func confirmMessage(_ actions: [AskAction]) -> String? {
        guard actions.noneRan else { return nil }
        guard actions.contains(where: { $0.state == .unsure }) else { return AskWording.noneRan }
        return AskWording.done(0, of: actions.count)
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
