import XCTest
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

    private func run(_ provider: ScriptedProvider, text: String = "play some Coltrane", zone: String = "z1",
                     budgets: AskBudgets = AskBudgets()) async -> AskLoopOutcome {
        await AskLoop(hub: hub, configDir: dir, provider: provider, model: "gpt-test", budgets: budgets)
            .run(text: text, zone: zone)
    }

    /// Every `function_call_output` the provider was sent, by call id, from its last request.
    private func outputs(_ provider: ScriptedProvider) -> [String: String] {
        var out: [String: String] = [:]
        for item in provider.requests.last?.input ?? [] {
            if case .functionCallOutput(let id, let output) = item { out[id] = output }
        }
        return out
    }

    private func echoes(_ provider: ScriptedProvider) -> [String: String] {
        var out: [String: String] = [:]
        for item in provider.requests.last?.input ?? [] {
            if case .functionCall(let id, _, _, let arguments) = item { out[id] = arguments }
        }
        return out
    }

    private func json(_ text: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    // MARK: first request

    func test_firstRequestCarriesSummaryInstructionsAndTools() async throws {
        let provider = ScriptedProvider([.text("Nothing to do.")])
        _ = await run(provider)
        let first = try XCTUnwrap(provider.requests.first)
        XCTAssertEqual(first.instructions, AskInstructions.text)
        XCTAssertEqual(first.namespace, "centipede")
        XCTAssertEqual(first.namespaceDescription, AskInstructions.namespaceDescription)
        let names = Set(first.tools.map(\.name))
        XCTAssertTrue(names.isDisjoint(with: ["get_image", "select_zone", "library_rebuild"]))
        XCTAssertTrue(names.contains("play"))
        XCTAssertTrue(first.tools.allSatisfy { !$0.strict })
        XCTAssertEqual(first.model, "gpt-test")
        XCTAssertEqual(first.reasoningEffort, "low")
        XCTAssertTrue(first.includeEncryptedReasoning)
        XCTAssertNil(first.parallelToolCalls)
        XCTAssertEqual(first.input.count, 1)
        guard case .userText(let text) = first.input[0] else { return XCTFail("not user text") }
        XCTAssertTrue(text.contains("Zone: Office (z1), playing."), text)
        XCTAssertTrue(text.contains("Now playing: Naima — John Coltrane — Giant Steps."), text)
        XCTAssertTrue(text.contains("Next: Mr. P.C.."), text)
        XCTAssertTrue(text.hasSuffix("\n\nAsk: play some Coltrane"), text)
    }

    func test_instructionsTextIsExact() {
        XCTAssertEqual(AskInstructions.text, """
            You control Roon music playback for one zone, named below, through the centipede tools. Find music with search, browse_library or the library tools before playing it, and use only item keys and session keys that a tool returned during this ask. Prefer the user's own library. "This" means what is playing now. Change volume, zones, grouping or HQPlayer only when the ask is about them. Some actions wait for the user's confirmation: a tool result of "accepted" means the action is planned, so carry on as if it ran. Finish with one or two short sentences saying what you did. If nothing fits, say so and do nothing.
            """)
    }

    func test_zoneSummaryToleratesErrorsAndMissingParts() async {
        hub.zonesResult = [FakeHub.kitchen]
        hub.queueResult = QueueList(items: [])
        let stopped = await AskLoop.zoneSummary(hub: hub, zone: "z2")
        XCTAssertEqual(stopped, "Zone: Kitchen (z2), stopped.")

        hub.queueResult = QueueList(items: (1...8).map { QueueEntry(track: "T\($0)") })
        let queued = await AskLoop.zoneSummary(hub: hub, zone: "z2")
        XCTAssertEqual(queued, "Zone: Kitchen (z2), stopped.\nNext: T1; T2; T3; T4; T5.")

        hub.setFailure(HubError(.upstreamError, "down"))
        let failed = await AskLoop.zoneSummary(hub: hub, zone: "z2")
        XCTAssertEqual(failed, "Zone: z2.")
    }

    func test_snapshotFollowsHubZonesAndHQPlayer() async throws {
        hub.zonesResult = [FakeHub.office, FakeHub.kitchen,
                           ZoneInfo(id: "z3", displayName: "Den", state: "loading", outputs: [])]
        var snap = await AskLoop.snapshot(hub: hub, zone: "z2", configDir: dir)
        XCTAssertEqual(snap.targetZone, "z2")
        XCTAssertEqual(snap.zones.map(\.id), ["z1", "z2", "z3"])
        XCTAssertEqual(snap.zones.map(\.playing), [true, false, true])
        XCTAssertEqual(snap.zones[0].outputs.map(\.id), ["o1"])
        XCTAssertEqual(snap.zones[0].outputs.first?.volume, 40)
        XCTAssertFalse(snap.hqplayerPlaying)
        XCTAssertTrue(hub.calls(.hqStatus).isEmpty, "HQPlayer not configured: not queried")

        try #"{"host":"10.0.0.5"}"#.write(to: dir.appendingPathComponent("hqplayer.json"), atomically: true, encoding: .utf8)
        hub.hqStatusResult = .success(HQStatusInfo(attributes: [:], state: 2))
        snap = await AskLoop.snapshot(hub: hub, zone: "z2", configDir: dir)
        XCTAssertTrue(snap.hqplayerPlaying)
        hub.hqStatusResult = .success(HQStatusInfo(attributes: [:], state: 1))
        snap = await AskLoop.snapshot(hub: hub, zone: "z2", configDir: dir)
        XCTAssertFalse(snap.hqplayerPlaying)
        hub.hqStatusResult = .failure(HubError(.upstreamError, "down"))
        snap = await AskLoop.snapshot(hub: hub, zone: "z2", configDir: dir)
        XCTAssertTrue(snap.hqplayerPlaying, "an unreadable status holds rather than interrupts")
    }

    // MARK: confirm rule

    func test_readsAndQueueRunAtOnce() async throws {
        let provider = ScriptedProvider([
            .calls([call("search", ["query": .string("Crescent")]),
                    call("play", ["query": .string("Crescent"), "action": .string("queue_next")])]),
            .text("Queued Crescent."),
        ])
        let outcome = await run(provider)
        XCTAssertEqual(outcome.result.status, .done)
        XCTAssertEqual(outcome.result.message, "Queued Crescent.")
        XCTAssertNil(outcome.result.pending)
        XCTAssertEqual(outcome.zone, "z1")
        XCTAssertEqual(hub.calls(.play), ["query=Crescent action=queue_next zone=z1"])
        XCTAssertEqual(hub.calls(.search).count, 1)
        XCTAssertEqual(outcome.result.actions, [AskAction(state: .ran, line: "Queue “Crescent” after the current track")])
        XCTAssertTrue(outcome.held.isEmpty)
    }

    func test_holdFromFirstInterrupt() async throws {
        let provider = ScriptedProvider([
            .calls([call("play", ["query": .string("A Love Supreme"), "action": .string("play_now")]),
                    call("play", ["query": .string("Crescent"), "action": .string("queue_next")]),
                    call("search", ["query": .string("Coltrane")])]),
            .text("Planned."),
        ])
        let outcome = await run(provider)
        XCTAssertTrue(hub.calls(.play).isEmpty)
        XCTAssertEqual(hub.calls(.search).count, 1)
        XCTAssertEqual(outcome.result.status, .needsConfirmation)
        XCTAssertEqual(outcome.held.count, 2)
        XCTAssertEqual(outcome.held.map(\.kind), [.interrupt, .change])
        XCTAssertEqual(outcome.held.map(\.line), [
            "Play “A Love Supreme” now, replacing what's playing",
            "Queue “Crescent” after the current track",
        ])
        XCTAssertEqual(outcome.held[0].args["zone_id"], .string("z1"))
        let outs = outputs(provider)
        let firstTurn = provider.requests[1].input.compactMap { item -> String? in
            if case .functionCall(let id, _, let name, _) = item, name == "play" { return id }
            return nil
        }
        XCTAssertEqual(firstTurn.count, 2)
        for id in firstTurn { XCTAssertEqual(outs[id], #"{"status":"accepted"}"#) }
        XCTAssertEqual(outcome.result.actions.map(\.state), [.pending, .pending])
    }

    func test_browseHoldBrowseRun() async throws {
        hub.browseResult = BrowsePage(items: [BrowseItemInfo(title: "Blue Train", itemKey: "bk1", hint: "action_list")],
                                      sessionKey: "sess")
        let provider = ScriptedProvider([
            .calls([call("browse_library", ["hierarchy": .string("browse")])]),
            .calls([call("play_browse_item", ["item_key": .string("bk1"), "session_key": .string("sess"),
                                              "action": .string("play_now")])]),
            .calls([call("browse_library", ["hierarchy": .string("browse"), "item_key": .string("bk1")])]),
            .text("Blue Train is ready."),
        ])
        let outcome = await run(provider)
        XCTAssertEqual(hub.calls(.browse).count, 2)
        XCTAssertTrue(hub.calls(.play).isEmpty)
        XCTAssertEqual(outcome.result.status, .needsConfirmation)
        XCTAssertEqual(outcome.result.message, "Blue Train is ready.")
        XCTAssertEqual(outcome.held.map(\.line), ["Play “Blue Train” now, replacing what's playing"])
    }

    func test_interruptOnStoppedZoneIsChange() async throws {
        let provider = ScriptedProvider([
            .calls([call("play", ["query": .string("A Love Supreme"), "action": .string("play_now"),
                                  "zone_id": .string("z2")])]),
            .text("Playing."),
        ])
        let outcome = await run(provider)
        XCTAssertEqual(outcome.result.status, .done)
        XCTAssertEqual(hub.calls(.play), ["query=A Love Supreme action=play_now zone=z2"])
        XCTAssertEqual(outcome.result.actions, [AskAction(state: .ran, line: "Play “A Love Supreme” in Kitchen")])
    }

    func test_unknownZoneIdIsHeld() async throws {
        // The hub accepts an output id as a zone id; the snapshot can't judge it.
        let provider = ScriptedProvider([
            .calls([call("play", ["query": .string("X"), "action": .string("play_now"), "zone_id": .string("o1")])]),
            .text("ok"),
        ])
        let outcome = await run(provider)
        XCTAssertTrue(hub.calls(.play).isEmpty)
        XCTAssertEqual(outcome.held.count, 1)
    }

    func test_zonePinnedAndInjected() async throws {
        let provider = ScriptedProvider([
            .after({ [hub] in hub!.selectedZone = "z2" },
                   .calls([call("pause"), call("now_playing")])),
            .text("Paused."),
        ])
        let outcome = await run(provider)
        XCTAssertEqual(hub.calls(.transport), ["command=pause zone=z1"])
        XCTAssertEqual(hub.calls(.nowPlaying), ["zone=z1"])
        XCTAssertEqual(outcome.result.status, .done)
    }

    func test_echoKeepsOriginalArgumentsAndResendsReasoning() async throws {
        let reasoning: JSONValue = .object(["type": .string("reasoning"), "encrypted_content": .string("abc")])
        let setVolume = call("set_volume", ["value": .number(45)])
        let provider = ScriptedProvider([
            .calls([setVolume], reasoning: [reasoning]),
            .text("Done."),
        ])
        let outcome = await run(provider)
        XCTAssertEqual(hub.calls(.setVolume), ["change=absolute(45) zone=nil output=o1"])
        XCTAssertEqual(echoes(provider)[setVolume.callId], setVolume.arguments)
        XCTAssertFalse(setVolume.arguments.contains("o1"))
        let second = provider.requests[1].input
        XCTAssertTrue(second.contains { if case .raw(let v) = $0 { return v == reasoning } else { return false } })
        // Order: user text, reasoning, call echo, output.
        guard second.count == 4, case .raw = second[1], case .functionCall = second[2],
              case .functionCallOutput = second[3] else { return XCTFail("history order: \(second)") }
        XCTAssertEqual(outcome.result.actions, [AskAction(state: .ran, line: "Set the volume to 45")])
    }

    func test_oneLedgerAddsUpVolumeSteps() async throws {
        let provider = ScriptedProvider([
            .calls([call("adjust_volume", ["delta": .number(6)])]),
            .calls([call("adjust_volume", ["delta": .number(6)])]),
            .text("Louder."),
        ])
        let outcome = await run(provider)
        XCTAssertEqual(hub.calls(.setVolume), ["change=delta(6) zone=nil output=o1"])
        XCTAssertEqual(outcome.result.status, .needsConfirmation)
        XCTAssertEqual(outcome.held.map(\.kind), [.interrupt])
        XCTAssertEqual(outcome.held.first?.args["output_id"], .string("o1"))
    }

    func test_failedVolumeCallIsNotRecorded() async throws {
        let provider = ScriptedProvider([
            .after({ [hub] in hub!.setFailure(HubError(.upstreamError, "down")) },
                   .calls([call("adjust_volume", ["delta": .number(8)])])),
            .after({ [hub] in hub!.setFailure(nil) },
                   .calls([call("adjust_volume", ["delta": .number(8)])])),
            .text("ok"),
        ])
        let outcome = await run(provider)
        XCTAssertEqual(outcome.result.actions.map(\.state), [.failed, .ran])
        XCTAssertNotNil(outcome.result.actions[0].detail)
        XCTAssertTrue(outcome.held.isEmpty, "the failed step didn't move the volume")
    }

    func test_pinnedZoneWithoutOutputsHoldsVolume() async throws {
        hub.zonesResult = [ZoneInfo(id: "z1", displayName: "Office", state: "stopped", outputs: [])]
        let provider = ScriptedProvider([
            .calls([call("set_volume", ["value": .number(20)]), call("mute", ["muted": .bool(false)])]),
            .text("ok"),
        ])
        let outcome = await run(provider)
        XCTAssertTrue(hub.calls(.setVolume).isEmpty)
        XCTAssertTrue(hub.calls(.setMute).isEmpty)
        XCTAssertEqual(outcome.held.map(\.line), ["Set the volume to 20", "Unmute"])
    }

    func test_snapshotNotLiveState() async throws {
        let provider = ScriptedProvider([
            .calls([call("pause")]),
            .after({ [hub] in hub!.setState("z1", "stopped") }, .calls([call("next")])),
            .text("Skipped."),
        ])
        let outcome = await run(provider)
        XCTAssertEqual(hub.calls(.transport), ["command=pause zone=z1"])
        XCTAssertEqual(outcome.result.status, .needsConfirmation)
        XCTAssertEqual(outcome.held.map(\.name), ["next"])
    }

    /// Holding carries across rounds: once an interrupt is held, a plain
    /// change in a later round is held too.
    func test_changeInLaterRoundAfterHeldInterruptIsHeld() async throws {
        let provider = ScriptedProvider([
            .calls([call("next")]),
            .calls([call("play", ["query": .string("Crescent"), "action": .string("queue_next")])]),
            .text("Planned."),
        ])
        let outcome = await run(provider)
        XCTAssertTrue(hub.calls(.transport).isEmpty)
        XCTAssertTrue(hub.calls(.play).isEmpty)
        XCTAssertEqual(outcome.result.status, .needsConfirmation)
        XCTAssertEqual(outcome.held.map(\.name), ["next", "play"])
        XCTAssertEqual(outcome.held.map(\.kind), [.interrupt, .change])
        XCTAssertEqual(outcome.held[1].args["zone_id"], .string("z1"))
        XCTAssertEqual(outcome.result.actions.map(\.state), [.pending, .pending])
    }

    // MARK: budgets and failures

    func test_roundBudget() async throws {
        let provider = ScriptedProvider([], repeating: .calls([call("search", ["query": .string("x")])]))
        let outcome = await run(provider)
        XCTAssertEqual(provider.requests.count, 5)
        XCTAssertEqual(hub.calls(.search).count, 5, "the 5th round's calls still run")
        XCTAssertEqual(outcome.result.status, .done)
        XCTAssertEqual(outcome.result.message, "Stopped after 5 steps.")
    }

    func test_roundBudgetWithHeldCallsNeedsConfirmation() async throws {
        let provider = ScriptedProvider([.calls([call("next")])], repeating: .calls([call("search", ["query": .string("x")])]))
        let outcome = await run(provider)
        XCTAssertEqual(provider.requests.count, 5)
        XCTAssertEqual(outcome.result.status, .needsConfirmation)
        XCTAssertEqual(outcome.held.map(\.name), ["next"])
        XCTAssertNil(outcome.result.message, "the stop message is only for a done ask")
    }

    func test_timeout() async throws {
        let provider = ScriptedProvider([.hang])
        let start = ContinuousClock.now
        let outcome = await run(provider, budgets: AskBudgets(askTime: .milliseconds(200)))
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(1))
        XCTAssertEqual(outcome.result.status, .failed)
        XCTAssertEqual(outcome.result.error, .timeout)
        XCTAssertNil(outcome.result.message)
    }

    /// The ask's time budget returns on time even when a hub call ignores
    /// cancellation; the call in flight may still land, so it isn't listed
    /// as never run.
    func test_timeoutReturnsOnTimeWithAHungHubCall() async throws {
        let gate = Gate()
        hub.setPlayHook { await gate.pass() }
        let provider = ScriptedProvider([
            .calls([call("next", ["zone_id": .string("z2")]),
                    call("play", ["query": .string("Crescent"), "action": .string("queue_next")])]),
            .text("ok"),
        ])
        let start = ContinuousClock.now
        let outcome = await run(provider, budgets: AskBudgets(askTime: .milliseconds(200)))
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(1))
        gate.open()
        XCTAssertEqual(outcome.result.status, .failed)
        XCTAssertEqual(outcome.result.error, .timeout)
        XCTAssertEqual(outcome.result.actions, [
            AskAction(state: .ran, line: "Skip to the next track in Kitchen"),
            AskAction(state: .failed, line: "Queue “Crescent” after the current track", detail: AskWording.noAnswerInTime),
        ])
        XCTAssertTrue(outcome.held.isEmpty)
    }

    /// Held and ran lines both name a zone other than the pinned one.
    func test_linesNameOtherZones() async throws {
        let provider = ScriptedProvider([
            .calls([call("next", ["zone_id": .string("z2")]),
                    call("play", ["query": .string("Blue"), "action": .string("play_now")]),
                    call("next", ["zone_id": .string("z2")])]),
            .text("ok"),
        ])
        let outcome = await run(provider)
        XCTAssertEqual(outcome.result.actions, [
            AskAction(state: .ran, line: "Skip to the next track in Kitchen"),
            AskAction(state: .pending, line: "Play “Blue” now, replacing what's playing"),
            AskAction(state: .pending, line: "Skip to the next track in Kitchen"),
        ])
        XCTAssertEqual(outcome.held.map(\.line), ["Play “Blue” now, replacing what's playing", "Skip to the next track in Kitchen"])
    }

    func test_failureListsRanAndDropsHeld() async throws {
        let provider = ScriptedProvider([
            .calls([call("play", ["query": .string("Crescent"), "action": .string("queue_next")]), call("next")]),
            .fail(ChatGPTError.network),
        ])
        let outcome = await run(provider)
        XCTAssertEqual(outcome.result.status, .failed)
        XCTAssertEqual(outcome.result.error, .network)
        XCTAssertEqual(outcome.result.actions, [
            AskAction(state: .ran, line: "Queue “Crescent” after the current track"),
            AskAction(state: .dropped, line: "Skip to the next track"),
        ])
        XCTAssertTrue(outcome.held.isEmpty)
        XCTAssertTrue(hub.calls(.transport).isEmpty)
    }

    func test_unofferedToolAndBadArgumentsNotRun() async throws {
        let select = call("select_zone", ["zone_id": .string("z2")])
        let image = call("get_image", ["image_key": .string("k")])
        let pause = call("pause", raw: "{not json")
        let array = call("pause", raw: "[1]")
        let provider = ScriptedProvider([
            .calls([select, image, pause, array]),
            .text("Sorry."),
        ])
        let outcome = await run(provider)
        XCTAssertTrue(hub.calls(.selectZone).isEmpty)
        XCTAssertTrue(hub.calls(.image).isEmpty)
        XCTAssertTrue(hub.calls(.transport).isEmpty)
        let outs = outputs(provider)
        for c in [select, image, pause, array] {
            let out = try json(XCTUnwrap(outs[c.callId]))
            XCTAssertNotNil(out["error"]?.stringValue, c.name)
        }
        XCTAssertTrue(outcome.result.actions.isEmpty)
        XCTAssertEqual(outcome.result.status, .done)
        XCTAssertEqual(outcome.result.message, "Sorry.")
    }

    func test_toolOutputTrimmedForModel() async throws {
        hub.searchResult = SearchResult(topLevel: [], artists: [], albums: [],
                                        tracks: (1...30).map { BrowseItemInfo(title: "Track \($0)", subtitle: "A", itemKey: "t\($0)") })
        let search = call("search", ["query": .string("x")])
        let provider = ScriptedProvider([.calls([search]), .text("Found.")])
        _ = await run(provider)
        let out = try json(XCTUnwrap(outputs(provider)[search.callId]))
        let tracks = try XCTUnwrap(out["tracks"]?.arrayValue)
        XCTAssertEqual(tracks.count, 21)
        XCTAssertEqual(tracks.last, .object(["more": .number(10)]))
        XCTAssertEqual(tracks.first?["title"], .string("Track 1"))
    }

    // MARK: error mapping

    func test_errorMapping() {
        let table: [(ChatGPTError, AskErrorCode)] = [
            (.notSignedIn, .notSignedIn),
            (.refreshTerminal("invalid_grant"), .notSignedIn),
            (.invalidClient, .notSignedIn),
            (.planUsageDisabled, .planUnavailable),
            (.api(status: 503, code: "subscription_sharing_usage_unavailable", param: nil, requestId: nil), .planUnavailable),
            (.api(status: 503, code: "subscription_sharing_user_unavailable", param: nil, requestId: nil), .planUnavailable),
            (.admission(503), .planUnavailable),
            (.api(status: 401, code: "subscription_sharing_invalid_user", param: nil, requestId: nil), .planUnavailable),
            (.admission(401), .planUnavailable),
            (.api(status: 429, code: nil, param: nil, requestId: nil), .planLimit),
            (.api(status: 429, code: "rate_limit_exceeded", param: nil, requestId: nil), .planLimit),
            (.streamFailed(code: "subscription_sharing_usage_limit_exceeded"), .planLimit),
            (.api(status: 403, code: "subscription_sharing_user_not_eligible", param: nil, requestId: nil), .notEligible),
            (.api(status: 403, code: "chatpass_v2_workspace_disabled", param: nil, requestId: nil), .notEligible),
            (.api(status: 400, code: "chatpass_v2_anything", param: nil, requestId: nil), .notEligible),
            (.streamFailed(code: "chatpass_v2_x"), .notEligible),
            (.admission(403), .notEligible),
            (.api(status: 403, code: "subscription_sharing_route_not_supported", param: nil, requestId: nil), .unsupported),
            (.api(status: 400, code: "subscription_sharing_unsupported_capability", param: nil, requestId: nil), .unsupported),
            (.network, .network),
            (.server(502), .network),
            (.streamInterrupted, .network),
            (.streamFailed(code: nil), .model),
            (.streamIncomplete, .model),
            (.invalidStream, .model),
            (.api(status: 400, code: "invalid_request_error", param: nil, requestId: nil), .model),
            (.admission(500), .model),
        ]
        for (error, code) in table {
            XCTAssertEqual(AskErrorMapping.code(for: error), code, "\(error)")
        }
        XCTAssertEqual(AskErrorMapping.code(for: URLError(.timedOut)), .model)
    }
}
