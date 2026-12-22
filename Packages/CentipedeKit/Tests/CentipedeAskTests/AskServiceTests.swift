import XCTest
import os
import CentipedeCore
import CentipedeHub
import CentipedeTools
import OpenAIResponses
@testable import CentipedeAsk

/// A clock the test moves by hand.
private final class ManualClock: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
    var now: ContinuousClock.Instant { lock.withLock { $0 } }
    func advance(_ d: Duration) { lock.withLock { $0 = $0.advanced(by: d) } }
}

/// Collects everything an activity stream yields.
private final class ActivityLog: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: [AskActivity]())
    private var task: Task<Void, Never>?

    init(_ stream: AsyncStream<AskActivity>) {
        task = Task { [lock] in
            for await value in stream { lock.withLock { $0.append(value) } }
        }
    }

    deinit { task?.cancel() }

    var values: [AskActivity] { lock.withLock { $0 } }

    /// Waits (up to 5 s) until `predicate` holds for the values so far.
    func wait(_ predicate: ([AskActivity]) -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while !predicate(values) {
            if ContinuousClock.now > deadline { return XCTFail("activity never matched: \(values)", file: file, line: line) }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

final class AskServiceTests: XCTestCase {
    private var dir: URL!
    private var hub: FakeHub!
    private var clock: ManualClock!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ask-service-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        hub = FakeHub()
        clock = ManualClock()
    }

    override func tearDown() {
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    private func signIn(model: String? = "gpt-test") throws {
        let store = ChatGPTCredentialStore(configDir: dir)
        try store.withLock {
            var c = try store.load()
            c.accounts["user-1"] = ChatGPTAccount(
                subject: "user-1", issuer: "https://auth.openai.com", clientId: "oaiapp_test", email: "a@b.c",
                idToken: "x.y.z",
                tokens: ChatGPTTokens(
                    accessToken: "at_test", refreshToken: "rt", tokenType: "Bearer",
                    expiresAt: Date().addingTimeInterval(3600), earliestRefreshAt: nil,
                    scopes: AuthorizationRequest.scopes.split(separator: " ").map(String.init),
                    savedAt: Date()))
            c.selectedSubject = "user-1"
            c.model = model
            try store.save(c)
        }
    }

    private func service(_ provider: ScriptedProvider, signedIn: Bool = true,
                         budgets: AskBudgets = AskBudgets(),
                         planLifetime: Duration = .seconds(120)) throws -> AskService {
        if signedIn { try signIn() }
        let auth = ChatGPTAuth(store: ChatGPTCredentialStore(configDir: dir),
                               endpoints: .local(URL(string: "http://127.0.0.1:9")!), http: URLSessionHTTP())
        let clock = self.clock!
        return AskService(hub: hub, configDir: dir, auth: auth, provider: provider, budgets: budgets,
                          planLifetime: planLifetime, now: { clock.now })
    }

    private func play(_ query: String, _ action: String) -> FunctionCall {
        call("play", ["query": .string(query), "action": .string(action)])
    }

    private func notFound(_ work: () async throws -> AskResult, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await work()
            XCTFail("expected 404", file: file, line: line)
        } catch let e as HubError {
            XCTAssertEqual(e, HubError.planGone, file: file, line: line)
        } catch {
            XCTFail("unexpected \(error)", file: file, line: line)
        }
    }

    /// Runs an ask that is expected to leave a plan (z1 is playing, so a
    /// `play_now` or `next` is held).
    private func plan(_ s: AskService) async throws -> AskPending {
        let result = await s.ask(AskRequest(text: "x", zone: "z1"))
        XCTAssertEqual(result.status, .needsConfirmation)
        return try XCTUnwrap(result.pending)
    }

    // MARK: ask

    func test_doneAskPublishesRunningThenFinished() async throws {
        let s = try service(ScriptedProvider([.calls([play("Crescent", "queue_next")]), .text("Queued it.")]))
        let log = ActivityLog(s.activity())
        await log.wait { $0 == [.idle] }
        let result = await s.ask(AskRequest(text: "queue crescent", zone: "z1"))
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(result.message, "Queued it.")
        XCTAssertNil(result.pending)
        await log.wait { $0.count == 3 }
        XCTAssertEqual(log.values, [.idle, .running(text: "queue crescent"), .finished(result)])
    }

    func test_busyWhileRunning() async throws {
        let gate = Gate()
        let provider = ScriptedProvider([.wait(gate, .text("Done."))])
        let s = try service(provider)
        let first = Task { await s.ask(AskRequest(text: "one", zone: "z1")) }
        await gate.reached()
        let second = await s.ask(AskRequest(text: "two", zone: "z1"))
        XCTAssertEqual(second.status, .busy)
        let confirm = try await s.confirm(AskConfirmRequest(id: "whatever", choice: .run))
        XCTAssertEqual(confirm.status, .busy)
        XCTAssertEqual(provider.requests.count, 1)
        gate.open()
        let firstResult = await first.value
        XCTAssertEqual(firstResult.status, .done)
    }

    func test_heldCallsBecomePlan() async throws {
        let s = try service(ScriptedProvider([
            .calls([play("A Love Supreme", "play_now"), play("Crescent", "queue_next")]), .text("Planned."),
        ]))
        let result = await s.ask(AskRequest(text: "x", zone: "z1"))
        XCTAssertEqual(result.status, .needsConfirmation)
        let pending = try XCTUnwrap(result.pending)
        XCTAssertEqual(pending.lines, [
            "Play “A Love Supreme” now, replacing what's playing",
            "Queue “Crescent” after the current track",
        ])
        XCTAssertEqual(pending.expiresInSec, 120)
        XCTAssertTrue(pending.canQueue)
        XCTAssertTrue(pending.hasPlay)
        XCTAssertFalse(UUID(uuidString: pending.id) == nil)
        XCTAssertTrue(hub.calls(.play).isEmpty)
    }

    /// Decision 20: which held calls count as a play for the Play button.
    func test_hasPlayFromHeldToolNames() async throws {
        let cases: [(FunctionCall, Bool)] = [
            (play("Crescent", "start_radio"), true),
            (call("play_browse_item", ["item_key": .string("k1"), "action": .string("play_now")]), true),
            (call("play_from_queue", ["queue_item_id": .number(3)]), true),
            (call("previous"), false),
        ]
        for (c, expected) in cases {
            let s = try service(ScriptedProvider([.calls([c]), .text("ok")]))
            let pending = try await plan(s)
            XCTAssertEqual(pending.hasPlay, expected, c.name)
        }
    }

    // MARK: confirm

    func test_confirmRunRunsInOrder() async throws {
        let s = try service(ScriptedProvider([.calls([play("A", "play_now"), play("B", "queue_next")]), .text("ok")]))
        let pending = try await plan(s)
        let result = try await s.confirm(AskConfirmRequest(id: pending.id, choice: .run))
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(hub.calls(.play), ["query=A action=play_now zone=z1", "query=B action=queue_next zone=z1"])
        XCTAssertEqual(result.actions.map(\.state), [.ran, .ran])
        XCTAssertNil(result.pending)
        await notFound { try await s.confirm(AskConfirmRequest(id: pending.id, choice: .run)) }
    }

    func test_confirmQueueReversesAndDrops() async throws {
        // Volume 75, so setting 80 is a small change, not an interrupt.
        hub.zonesResult = [ZoneInfo(
            id: "z1", displayName: "Office", state: "playing",
            outputs: [OutputInfo(id: "o1", displayName: "Office", volume: VolumeInfo(value: 75, min: 0, max: 100, isMuted: false))]),
            FakeHub.kitchen]
        let s = try service(ScriptedProvider([
            .calls([play("A", "play_now"), play("B", "play_now"), play("C", "start_radio"),
                    call("set_volume", ["value": .number(80)])]),
            .text("ok"),
        ]))
        let pending = try await plan(s)
        XCTAssertTrue(pending.canQueue)
        let result = try await s.confirm(AskConfirmRequest(id: pending.id, choice: .queue))
        XCTAssertEqual(hub.calls.filter { $0.method == .play || $0.method == .setVolume }.map(\.args), [
            "query=B action=queue_next zone=z1",
            "query=A action=queue_next zone=z1",
            "change=absolute(80) zone=nil output=o1",
        ])
        XCTAssertEqual(result.actions, [
            AskAction(state: .ran, line: "Queue “B” after the current track"),
            AskAction(state: .ran, line: "Queue “A” after the current track"),
            AskAction(state: .ran, line: "Set the volume to 80"),
            AskAction(state: .dropped, line: "Start radio from “C”"),
        ])
    }

    /// Queue judges the kept calls against the ask's own snapshot and ledger:
    /// a +6 step that already ran plus a held +6 adds up to an interrupt.
    func test_confirmQueueJudgesWithTheAsksLedger() async throws {
        let s = try service(ScriptedProvider([
            .calls([call("adjust_volume", ["delta": .number(6)]), play("A", "play_now"),
                    call("adjust_volume", ["delta": .number(6)])]),
            .text("ok"),
        ]))
        let pending = try await plan(s)
        XCTAssertEqual(hub.calls(.setVolume).count, 1, "the first step ran during the ask")
        let result = try await s.confirm(AskConfirmRequest(id: pending.id, choice: .queue))
        XCTAssertEqual(hub.calls(.setVolume).count, 1, "the second +6 would be +12 in all: dropped")
        XCTAssertEqual(hub.calls(.play), ["query=A action=queue_next zone=z1"])
        XCTAssertEqual(result.actions.map(\.state), [.ran, .dropped])
    }

    /// Queue re-judges each volume step with what actually ran: two held +6
    /// steps are fine one at a time, the second one adds up to +12.
    func test_confirmQueueRecordsVolumeStepsThatRan() async throws {
        let s = try service(ScriptedProvider([
            .calls([play("A", "play_now"), call("adjust_volume", ["delta": .number(6)]),
                    call("adjust_volume", ["delta": .number(6)])]),
            .text("ok"),
        ]))
        let pending = try await plan(s)
        let result = try await s.confirm(AskConfirmRequest(id: pending.id, choice: .queue))
        XCTAssertEqual(hub.calls(.setVolume).count, 1)
        XCTAssertEqual(result.actions.map(\.state), [.ran, .ran, .dropped])
    }

    func test_queueNotOfferedWithoutPlay() async throws {
        let s = try service(ScriptedProvider([.calls([call("next")]), .text("ok")]))
        let pending = try await plan(s)
        XCTAssertFalse(pending.canQueue)
        XCTAssertFalse(pending.hasPlay, "a plan without a play reads Continue")
        do {
            _ = try await s.confirm(AskConfirmRequest(id: pending.id, choice: .queue))
            XCTFail("expected 400")
        } catch let e as HubError {
            XCTAssertEqual(e.code, .badRequest)
        }
        XCTAssertTrue(hub.calls(.transport).isEmpty)
        // Decision 6: a 400, not a use of the plan; it can still be run.
        let result = try await s.confirm(AskConfirmRequest(id: pending.id, choice: .run))
        XCTAssertEqual(result.actions.map(\.state), [.ran])
        XCTAssertEqual(hub.calls(.transport), ["command=next zone=z1"])
    }

    func test_askWithoutZoneFails() async throws {
        let provider = ScriptedProvider([.text("never")])
        let s = try service(provider)
        let result = await s.ask(AskRequest(text: "x", zone: nil))
        XCTAssertEqual(result.status, .failed)
        XCTAssertTrue(provider.requests.isEmpty)
        XCTAssertTrue(hub.calls(.zones).isEmpty, "no zone is picked")
    }

    func test_confirmCancel() async throws {
        let s = try service(ScriptedProvider([.calls([play("A", "play_now"), call("next")]), .text("ok")]))
        let pending = try await plan(s)
        let log = ActivityLog(s.activity())
        let before = hub.calls.count
        let result = try await s.confirm(AskConfirmRequest(id: pending.id, choice: .cancel))
        XCTAssertEqual(hub.calls.count, before, "nothing reaches the hub")
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(result.actions.map(\.state), [.dropped, .dropped])
        XCTAssertEqual(result.actions.map(\.line), pending.lines)
        await log.wait { $0.last == .finished(result) }
        await notFound { try await s.confirm(AskConfirmRequest(id: pending.id, choice: .run)) }
    }

    func test_confirmRunReportsFailedStepAndContinues() async throws {
        hub.setPlayFailure("stale", HubError(.notFound, "item not found"))
        let s = try service(ScriptedProvider([
            .calls([call("play_browse_item", ["item_key": .string("stale"), "session_key": .string("s"),
                                              "action": .string("play_now")]),
                    play("B", "queue_next")]),
            .text("ok"),
        ]))
        let pending = try await plan(s)
        let result = try await s.confirm(AskConfirmRequest(id: pending.id, choice: .run))
        XCTAssertEqual(result.actions.map(\.state), [.failed, .ran])
        XCTAssertNotNil(result.actions[0].detail)
        XCTAssertEqual(hub.calls(.play).last, "query=B action=queue_next zone=z1")
    }

    func test_confirmZoneGoneFailsAllSteps() async throws {
        let s = try service(ScriptedProvider([.calls([play("A", "play_now"), call("next")]), .text("ok")]))
        let pending = try await plan(s)
        hub.zonesResult = [FakeHub.kitchen]
        let result = try await s.confirm(AskConfirmRequest(id: pending.id, choice: .run))
        XCTAssertEqual(result.actions.map(\.state), [.failed, .failed])
        XCTAssertEqual(result.actions.map(\.detail), ["zone is gone", "zone is gone"])
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(result.message, "None of the steps ran.")
        XCTAssertTrue(hub.calls(.play).isEmpty)
        XCTAssertTrue(hub.calls(.transport).isEmpty)
    }

    func test_planRunHasItsOwnTimeBudget() async throws {
        let gate = Gate()
        let s = try service(ScriptedProvider([.calls([play("A", "play_now"), call("next")]), .text("ok")]),
                            budgets: AskBudgets(planTime: .milliseconds(200)))
        let pending = try await plan(s)
        hub.setPlayHook { await gate.pass() }
        let result = try await s.confirm(AskConfirmRequest(id: pending.id, choice: .run))
        gate.open()
        // The play was sent and may still land; `next` was never sent.
        XCTAssertEqual(result.actions.map(\.state), [.failed, .dropped])
        XCTAssertEqual(result.actions.map(\.detail), [AskWording.noAnswerInTime, AskWording.outOfTime])
        XCTAssertEqual(AskWording.noAnswerInTime, "No answer in time; it may still happen.")
        XCTAssertEqual(AskWording.outOfTime, "Ran out of time.")
        XCTAssertEqual(result.message, AskWording.noneRan)
        XCTAssertTrue(hub.calls(.transport).isEmpty)
    }

    /// Once the budget has run out, a step can't start: `started` says no
    /// (checked under the lock `finish()` takes), so a step reported
    /// "dropped / Ran out of time." is never sent in the gap before the work
    /// task is cancelled.
    func test_stepCannotStartAfterTheRunFinished() {
        let progress = StepProgress(count: 3)
        XCTAssertTrue(progress.started(0))
        progress.set(0, AskAction(state: .ran, line: "a"))
        XCTAssertTrue(progress.started(1))
        XCTAssertTrue(progress.finish())
        XCTAssertFalse(progress.started(2))
        XCTAssertEqual(progress.actions(["a", "b", "c"]), [
            AskAction(state: .ran, line: "a"),
            AskAction(state: .failed, line: "b", detail: AskWording.noAnswerInTime),
            AskAction(state: .dropped, line: "c", detail: AskWording.outOfTime),
        ])
    }

    func test_serviceIsTheHubsAskHandler() async throws {
        let s = try service(ScriptedProvider([]))
        let handler: any AskHandling = s
        let health = await handler.askHealth()
        XCTAssertTrue(health.signedIn)
    }

    func test_askWhilePlanRunsIsBusy() async throws {
        let gate = Gate()
        let provider = ScriptedProvider([.calls([play("A", "play_now")]), .text("ok")])
        let s = try service(provider)
        let pending = try await plan(s)
        hub.setPlayHook { await gate.pass() }
        let confirm = Task { try await s.confirm(AskConfirmRequest(id: pending.id, choice: .run)) }
        await gate.reached()
        let busy = await s.ask(AskRequest(text: "y", zone: "z1"))
        XCTAssertEqual(busy.status, .busy)
        XCTAssertEqual(provider.requests.count, 2, "no model turn for the busy ask")
        gate.open()
        let result = try await confirm.value
        XCTAssertEqual(result.actions.map(\.state), [.ran])
        XCTAssertNil(result.message)
    }

    func test_planExpires() async throws {
        let s = try service(ScriptedProvider([.calls([call("next")]), .text("ok")]))
        let pending = try await plan(s)
        let log = ActivityLog(s.activity())
        clock.advance(.seconds(121))
        await notFound { try await s.confirm(AskConfirmRequest(id: pending.id, choice: .run)) }
        await log.wait { $0.last == .idle }
        XCTAssertTrue(hub.calls(.transport).isEmpty)
    }

    func test_planExpiryTimerReturnsToIdle() async throws {
        let s = try service(ScriptedProvider([.calls([call("next")]), .text("ok")]),
                            planLifetime: .milliseconds(100))
        let pending = try await plan(s)
        let log = ActivityLog(s.activity())
        await log.wait { $0.last == .idle }
        await notFound { try await s.confirm(AskConfirmRequest(id: pending.id, choice: .run)) }
    }

    func test_newAskReplacesPendingPlan() async throws {
        let s = try service(ScriptedProvider([
            .calls([call("next")]), .text("ok"),
            .text("Nothing to do."),
        ]))
        let first = try await plan(s)
        let second = await s.ask(AskRequest(text: "y", zone: "z1"))
        XCTAssertEqual(second.status, .done)
        await notFound { try await s.confirm(AskConfirmRequest(id: first.id, choice: .run)) }
        XCTAssertTrue(hub.calls(.transport).isEmpty)
    }

    func test_callerCancellationDoesNotCancelAsk() async throws {
        let gate = Gate()
        let provider = ScriptedProvider([.wait(gate, .calls([call("search", ["query": .string("x")])])), .text("Done.")])
        let s = try service(provider)
        let log = ActivityLog(s.activity())
        let caller = Task { await s.ask(AskRequest(text: "x", zone: "z1")) }
        await gate.reached()
        caller.cancel()
        gate.open()
        _ = await caller.value
        await log.wait { if case .finished = $0.last { return true } else { return false } }
        XCTAssertEqual(provider.requests.count, 2, "the second turn still happens")
        guard case .finished(let result) = log.values.last else { return XCTFail() }
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(result.message, "Done.")
    }

    func test_notSignedIn() async throws {
        let provider = ScriptedProvider([.text("never")])
        let s = try service(provider, signedIn: false)
        let result = await s.ask(AskRequest(text: "x", zone: "z1"))
        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(result.error, .notSignedIn)
        XCTAssertTrue(provider.requests.isEmpty)
        XCTAssertEqual(provider.listModelsCalls, 0)
    }

    func test_defaultModelPickedAndSaved() async throws {
        let provider = ScriptedProvider([.text("ok")])
        provider.models = [ChatGPTModel(slug: "gpt-6.3-astra", displayName: "Astra"),
                           ChatGPTModel(slug: "gpt-6.3-luna", displayName: "Luna")]
        try signIn(model: nil)
        let s = try service(provider, signedIn: false)
        let result = await s.ask(AskRequest(text: "x", zone: "z1"))
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(provider.requests.first?.model, "gpt-6.3-luna")
        XCTAssertEqual(try ChatGPTCredentialStore(configDir: dir).load().model, "gpt-6.3-luna")
    }

    func test_askHealthReadsNoNetwork() async throws {
        let provider = ScriptedProvider([])
        let s = try service(provider)
        let health = await s.askHealth()
        XCTAssertEqual(health, AskHealth(signedIn: true, model: "gpt-test"))
        XCTAssertTrue(provider.requests.isEmpty)
        XCTAssertEqual(provider.listModelsCalls, 0)
        XCTAssertNil(s.provider, "the test passes a scripted provider, so no ChatGPTProvider for Settings")
    }

    func test_wording() {
        XCTAssertEqual(AskWording.text(for: .notSignedIn), "Sign in with ChatGPT in Settings to ask.")
        XCTAssertEqual(AskWording.text(for: .planUnavailable), "ChatGPT plan use isn't available right now.")
        XCTAssertEqual(AskWording.text(for: .planLimit), "You've hit your ChatGPT plan's usage limit.")
        XCTAssertEqual(AskWording.text(for: .notEligible), "This ChatGPT account can't be used for asks.")
        XCTAssertEqual(AskWording.text(for: .unsupported), "ChatGPT couldn't handle that request.")
        XCTAssertEqual(AskWording.text(for: .network), "Couldn't reach OpenAI. Check your connection.")
        XCTAssertEqual(AskWording.text(for: .timeout), "That took too long. Try again.")
        XCTAssertEqual(AskWording.text(for: .model), "ChatGPT's answer couldn't be used. Try again.")
        XCTAssertEqual(AskWording.busy, "Another ask is still running.")
    }

    func test_queuedSplitsThePlan() {
        let snap = ZoneSnapshot(zones: [ZoneState(id: "z1", playing: true, outputs: [OutputState(id: "o1", volume: 40)])],
                                targetZone: "z1", hqplayerPlaying: false)
        func held(_ name: String, _ args: [String: JSONValue]) -> HeldCall {
            HeldCall(name: name, args: args, line: name, kind: .interrupt)
        }
        let plan = AskPlan(id: "p", zone: "z1", calls: [
            held("play", ["query": .string("A"), "zone_id": .string("z1")]),
            held("play_browse_item", ["item_key": .string("k"), "action": .string("queue_next"), "zone_id": .string("z1")]),
            held("play", ["query": .string("C"), "action": .string("add_to_queue"), "zone_id": .string("z1")]),
            held("play", ["query": .string("R"), "action": .string("start_radio"), "zone_id": .string("z1")]),
            held("next", ["zone_id": .string("z1")]),
        ], createdAt: .now, snapshot: snap, ledger: VolumeLedger(), titles: AskTitles(), text: "")
        XCTAssertTrue(plan.canQueue)
        let (run, dropped) = plan.queued()
        XCTAssertEqual(run.map { $0.args["query"]?.stringValue ?? $0.args["item_key"]?.stringValue },
                       ["k", "A", "C"])
        XCTAssertEqual(run.map { $0.args["action"]?.stringValue }, ["queue_next", "queue_next", "add_to_queue"])
        XCTAssertEqual(run[1].line, "Queue “A” after the current track")
        XCTAssertEqual(dropped.map(\.name), ["play", "next"])
    }

    /// Only calls that start playback now count as a play; queue-only plays don't.
    func test_hasPlayOnlyForCallsThatStartPlayback() {
        let snap = ZoneSnapshot(zones: [ZoneState(id: "z1", playing: true, outputs: [])],
                                targetZone: "z1", hqplayerPlaying: false)
        func plan(_ calls: [(String, [String: JSONValue])]) -> AskPlan {
            AskPlan(id: "p", zone: "z1", calls: calls.map { HeldCall(name: $0.0, args: $0.1, line: $0.0, kind: .change) },
                    createdAt: .now, snapshot: snap, ledger: VolumeLedger(), titles: AskTitles(), text: "")
        }
        XCTAssertTrue(plan([("play", ["query": .string("A")])]).hasPlay)
        XCTAssertTrue(plan([("play", ["query": .string("A"), "action": .string("start_radio")])]).hasPlay)
        XCTAssertTrue(plan([("play_browse_item", ["item_key": .string("k"), "action": .string("play_now")])]).hasPlay)
        XCTAssertTrue(plan([("play_from_queue", ["queue_item_id": .number(3)])]).hasPlay)
        XCTAssertFalse(plan([("play", ["query": .string("A"), "action": .string("queue_next")])]).hasPlay)
        XCTAssertFalse(plan([("play_browse_item", ["item_key": .string("k"), "action": .string("add_to_queue")])]).hasPlay)
        XCTAssertFalse(plan([("next", [:]), ("play", ["query": .string("A"), "action": .string("add_to_queue")])]).hasPlay)
    }
}
