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

    private func picks(_ picks: [[String: JSONValue]], reply: String = "Here you go.") -> ScriptedProvider.Step {
        .calls([call("choose", ["picks": .array(picks.map { .object($0) }), "reply": .string(reply)])])
    }

    private func album(_ title: String, _ action: String, artist: String = "John Coltrane") -> [String: JSONValue] {
        ["kind": .string("album"), "title": .string(title), "artist": .string(artist), "action": .string(action)]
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

    /// Runs an ask on z1 (playing) whose first pick plays now, so it is held.
    private func plan(_ s: AskService) async throws -> AskPending {
        let result = await s.ask(AskRequest(text: "x", zone: "z1"))
        XCTAssertEqual(result.status, .needsConfirmation)
        return try XCTUnwrap(result.pending)
    }

    private var held: ScriptedProvider.Step {
        picks([album("A Love Supreme", "play_now"), album("Crescent", "queue_next"), album("Ballads", "queue_next")])
    }

    // MARK: ask

    func test_doneAskPublishesRunningThenFinished() async throws {
        let s = try service(ScriptedProvider([picks([album("Crescent", "queue_next")], reply: "Crescent, next.")]))
        let log = ActivityLog(s.activity())
        await log.wait { $0 == [.idle] }
        let result = await s.ask(AskRequest(text: "queue crescent", zone: "z1"))
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(result.message, "Crescent, next.")
        XCTAssertNil(result.pending)
        await log.wait { $0.count == 4 }
        var trail = AskTrail()
        let started = AskExchange(text: "queue crescent", trail: trail, reply: nil)
        trail.choosing()
        let choosing = AskExchange(text: "queue crescent", trail: trail, reply: nil)
        trail.finish()
        let finished = AskExchange(text: "queue crescent", trail: trail, reply: "Crescent, next.")
        XCTAssertEqual(log.values, [.idle, .running(started), .running(choosing), .finished(result, finished)])
    }

    func test_queuePicksRunAtOnceWhilePlaying() async throws {
        let s = try service(ScriptedProvider([picks([album("Crescent", "queue_next"), album("Ballads", "add_to_queue")])]))
        let result = await s.ask(AskRequest(text: "x", zone: "z1"))
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(result.actions.map(\.state), [.ran, .ran])
        XCTAssertEqual(hub.calls(.play), ["query=Crescent action=queue_next zone=z1",
                                          "query=Ballads action=add_to_queue zone=z1"])
    }

    func test_planRunGetsTimeForEachPick() async throws {
        hub.setPlayHook { try? await Task.sleep(for: .milliseconds(100)) }
        let s = try service(ScriptedProvider([picks([album("Crescent", "queue_next")])]),
                            budgets: AskBudgets(planTime: .milliseconds(10)))
        let result = await s.ask(AskRequest(text: "x", zone: "z1"))
        XCTAssertEqual(result.actions.map(\.state), [.ran])
    }

    func test_playNowOnPausedZoneRunsAtOnce() async throws {
        let s = try service(ScriptedProvider([picks([album("A Love Supreme", "play_now")])]))
        let result = await s.ask(AskRequest(text: "x", zone: "z2"))
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(result.actions, [AskAction(state: .ran, line: "Play “A Love Supreme” by John Coltrane",
                                                  lead: "Played", subject: "“A Love Supreme” by John Coltrane",
                                                  title: "A Love Supreme", artist: "John Coltrane")])
        XCTAssertEqual(hub.calls(.play), ["query=A Love Supreme action=play_now zone=z2"])
    }

    func test_playNowOnPlayingZoneIsHeld() async throws {
        let s = try service(ScriptedProvider([held]))
        let result = await s.ask(AskRequest(text: "x", zone: "z1"))
        XCTAssertEqual(result.status, .needsConfirmation)
        XCTAssertEqual(result.message, "Here you go.")
        let pending = try XCTUnwrap(result.pending)
        XCTAssertEqual(pending.lines, [
            "Play “A Love Supreme” by John Coltrane now, replacing what’s playing",
            "Queue “Crescent” by John Coltrane after the current track",
            "Queue “Ballads” by John Coltrane after the current track",
        ])
        XCTAssertEqual(result.actions.map(\.state), [.pending, .pending, .pending])
        XCTAssertEqual(pending.parts, [
            AskLineParts(lead: "Play now, replacing what’s playing", subject: "“A Love Supreme” by John Coltrane",
                         title: "A Love Supreme", artist: "John Coltrane"),
            AskLineParts(lead: "Queue after the current track", subject: "“Crescent” by John Coltrane",
                         title: "Crescent", artist: "John Coltrane"),
            AskLineParts(lead: "Queue after the current track", subject: "“Ballads” by John Coltrane",
                         title: "Ballads", artist: "John Coltrane"),
        ])
        XCTAssertEqual(result.actions.map(\.lead), pending.parts?.map(\.lead))
        XCTAssertEqual(pending.expiresInSec, 120)
        XCTAssertTrue(pending.canQueue)
        XCTAssertTrue(pending.hasPlay)
        XCTAssertNotNil(UUID(uuidString: pending.id))
        XCTAssertEqual(hub.calls(.play), [])
    }

    func test_startRadioOnPlayingZoneIsHeldWithoutQueueInstead() async throws {
        let s = try service(ScriptedProvider([picks([["kind": .string("artist"), "title": .string("Alice Coltrane"),
                                                      "artist": .null, "action": .string("start_radio")]])]))
        let pending = try await plan(s)
        XCTAssertFalse(pending.canQueue)
        XCTAssertTrue(pending.hasPlay)
        XCTAssertEqual(pending.lines, ["Start radio from “Alice Coltrane”"])
    }

    func test_emptyPicksDoneWithReply() async throws {
        let s = try service(ScriptedProvider([picks([], reply: "Nothing like that in Roon.")]))
        let result = await s.ask(AskRequest(text: "x", zone: "z1"))
        XCTAssertEqual(result, AskResult(status: .done, message: "Nothing like that in Roon."))
        XCTAssertEqual(hub.calls(.play), [])
    }

    func test_failedAskHasNoActions() async throws {
        let s = try service(ScriptedProvider([.fail(ChatGPTError.api(status: 429, code: nil, param: nil, requestId: nil))]))
        let result = await s.ask(AskRequest(text: "x", zone: "z1"))
        XCTAssertEqual(result, .failed(.planLimit))
    }

    func test_busyWhileRunning() async throws {
        let gate = Gate()
        let provider = ScriptedProvider([.wait(gate, picks([]))])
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

    func test_busyWhilePicksRun() async throws {
        let gate = Gate()
        hub.setPlayHook { await gate.pass() }
        let provider = ScriptedProvider([picks([album("Crescent", "queue_next")])])
        let s = try service(provider)
        let first = Task { await s.ask(AskRequest(text: "one", zone: "z1")) }
        await gate.reached()
        let second = await s.ask(AskRequest(text: "two", zone: "z1"))
        XCTAssertEqual(second.status, .busy)
        gate.open()
        let result = await first.value
        XCTAssertEqual(result.actions.map(\.state), [.ran])
    }

    // MARK: confirm

    func test_confirmRunRunsInOrder() async throws {
        let s = try service(ScriptedProvider([held]))
        let pending = try await plan(s)
        let result = try await s.confirm(AskConfirmRequest(id: pending.id, choice: .run))
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(result.actions.map(\.state), [.ran, .ran, .ran])
        XCTAssertEqual(result.actions.map(\.line), pending.lines)
        XCTAssertEqual(hub.calls(.play), [
            "query=A Love Supreme action=play_now zone=z1",
            "query=Ballads action=queue_next zone=z1",
            "query=Crescent action=queue_next zone=z1",
        ])
    }

    func test_queueInsteadConvertsAndDropsRadio() async throws {
        let s = try service(ScriptedProvider([held]))
        let pending = try await plan(s)
        let result = try await s.confirm(AskConfirmRequest(id: pending.id, choice: .queue))
        XCTAssertEqual(hub.calls(.play), [
            "query=Ballads action=queue_next zone=z1",
            "query=Crescent action=queue_next zone=z1",
            "query=A Love Supreme action=queue_next zone=z1",
        ])
        XCTAssertEqual(result.actions.map(\.line), [
            "Queue “A Love Supreme” by John Coltrane after the current track",
            "Queue “Crescent” by John Coltrane after the current track",
            "Queue “Ballads” by John Coltrane after the current track",
        ])
        XCTAssertEqual(result.actions.map(\.state), [.ran, .ran, .ran])
        XCTAssertEqual(Set(result.actions.compactMap(\.lead)), ["Queued after the current track"])
    }

    /// After Queue instead the receipt lists every planned line as done
    /// (centipede-am1), in the plan's order. A plan holds only picks, with
    /// play_now or start_radio first alone (`AskChoose`), so a held plan
    /// with Queue instead has no radio to skip and no volume step: nothing
    /// but picks waits on the OK.
    func test_queueInsteadReceiptListsEveryPlannedLine() async throws {
        let s = try service(ScriptedProvider([picks([
            album("A Love Supreme", "play_now"), album("Crescent", "add_to_queue"), album("Ballads", "queue_next"),
        ])]))
        let pending = try await plan(s)
        XCTAssertTrue(pending.canQueue)
        let result = try await s.confirm(AskConfirmRequest(id: pending.id, choice: .queue))
        XCTAssertEqual(result.actions.map(\.title), ["A Love Supreme", "Crescent", "Ballads"])
        XCTAssertEqual(result.actions.map(\.state), [.ran, .ran, .ran])
        XCTAssertEqual(result.actions.map(\.lead), ["Queued after the current track", "Added to the end of the queue",
                                                    "Queued after the current track"])
        XCTAssertNil(result.message)
    }

    func test_queuedSplitsThePlan() {
        let plan = AskPlan(id: "p", zone: "z1", picks: [
            AskPick(kind: .artist, title: "Alice Coltrane", artist: nil, action: .startRadio),
            AskPick(kind: .album, title: "B", artist: nil, action: .addToQueue),
        ], createdAt: .now, exchange: AskExchange(text: "x", trail: AskTrail(), reply: "r"))
        let (run, dropped) = plan.queued()
        XCTAssertEqual(run.map(\.title), ["B"])
        XCTAssertEqual(dropped.map(\.title), ["Alice Coltrane"])
        XCTAssertFalse(plan.canQueue)
    }

    /// An artist that plays now can't be queued instead: Roon only plays
    /// or starts radio from an artist, so a queued one would always fail.
    func test_queueNotOfferedForAnArtistPlayNow() async throws {
        let s = try service(ScriptedProvider([picks([["kind": .string("artist"), "title": .string("Alice Coltrane"),
                                                      "artist": .null, "action": .string("play_now")]])]))
        let pending = try await plan(s)
        XCTAssertFalse(pending.canQueue)
        do {
            _ = try await s.confirm(AskConfirmRequest(id: pending.id, choice: .queue))
            XCTFail("expected 400")
        } catch let e as HubError {
            XCTAssertEqual(e.code, .badRequest)
        }
        XCTAssertEqual(hub.calls(.play), [])
    }

    func test_queueNotOfferedWithoutPlayNow() async throws {
        let s = try service(ScriptedProvider([picks([["kind": .string("artist"), "title": .string("Alice Coltrane"),
                                                      "artist": .null, "action": .string("start_radio")]])]))
        let pending = try await plan(s)
        do {
            _ = try await s.confirm(AskConfirmRequest(id: pending.id, choice: .queue))
            XCTFail("expected 400")
        } catch let e as HubError {
            XCTAssertEqual(e.code, .badRequest)
        }
    }

    func test_confirmRunsHeldPlanWithoutRecheck() async throws {
        let s = try service(ScriptedProvider([held]))
        let pending = try await plan(s)
        hub.setState("z1", "paused")
        let result = try await s.confirm(AskConfirmRequest(id: pending.id, choice: .run))
        XCTAssertEqual(result.actions.map(\.state), [.ran, .ran, .ran])
    }

    func test_cancelDropsAll() async throws {
        let s = try service(ScriptedProvider([held]))
        let pending = try await plan(s)
        let result = try await s.confirm(AskConfirmRequest(id: pending.id, choice: .cancel))
        XCTAssertEqual(hub.calls(.play), [])
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(result.actions.map(\.state), [.dropped, .dropped, .dropped])
        XCTAssertEqual(result.actions.map(\.line), pending.lines)
        XCTAssertEqual(result.actions.map(\.lead), pending.parts?.map(\.lead))
        XCTAssertEqual(result.actions.map(\.subject), pending.parts?.map(\.subject))
        await notFound { try await s.confirm(AskConfirmRequest(id: pending.id, choice: .run)) }
    }

    func test_confirmZoneGoneNoneRan() async throws {
        let s = try service(ScriptedProvider([held]))
        let pending = try await plan(s)
        hub.zonesResult = [FakeHub.kitchen]
        let result = try await s.confirm(AskConfirmRequest(id: pending.id, choice: .run))
        XCTAssertEqual(result.actions.map(\.state), [.failed, .failed, .failed])
        XCTAssertEqual(result.message, AskWording.noneRan)
        XCTAssertEqual(hub.calls(.play), [])
    }

    /// centipede-62j: a confirmed plan that runs out of time with its first
    /// pick's call out ends unsure then dropped: nothing definitely failed,
    /// so no "None of the steps ran." (as the main path never says it).
    func test_confirmTimeoutWithAnUnsurePickIsNotNoneRan() async throws {
        let s = try service(ScriptedProvider([held]), budgets: AskBudgets(planTime: .milliseconds(10)))
        let pending = try await plan(s)
        let gate = Gate()
        hub.setPlayHook { await gate.pass() }
        let result = try await s.confirm(AskConfirmRequest(id: pending.id, choice: .run))
        gate.open()
        XCTAssertEqual(result.actions.map(\.state), [.unsure, .dropped, .dropped])
        XCTAssertNil(result.message)
    }

    /// The confirm path's message: "None of the steps ran." only when
    /// nothing ran and nothing may still land; a definite failure beside a
    /// pick that may still land is "Done 0 of N." (centipede-2yy), as the app says.
    func test_confirmMessageCountsUnsureAsNotFailed() {
        func message(_ states: [AskActionState]) -> String? {
            AskService.confirmMessage(states.map { AskAction(state: $0, line: "l") })
        }
        XCTAssertNil(message([.unsure]))
        XCTAssertNil(message([.unsure, .dropped]))
        XCTAssertNil(message([.ran, .failed]))
        XCTAssertNil(message([.ran, .unsure]))
        XCTAssertEqual(message([.failed, .unsure]), "Done 0 of 2.", "never “none ran” beside “may still happen”")
        XCTAssertEqual(message([.unsure, .failed, .dropped]), "Done 0 of 3.")
        XCTAssertEqual(AskWording.done(0, of: 2), "Done 0 of 2.")
        XCTAssertEqual(AskWording.done(2, of: 3), "Done 2 of 3.")
        XCTAssertEqual(message([.failed]), AskWording.noneRan)
        XCTAssertEqual(message([.dropped, .dropped]), AskWording.noneRan)
        XCTAssertNil(message([]), "no actions: nothing to say")
    }

    func test_expiredPlanIs404() async throws {
        let s = try service(ScriptedProvider([held]))
        let pending = try await plan(s)
        let log = ActivityLog(s.activity())
        clock.advance(.seconds(121))
        await notFound { try await s.confirm(AskConfirmRequest(id: pending.id, choice: .run)) }
        await log.wait { $0.last == .idle }
        XCTAssertEqual(hub.calls(.play), [])
    }

    func test_planExpiryTimerReturnsToIdle() async throws {
        let s = try service(ScriptedProvider([held]), planLifetime: .milliseconds(100))
        let pending = try await plan(s)
        let log = ActivityLog(s.activity())
        await log.wait { $0.last == .idle }
        await notFound { try await s.confirm(AskConfirmRequest(id: pending.id, choice: .run)) }
    }

    func test_newAskReplacesPendingPlan() async throws {
        let s = try service(ScriptedProvider([held, picks([], reply: "Nothing.")]))
        let first = try await plan(s)
        let second = await s.ask(AskRequest(text: "y", zone: "z1"))
        XCTAssertEqual(second.status, .done)
        await notFound { try await s.confirm(AskConfirmRequest(id: first.id, choice: .run)) }
    }

    func test_callerCancellationDoesNotCancelAsk() async throws {
        let gate = Gate()
        let provider = ScriptedProvider([.wait(gate, .calls([call("search", ["query": .string("x")])])),
                                         picks([], reply: "Done.")])
        let s = try service(provider)
        let log = ActivityLog(s.activity())
        let caller = Task { await s.ask(AskRequest(text: "x", zone: "z1")) }
        await gate.reached()
        caller.cancel()
        gate.open()
        _ = await caller.value
        await log.wait { if case .finished = $0.last { return true } else { return false } }
        XCTAssertEqual(provider.requests.count, 2, "the second turn still happens")
        guard case .finished(let result, _) = log.values.last else { return XCTFail() }
        XCTAssertEqual(result.message, "Done.")
    }

    // MARK: stop

    /// Stop while the model works: the ask ends at once as done "Stopped."
    /// (not a failure), no further turn or pick runs, and the reply is
    /// "Stopped." even though the model would have answered.
    func test_stopDuringTheLoopEndsStoppedAndRunsNothing() async throws {
        let gate = Gate()
        let provider = ScriptedProvider([.wait(gate, picks([album("Crescent", "queue_next")], reply: "Crescent, next."))])
        let s = try service(provider)
        let log = ActivityLog(s.activity())
        let first = Task { await s.ask(AskRequest(text: "x", zone: "z1")) }
        await gate.reached()
        await s.stop()
        let result = await first.value
        XCTAssertEqual(result, AskResult(status: .done, message: AskWording.stopped))
        await log.wait { if case .finished = $0.last { return true } else { return false } }
        guard case .finished(let published, let exchange) = log.values.last else { return XCTFail() }
        XCTAssertEqual(published, result)
        XCTAssertEqual(exchange.reply, AskWording.stopped)
        XCTAssertNil(exchange.trail.current)
        gate.open()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(provider.requests.count, 1)
        XCTAssertEqual(hub.calls(.play), [], "the model's late choice never runs")
    }

    /// Stop while the picks run: the picks that ran stay as ran actions, the
    /// rest don't run, and the model's reply gives way to "Stopped.".
    func test_stopDuringPicksKeepsWhatRan() async throws {
        let gate = Gate()
        let count = OSAllocatedUnfairLock(initialState: 0)
        hub.setPlayHook {
            if count.withLock({ n -> Int in n += 1; return n }) == 2 { await gate.pass() }
        }
        let s = try service(ScriptedProvider([picks([album("A", "add_to_queue"), album("B", "add_to_queue"),
                                                     album("C", "add_to_queue")], reply: "Three for you.")]))
        let log = ActivityLog(s.activity())
        let first = Task { await s.ask(AskRequest(text: "x", zone: "z1")) }
        await gate.reached()
        await s.stop()
        let result = await first.value
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(result.message, AskWording.stopped)
        XCTAssertEqual(result.actions.map(\.state), [.ran, .unsure, .dropped])
        await log.wait { if case .finished = $0.last { return true } else { return false } }
        guard case .finished(_, let exchange) = log.values.last else { return XCTFail() }
        XCTAssertEqual(exchange.reply, AskWording.stopped)
        gate.open()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(hub.calls(.play).count, 2)
    }

    /// A stopped ask frees the service: the next ask runs normally.
    func test_askAfterStopRunsNormally() async throws {
        let gate = Gate()
        let s = try service(ScriptedProvider([.wait(gate, picks([])), picks([], reply: "Fine.")]))
        let first = Task { await s.ask(AskRequest(text: "one", zone: "z1")) }
        await gate.reached()
        await s.stop()
        _ = await first.value
        gate.open()
        let second = await s.ask(AskRequest(text: "two", zone: "z1"))
        XCTAssertEqual(second, AskResult(status: .done, message: "Fine."))
    }

    /// A stop that lands after the picks all ran (the ask hasn't answered
    /// yet) cut nothing: the result is the real one, not "Stopped.".
    func test_lateStopAfterThePicksRanKeepsTheResult() async throws {
        let s = try service(ScriptedProvider([picks([album("A", "add_to_queue"), album("B", "add_to_queue")],
                                                    reply: "Two for you.")]))
        await s.setAfterPicks { await s.stop() }
        let result = await s.ask(AskRequest(text: "x", zone: "z1"))
        XCTAssertEqual(result.message, "Two for you.")
        XCTAssertEqual(result.actions.map(\.state), [.ran, .ran])
    }

    /// Stop twice while the model works: one stopped result, one `.finished`.
    func test_stopTwiceGivesOneResult() async throws {
        let gate = Gate()
        let s = try service(ScriptedProvider([.wait(gate, picks([]))]))
        let log = ActivityLog(s.activity())
        let first = Task { await s.ask(AskRequest(text: "x", zone: "z1")) }
        await gate.reached()
        await s.stop()
        await s.stop()
        let result = await first.value
        XCTAssertEqual(result, AskResult(status: .done, message: AskWording.stopped))
        gate.open()
        try await Task.sleep(for: .milliseconds(100))
        let finished = log.values.filter { if case .finished = $0 { return true } else { return false } }
        XCTAssertEqual(finished.count, 1)
    }

    /// A stop after the ask answered changes nothing for the next ask.
    func test_stopAfterTheResultLeavesTheNextAsk() async throws {
        let s = try service(ScriptedProvider([picks([], reply: "One."), picks([], reply: "Two.")]))
        let first = await s.ask(AskRequest(text: "one", zone: "z1"))
        XCTAssertEqual(first.message, "One.")
        await s.stop()
        let second = await s.ask(AskRequest(text: "two", zone: "z1"))
        XCTAssertEqual(second, AskResult(status: .done, message: "Two."))
    }

    /// Nothing running: stop does nothing, and the next ask isn't stopped.
    func test_stopWhenIdleDoesNothing() async throws {
        let s = try service(ScriptedProvider([picks([], reply: "Fine.")]))
        await s.stop()
        let result = await s.ask(AskRequest(text: "x", zone: "z1"))
        XCTAssertEqual(result, AskResult(status: .done, message: "Fine."))
    }

    /// A confirmed plan's run isn't stopped: the user just chose Play.
    func test_stopDoesNotStopAPlanRun() async throws {
        let s = try service(ScriptedProvider([held]))
        let pending = try await plan(s)
        let gate = Gate()
        hub.setPlayHook { await gate.pass() }
        let confirm = Task { try await s.confirm(AskConfirmRequest(id: pending.id, choice: .run)) }
        await gate.reached()
        await s.stop()
        gate.open()
        let result = try await confirm.value
        XCTAssertEqual(result.actions.map(\.state), [.ran, .ran, .ran])
        XCTAssertNil(result.message)
    }

    func test_serviceIsTheHubsAskHandler() async throws {
        let s = try service(ScriptedProvider([]))
        let handler: any AskHandling = s
        let health = await handler.askHealth()
        XCTAssertTrue(health.signedIn)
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
        XCTAssertEqual(AskWording.text(for: .planUnavailable), "ChatGPT plan use isn’t available right now.")
        XCTAssertEqual(AskWording.text(for: .planLimit), "You’ve hit your ChatGPT plan’s usage limit.")
        XCTAssertEqual(AskWording.text(for: .notEligible), "This ChatGPT account can’t be used for asks.")
        XCTAssertEqual(AskWording.text(for: .unsupported), "ChatGPT couldn’t handle that request.")
        XCTAssertEqual(AskWording.text(for: .network), "Couldn’t reach OpenAI. Check your connection.")
        XCTAssertEqual(AskWording.text(for: .timeout), "That took too long. Try again.")
        XCTAssertEqual(AskWording.text(for: .model), "ChatGPT’s answer couldn’t be used. Try again.")
        XCTAssertEqual(AskWording.busy, "Another ask is still running.")
    }

    func test_askWithoutZoneFails() async throws {
        let provider = ScriptedProvider([.text("never")])
        let s = try service(provider)
        let result = await s.ask(AskRequest(text: "x", zone: nil))
        XCTAssertEqual(result.status, .failed)
        XCTAssertTrue(provider.requests.isEmpty)
        XCTAssertTrue(hub.calls(.zones).isEmpty, "no zone is picked")
    }

    // MARK: steps

    private func isFinished(_ values: [AskActivity]) -> Bool {
        if case .finished = values.last { return true } else { return false }
    }

    func test_runningCarriesWholeTrail() async throws {
        let s = try service(ScriptedProvider([.calls([call("search", ["query": .string("Crescent")])]),
                                              picks([album("Crescent", "queue_next")], reply: "Crescent, next.")]))
        let log = ActivityLog(s.activity())
        let result = await s.ask(AskRequest(text: "queue crescent", zone: "z1"))
        await log.wait(isFinished)
        let running = log.values.compactMap { a -> AskExchange? in
            if case .running(let ex) = a { return ex } else { return nil }
        }
        let last = try XCTUnwrap(running.last)
        XCTAssertEqual(last.trail.done, ["Searched Roon"])
        XCTAssertEqual(last.trail.current, "Choosing what to play…")
        guard case .finished(let finishedResult, let ex) = log.values.last else { return XCTFail() }
        XCTAssertEqual(finishedResult, result)
        XCTAssertEqual(ex.text, "queue crescent")
        XCTAssertNil(ex.trail.current)
        XCTAssertEqual(ex.trail.done, ["Searched Roon"])
        XCTAssertEqual(ex.reply, result.message)
    }

    func test_noRunningAfterFinished() async throws {
        let bus = EventBus<AskActivity>(replayLatest: true)
        let log = ActivityLog(bus.subscribe())
        let relay = StepRelay(text: "x", bus: bus)
        relay.step(.toolStarted("search"))
        await log.wait { $0.count == 1 }
        let exchange = relay.finish(reply: "Done.")
        XCTAssertNil(exchange.trail.current)
        XCTAssertEqual(exchange.reply, "Done.")
        let result = AskResult(status: .done, message: "Done.")
        bus.publish(.finished(result, exchange))
        await log.wait(isFinished)
        relay.step(.toolStarted("search"))
        relay.step(.toolEnded("search"))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(log.values.last, .finished(result, exchange))
        XCTAssertEqual(log.values.count, 2)
    }

    func test_confirmPublishesPlayingThenFinishedWithReply() async throws {
        for (choice, line) in [(AskChoice.run, "Playing…"), (.queue, "Queueing…")] {
            hub = FakeHub()
            let s = try service(ScriptedProvider([.calls([call("search", ["query": .string("Coltrane")])]), held]))
            let pending = try await plan(s)
            let log = ActivityLog(s.activity())
            await log.wait(isFinished)
            guard case .finished(let heldResult, let heldExchange) = log.values.last else { return XCTFail() }
            _ = try await s.confirm(AskConfirmRequest(id: pending.id, choice: choice))
            await log.wait { $0.count == 3 }
            guard case .running(let running) = log.values[1] else { return XCTFail("\(log.values)") }
            XCTAssertEqual(running.trail.current, line)
            XCTAssertEqual(running.trail.done, ["Searched Roon"])
            XCTAssertEqual(running.trail.done, heldExchange.trail.done)
            guard case .finished(_, let ex) = log.values[2] else { return XCTFail("\(log.values)") }
            XCTAssertEqual(ex.reply, heldResult.message)
            XCTAssertEqual(ex.reply, "Here you go.")
            XCTAssertNil(ex.trail.current)
            XCTAssertEqual(ex.trail.done, ["Searched Roon"])
        }
    }

    func test_cancelStillPublishesFinished() async throws {
        let s = try service(ScriptedProvider([held]))
        let pending = try await plan(s)
        let log = ActivityLog(s.activity())
        await log.wait(isFinished)
        guard case .finished(_, let heldExchange) = log.values.last else { return XCTFail() }
        let result = try await s.confirm(AskConfirmRequest(id: pending.id, choice: .cancel))
        await log.wait { $0.count == 2 }
        XCTAssertEqual(log.values.last, .finished(result, heldExchange))
    }
}
