import XCTest
import os
import CentipedeCore
import CentipedeHub
import CentipedeTools
import OpenAIResponses
@testable import CentipedeAsk

final class AskLoopTests: XCTestCase {
    private var dir: URL!
    private var hub: FakeHub!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ask-loop-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        hub = FakeHub()
    }

    override func tearDown() {
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    private func run(_ provider: ScriptedProvider, text: String = "play some late Coltrane", zone: String = "z1",
                     budgets: AskBudgets = AskBudgets(),
                     onStep: @escaping @Sendable (AskLoopStep) -> Void = { _ in }) async -> AskLoopOutcome {
        await AskLoop(hub: hub, configDir: dir, provider: provider, model: "gpt-test", budgets: budgets,
                      moods: [], onStep: onStep).run(text: text, zone: zone)
    }

    /// Runs the loop and returns the steps it reported, in order.
    private func steps(_ provider: ScriptedProvider) async -> [AskLoopStep] {
        let steps = OSAllocatedUnfairLock(initialState: [AskLoopStep]())
        _ = await run(provider, onStep: { step in steps.withLock { $0.append(step) } })
        return steps.withLock { $0 }
    }

    private func choose(_ picks: [[String: JSONValue]], reply: String = "Interstellar Space.") -> FunctionCall {
        call("choose", ["picks": .array(picks.map { .object($0) }), "reply": .string(reply)])
    }

    private func album(_ title: String, _ action: String = "play_now") -> [String: JSONValue] {
        ["kind": .string("album"), "title": .string(title), "artist": .string("John Coltrane"),
         "action": .string(action)]
    }

    /// Every `function_call_output` sent in the provider's last request, by call id.
    private func outputs(_ provider: ScriptedProvider) -> [String: String] {
        var out: [String: String] = [:]
        for item in provider.requests.last?.input ?? [] {
            if case .functionCallOutput(let id, let output) = item { out[id] = output }
        }
        return out
    }

    func test_chooseInFirstTurnEndsLoop() async throws {
        let provider = ScriptedProvider([.calls([choose([album("Interstellar Space")])])])
        let outcome = await run(provider)
        XCTAssertEqual(provider.requests.count, 1)
        XCTAssertEqual(outcome.result.status, .done)
        XCTAssertEqual(outcome.result.message, "Interstellar Space.")
        XCTAssertEqual(outcome.result.actions, [])
        XCTAssertEqual(outcome.choice?.picks, [AskPick(kind: .album, title: "Interstellar Space",
                                                       artist: "John Coltrane", action: .playNow)])
        XCTAssertEqual(outcome.zone, "z1")
    }

    func test_firstRequestCarriesInstructionsAndMessage() async throws {
        let provider = ScriptedProvider([.calls([choose([album("Meditations")])])])
        _ = await run(provider)
        let first = try XCTUnwrap(provider.requests.first)
        XCTAssertEqual(first.instructions, AskInstructions.text)
        XCTAssertEqual(first.namespaceDescription, AskInstructions.namespaceDescription)
        guard case .userText(let text)? = first.input.first else { return XCTFail("no first message") }
        XCTAssertTrue(text.contains("\nZone: Office, playing\nNow playing: Naima — John Coltrane — Giant Steps\n"), text)
        XCTAssertTrue(text.hasSuffix("\n\nAsk: play some late Coltrane"))
        XCTAssertEqual(first.tools.map(\.name), AskTools.offered(configDir: dir, moods: []).map(\.spec.name) + ["choose"])
    }

    func test_readsThenChoose() async throws {
        let read = call("search", ["query": .string("Kali Malone")])
        let provider = ScriptedProvider([.calls([read]), .calls([choose([album("Burning Song")])])])
        let outcome = await run(provider, text: "the new kali malone album")
        XCTAssertEqual(provider.requests.count, 2)
        XCTAssertEqual(hub.calls(.search), ["q=Kali Malone limit=8"])
        XCTAssertNotNil(outputs(provider)[read.callId])
        XCTAssertEqual(outcome.choice?.picks.first?.title, "Burning Song")
    }

    func test_chooseWithReadsInSameTurnSkipsReads() async throws {
        let read = call("search", ["query": .string("Coltrane")])
        let provider = ScriptedProvider([.calls([read, choose([album("Sun Ship")])])])
        let outcome = await run(provider)
        XCTAssertEqual(hub.calls(.search), [])
        XCTAssertEqual(outcome.choice?.picks.first?.title, "Sun Ship")
    }

    func test_invalidChooseIsReturnedAsToolError() async throws {
        let bad = choose(Array(repeating: album("X", "add_to_queue"), count: 6))
        let read = call("search", ["query": .string("x")])
        let provider = ScriptedProvider([.calls([bad, read]), .calls([choose([album("Meditations")])])])
        let outcome = await run(provider)
        XCTAssertEqual(provider.requests.count, 2)
        let out = outputs(provider)
        XCTAssertTrue(out[bad.callId]?.contains("At most 25 picks, and at most 5 that aren't tracks.") ?? false, "\(out)")
        XCTAssertEqual(out[read.callId], #"{"error":"Not run: choose was called."}"#)
        XCTAssertEqual(hub.calls(.search), [])
        XCTAssertEqual(outcome.choice?.picks.first?.title, "Meditations")
    }

    func test_invalidChooseOnLastRoundEndsWithNoPick() async throws {
        let bad = { self.choose([self.album("A", "queue_next"), self.album("B")]) }
        let provider = ScriptedProvider([.calls([bad()]), .calls([bad()]), .calls([bad()])])
        let outcome = await run(provider)
        XCTAssertEqual(provider.requests.count, 3)
        XCTAssertEqual(outcome.result.status, .done)
        XCTAssertNil(outcome.choice)
        XCTAssertEqual(outcome.result.message, AskWording.noPick)
    }

    func test_textOnlyTurnIsNothingFits() async throws {
        let outcome = await run(ScriptedProvider([.text("I can't find that.")]))
        XCTAssertEqual(outcome.result.status, .done)
        XCTAssertEqual(outcome.choice, AskPicks(picks: [], reply: "I can't find that."))
        XCTAssertEqual(outcome.result.message, "I can't find that.")

        let empty = await run(ScriptedProvider([.text("  ")]))
        XCTAssertEqual(empty.result.message, AskWording.noPick)
    }

    func test_unknownToolIsAnError() async throws {
        let bad = call("play", ["query": .string("Kid A")])
        let provider = ScriptedProvider([.calls([bad]), .calls([choose([album("Kid A")])])])
        _ = await run(provider)
        XCTAssertEqual(hub.calls(.play), [])
        XCTAssertEqual(outputs(provider)[bad.callId], #"{"error":"Unknown tool: play"}"#)
    }

    func test_requestSettings() async throws {
        let provider = ScriptedProvider([.calls([call("search", ["query": .string("a")])]),
                                         .calls([call("search", ["query": .string("b")])]),
                                         .calls([choose([album("Ascension")])])])
        _ = await run(provider)
        XCTAssertEqual(provider.requests.count, 3)
        for r in provider.requests {
            XCTAssertEqual(r.reasoningEffort, "low")
            XCTAssertTrue(r.includeEncryptedReasoning)
            XCTAssertEqual(r.parallelToolCalls, true)
            XCTAssertEqual(r.toolChoice, JSONValue.string("required"))
        }
        XCTAssertGreaterThan(provider.requests[1].tools.count, 1)
        XCTAssertEqual(provider.requests[2].tools.map(\.name), ["choose"])
    }

    func test_defaultBudgetIsThreeRounds() {
        XCTAssertEqual(AskBudgets().rounds, 3)
        XCTAssertEqual(AskBudgets().askTime, .seconds(60))
        XCTAssertEqual(AskBudgets().planTime, .seconds(30))
    }

    // A matched play takes about 1 s, so the plan run gets 2 s a pick.
    func test_planTimeGrowsWithThePicks() {
        XCTAssertEqual(AskBudgets().planTime(forPicks: 1), .seconds(30))
        XCTAssertEqual(AskBudgets().planTime(forPicks: 15), .seconds(30))
        XCTAssertEqual(AskBudgets().planTime(forPicks: 25), .seconds(50))
        XCTAssertEqual(AskBudgets(planTime: .seconds(90)).planTime(forPicks: 25), .seconds(90))
    }

    func test_neverReadsHQPlayer() async throws {
        try #"{"host":"10.0.0.5"}"#.write(to: dir.appendingPathComponent("hqplayer.json"), atomically: true, encoding: .utf8)
        _ = await run(ScriptedProvider([.calls([choose([album("Expression")])])]))
        XCTAssertEqual(hub.calls(.hqStatus), [])
    }

    func test_zoneWasPlayingFromZones() async throws {
        let playing = await run(ScriptedProvider([.calls([choose([album("Expression")])])]))
        XCTAssertTrue(playing.zoneWasPlaying)
        let stopped = await run(ScriptedProvider([.calls([choose([album("Expression")])])]), zone: "z2")
        XCTAssertFalse(stopped.zoneWasPlaying)
    }

    func test_timeoutFails() async throws {
        let start = ContinuousClock.now
        let outcome = await run(ScriptedProvider([.hang]), budgets: AskBudgets(askTime: .milliseconds(200)))
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(1))
        XCTAssertEqual(outcome.result.status, .failed)
        XCTAssertEqual(outcome.result.error, .timeout)
        XCTAssertNil(outcome.choice)
    }

    func test_providerErrorFails() async throws {
        let outcome = await run(ScriptedProvider([.fail(ChatGPTError.api(status: 429, code: "usage_limit_reached",
                                                                          param: nil, requestId: nil))]))
        XCTAssertEqual(outcome.result.status, .failed)
        XCTAssertEqual(outcome.result.error, .planLimit)
    }

    /// Picks with an empty reply: no "Nothing to play" over music that plays.
    func test_emptyReplyWithPicksHasNoNoPickMessage() async throws {
        let provider = ScriptedProvider([.calls([choose([album("Crescent")], reply: "")])])
        let outcome = await run(provider)
        XCTAssertEqual(outcome.result.status, .done)
        XCTAssertNil(outcome.result.message)
        XCTAssertEqual(outcome.choice?.picks.count, 1)
    }

    func test_reportsStepsInOrder() async throws {
        let provider = ScriptedProvider([
            .calls([call("search", ["query": .string("Coltrane")]), call("recent_history", ["window": .string("7d")])]),
            .calls([choose([album("Sun Ship")])]),
        ])
        let reported = await steps(provider)
        XCTAssertEqual(reported, [.toolStarted("search"), .toolEnded("search"),
                                  .toolStarted("recent_history"), .toolEnded("recent_history"), .choosing])
    }

    func test_noStepForUnofferedTool() async throws {
        let provider = ScriptedProvider([.calls([call("nope")]), .text("")])
        let reported = await steps(provider)
        XCTAssertEqual(reported, [])
    }

}
