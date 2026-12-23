import Foundation
import XCTest
import RoonKit
import CentipedeCore
@testable import CentipedeAsk
import CentipedeHubClient
import OpenAIMock
import OpenAIResponses
@testable import CentipedeHub

/// Layer 2: an ask end to end. `HubClient` → the hub's HTTP server → `Hub`
/// → `AskService` → `ChatGPTProvider` → the mock OpenAI server, with the
/// tools landing on `FakeRoon`. No real network; ephemeral ports; temp dir.
final class AskEndToEndTests: XCTestCase {
    private var dir: URL!
    private var fake: FakeRoon!
    private var hub: Hub!
    private var mock: OpenAIMockServer!
    private var service: AskService!
    private var server: HubServer!
    private var client: HubClient!
    private var port = 0

    private let accessToken = "at_e2e_secret_access_token"
    private let refreshToken = "rt_e2e_secret_refresh_token"
    private let email = "listener@example.com"
    /// The account's subject: never in a response.
    private let subject = "user-e2e-subject-5c1f9a"
    /// JWT-shaped, so a leak of the ID token is unmistakable in a body.
    private let idToken = "eyJhbGciOiJSUzI1NiIsImtpZCI6ImUyZSJ9.eyJzdWIiOiJ1c2VyLWUyZS1zdWJqZWN0In0.c2lnX2UyZV9pZF90b2tlbl9zZWNyZXQ"
    private let hubToken = String(repeating: "ef", count: 32)
    /// Never echoed in any response.
    private let askText = "put that song crescent on after this one please"

    private let z1 = HubFixtures.zone(id: "z1", name: "Office", state: "playing", track: "Something Else",
                                      outputs: [(id: "o1", name: "Office Speaker")])

    override func setUp() async throws {
        dir = try HubFixtures.tempDir()
        try signIn()

        fake = FakeRoon()
        await fake.setPlayResult(BrowsePlayResult(
            matchedItem: BrowseItem(title: "Crescent", subtitle: "John Coltrane", itemKey: "m1"),
            action: .queueNext, alternates: []))
        hub = HubFixtures.makeHub(fake, configDir: dir)
        fake.setConnected()
        fake.sendZones([z1])
        let hub = hub!
        await eventually { ((try? await hub.zones()) ?? []).count == 1 }

        mock = try await OpenAIMockServer.start()
        let endpoints = ChatGPTEndpoints.local(mock.baseURL)
        let auth = ChatGPTAuth(store: ChatGPTCredentialStore(configDir: dir), endpoints: endpoints,
                               http: URLSessionHTTP())
        let provider = ChatGPTProvider(auth: auth, endpoints: endpoints)
        service = AskService(hub: hub, configDir: dir, auth: auth, provider: provider)
        await hub.setAskHandler(service)

        server = HubServer(api: hub, subscribe: { hub.subscribe() },
                           snapshot: { await hub.eventSnapshot() }, token: hubToken)
        port = try await server.start(preferredPort: 0)
        XCTAssertNotEqual(port, HubBootstrap.defaultPort)
        client = HubClient(url: URL(string: "http://127.0.0.1:\(port)")!, token: hubToken)
    }

    override func tearDown() async throws {
        server?.stop()
        await mock?.stop()
        service = nil
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: setup helpers

    /// A signed-in `chatgpt.json` with a fresh access token and model `gpt-test`.
    private func signIn() throws {
        let store = ChatGPTCredentialStore(configDir: dir)
        try store.withLock {
            var c = try store.load()
            c.accounts[subject] = ChatGPTAccount(
                subject: subject, issuer: "https://auth.openai.com", clientId: "oaiapp_test", email: email,
                idToken: idToken,
                tokens: ChatGPTTokens(
                    accessToken: accessToken, refreshToken: refreshToken, tokenType: "Bearer",
                    expiresAt: Date().addingTimeInterval(3600), earliestRefreshAt: nil,
                    scopes: AuthorizationRequest.scopes.split(separator: " ").map(String.init),
                    savedAt: Date()))
            c.selectedSubject = subject
            c.model = "gpt-test"
            try store.save(c)
        }
    }

    private static func json(_ object: Any) -> String {
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    private static func completed(_ output: [[String: Any]]) -> String {
        json(["type": "response.completed", "response": ["output": output]])
    }

    /// A model turn calling `centipede.<name>` with `args`.
    private static func callTurn(_ name: String, _ args: [String: Any], id: String = "call_1") -> MockResponse {
        .sse([completed([[
            "type": "function_call", "call_id": id, "namespace": "centipede",
            "name": name, "arguments": json(args),
        ]])], chunkSize: 7)
    }

    /// A model turn calling `centipede.choose` with one Coltrane album pick.
    private static func chooseTurn(_ title: String, _ action: String, reply: String,
                                   delayMs: Int = 0) -> MockResponse {
        .sse([completed([[
            "type": "function_call", "call_id": "call_choose", "namespace": "centipede", "name": "choose",
            "arguments": json(["picks": [["kind": "album", "title": title, "artist": "John Coltrane",
                                          "action": action]], "reply": reply]),
        ]])], chunkSize: 7, delayMs: delayMs)
    }

    /// A model turn that answers in words.
    private static func textTurn(_ text: String) -> MockResponse {
        let half = text.count / 2
        return .sse([
            json(["type": "response.output_text.delta", "delta": String(text.prefix(half))]),
            json(["type": "response.output_text.delta", "delta": String(text.dropFirst(half))]),
            completed([]),
        ], chunkSize: 7)
    }

    private var responses: [RecordedRequest] { mock.requests("/v1/responses") }

    private func roonCalls(_ prefix: String) async -> [String] {
        await fake.calls.filter { $0.hasPrefix(prefix) }
    }

    private func postRaw(_ path: String, _ body: [String: Any]) async throws -> RawResponse {
        try await rawHTTP(port: port, "POST", path,
                          headers: [("Authorization", "Bearer \(hubToken)"), ("Content-Type", "application/json")],
                          body: Data(Self.json(body).utf8))
    }

    // MARK: tests

    func test_queueAskRunsAtOnce() async throws {
        mock.on("POST", "/v1/responses", Self.chooseTurn("Crescent", "queue_next", reply: "Crescent, after this one."))

        let r = try await client.ask(AskRequest(text: askText))

        XCTAssertEqual(r.status, .done)
        XCTAssertEqual(r.message, "Crescent, after this one.")
        XCTAssertNil(r.pending)
        XCTAssertNil(r.error)
        XCTAssertEqual(r.actions, [AskAction(state: .ran, line: "Queue “Crescent” by John Coltrane after the current track",
                                             lead: "Queued after the current track", subject: "“Crescent” by John Coltrane",
                                             title: "Crescent", artist: "John Coltrane")])
        let plays = await roonCalls("searchAndPlay")
        XCTAssertEqual(plays, ["searchAndPlay Crescent z1 queue_next match=album/John Coltrane"])

        let reqs = responses
        XCTAssertEqual(reqs.count, 1, "one turn: the model chose straight away")
        let req = try XCTUnwrap(reqs.first)
        XCTAssertEqual(req.headers["authorization"], "Bearer \(accessToken)")
        XCTAssertEqual(req.json?["store"], .bool(false))
        XCTAssertEqual(req.json?["stream"], .bool(true))
        XCTAssertEqual(req.json?["model"], .string("gpt-test"))
        XCTAssertEqual(req.json?["tool_choice"], .string("required"))
        XCTAssertEqual(req.json?["parallel_tool_calls"], .bool(true))
        guard case .array(let tools)? = req.json?["tools"], case .array(let inner)? = tools.first?["tools"] else {
            return XCTFail("no namespaced tools")
        }
        let names = inner.compactMap { $0["name"]?.stringValue }
        XCTAssertEqual(names.last, "choose")
        XCTAssertFalse(names.contains("play"), "no tool that acts is offered")
    }

    func test_readThenChooseSendsToolOutput() async throws {
        mock.on("POST", "/v1/responses",
                Self.callTurn("search", ["query": "Crescent"]),
                Self.chooseTurn("Crescent", "queue_next", reply: "Crescent, next."))
        let r = try await client.ask(AskRequest(text: askText))
        XCTAssertEqual(r.status, .done)
        let reqs = responses
        XCTAssertEqual(reqs.count, 2)
        guard case .array(let input)? = reqs[1].json?["input"] else { return XCTFail("no input array") }
        let outputs = input.filter { $0["type"]?.stringValue == "function_call_output" }
        XCTAssertEqual(outputs.map { $0["call_id"]?.stringValue }, ["call_1"])
        XCTAssertFalse(outputs.first?["output"]?.stringValue?.contains("item_key") ?? true, "keys are trimmed")
    }

    func test_interruptNeedsConfirmationThenRuns() async throws {
        mock.on("POST", "/v1/responses", Self.chooseTurn("Crescent", "play_now", reply: "Crescent."))

        let r = try await client.ask(AskRequest(text: askText))
        XCTAssertEqual(r.status, .needsConfirmation)
        let pending = try XCTUnwrap(r.pending)
        XCTAssertEqual(pending.lines.count, 1)
        XCTAssertTrue(pending.canQueue)
        let before = await roonCalls("searchAndPlay")
        XCTAssertEqual(before, [], "an interrupt is held, not run")

        let done = try await client.askConfirm(AskConfirmRequest(id: pending.id, choice: .run))
        XCTAssertEqual(done.status, .done)
        XCTAssertEqual(done.actions.map(\.state), [.ran])
        let after = await roonCalls("searchAndPlay")
        XCTAssertEqual(after, ["searchAndPlay Crescent z1 play_now match=album/John Coltrane"])
        XCTAssertEqual(responses.count, 1, "running a plan asks the model nothing")
    }

    func test_planLimitStops() async throws {
        mock.on("POST", "/v1/responses", .json(
            status: 429, .object(["error": .object(["code": .string("subscription_sharing_usage_limit_exceeded")])])))

        let r = try await client.ask(AskRequest(text: askText))
        XCTAssertEqual(r.status, .failed)
        XCTAssertEqual(r.error, .planLimit)
        XCTAssertEqual(responses.count, 1, "no retry")
        let plays = await roonCalls("searchAndPlay")
        XCTAssertEqual(plays, [])
    }

    func test_failedStreamEvent() async throws {
        mock.on("POST", "/v1/responses", .sse([
            Self.json(["type": "response.output_text.delta", "delta": "Work"]),
            Self.json(["type": "response.failed", "response": ["error": ["code": "server_error", "message": "m"]]]),
        ], chunkSize: 7))
        let failed = try await client.ask(AskRequest(text: askText))
        XCTAssertEqual(failed.status, .failed)
        XCTAssertEqual(failed.error, .model)

        mock.on("POST", "/v1/responses", .sse([
            Self.json(["type": "response.output_text.delta", "delta": "Work"]),
        ], chunkSize: 7, terminate: false))
        let dropped = try await client.ask(AskRequest(text: askText))
        XCTAssertEqual(dropped.status, .failed)
        XCTAssertEqual(dropped.error, .network)
        XCTAssertEqual(responses.count, 2)
    }

    func test_admission401() async throws {
        mock.on("POST", "/v1/responses", .json(status: 401, .object(["detail": .string("Unauthorized")])))

        let r = try await client.ask(AskRequest(text: askText))
        XCTAssertEqual(r.status, .failed)
        XCTAssertEqual(r.error, .planUnavailable)
        XCTAssertEqual(responses.count, 1)

        // Not signed out: the account and its tokens are still there.
        let saved = try ChatGPTCredentialStore(configDir: dir).load()
        XCTAssertEqual(saved.selectedSubject, subject)
        let tokens = try XCTUnwrap(saved.accounts[subject]?.tokens)
        XCTAssertEqual(tokens.accessToken, accessToken)
        XCTAssertEqual(tokens.refreshToken, refreshToken)
        let health = try await client.health()
        XCTAssertEqual(health.ask?.signedIn, true)
    }

    func test_responseCarriesNoSecrets() async throws {
        mock.on("POST", "/v1/responses", Self.chooseTurn("Crescent", "play_now", reply: "Crescent."))

        var bodies: [(String, Data)] = []
        let held = try await postRaw("/v1/ask", ["text": askText])
        XCTAssertEqual(held.status, 200)
        bodies.append(("ask needs_confirmation", held.body))
        let pending = try XCTUnwrap(try JSONDecoder().decode(AskResult.self, from: held.body).pending)

        let ran = try await postRaw("/v1/ask/confirm", ["id": pending.id, "choice": "run"])
        XCTAssertEqual(ran.status, 200)
        bodies.append(("confirm done", ran.body))

        let gone = try await postRaw("/v1/ask/confirm", ["id": pending.id, "choice": "run"])
        XCTAssertEqual(gone.status, 404)
        bodies.append(("confirm 404", gone.body))

        // Every failure the model side can produce: plan limit, a failed
        // stream (model), a dropped stream (network), admission 401
        // (plan_unavailable).
        let failures: [(String, AskErrorCode, MockResponse)] = [
            ("plan_limit", .planLimit, .json(
                status: 429, .object(["error": .object(["code": .string("subscription_sharing_usage_limit_exceeded")])]))),
            ("model", .model, .sse([
                Self.json(["type": "response.output_text.delta", "delta": "Work"]),
                Self.json(["type": "response.failed", "response": ["error": ["code": "server_error", "message": "m"]]]),
            ], chunkSize: 7)),
            ("network", .network, .sse([
                Self.json(["type": "response.output_text.delta", "delta": "Work"]),
            ], chunkSize: 7, terminate: false)),
            ("plan_unavailable", .planUnavailable, .json(status: 401, .object(["detail": .string("Unauthorized")]))),
        ]
        for (name, code, response) in failures {
            mock.on("POST", "/v1/responses", response)
            let failed = try await postRaw("/v1/ask", ["text": askText])
            XCTAssertEqual(failed.status, 200, name)
            XCTAssertEqual(try JSONDecoder().decode(AskResult.self, from: failed.body).error, code, name)
            bodies.append(("ask failed \(name)", failed.body))
        }

        let health = try await rawHTTP(port: port, "GET", "/v1/health",
                                       headers: [("Authorization", "Bearer \(hubToken)")])
        XCTAssertEqual(health.status, 200)
        let healthJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: health.body) as? [String: Any])
        XCTAssertEqual((healthJSON["ask"] as? [String: Any])?["signed_in"] as? Bool, true)
        bodies.append(("health", health.body))

        let secrets = [accessToken, refreshToken, email, askText, hubToken, idToken, subject]
        for (name, body) in bodies {
            let raw = String(decoding: body, as: UTF8.self)
            for secret in secrets {
                XCTAssertFalse(raw.contains(secret), "\(name) body carries a secret or the ask text: \(raw)")
            }
        }
        // The hub never sends its own bearer token to OpenAI (headers or
        // body), nor the user's access token, ID token or refresh token in a body.
        let reqs = responses
        XCTAssertEqual(reqs.count, 1 + failures.count)
        for req in reqs {
            for (header, value) in req.headers {
                XCTAssertFalse(value.contains(hubToken), "hub token in request header \(header)")
            }
            let body = String(decoding: req.body, as: UTF8.self)
            for secret in [accessToken, refreshToken, idToken, hubToken] {
                XCTAssertFalse(body.contains(secret), "a token in a request body to OpenAI")
            }
        }
    }

    /// Review Focus 1: the caller going away (a closed popover) doesn't
    /// stop the ask; its result is still published. Driven in-process, as
    /// the popover calls the hub: over HTTP the server never cancels the
    /// handler, so cancelling the client there proves nothing.
    func test_closingPopoverKeepsAsk() async throws {
        mock.on("POST", "/v1/responses",
                .sse([Self.completed([[
                    "type": "function_call", "call_id": "call_1", "namespace": "centipede",
                    "name": "search", "arguments": Self.json(["query": "Crescent"]),
                ]])], chunkSize: 7, delayMs: 20),
                Self.chooseTurn("Crescent", "queue_next", reply: "Queued Crescent."))

        let activity = service.activity()
        let hub = hub!
        let text = askText
        let caller = Task { try await hub.ask(AskRequest(text: text)) }
        let mock = mock!
        await eventually { mock.requests("/v1/responses").count >= 1 }
        caller.cancel()
        // Cancelling doesn't reach the ask: the caller still gets its result.
        let returned = try await caller.value

        let finished = await firstMatch(activity, timeout: .seconds(10)) {
            if case .finished = $0 { return true } else { return false }
        }
        guard case .finished(let r, _)? = finished else { return XCTFail("the ask never finished") }
        XCTAssertEqual(r.status, .done)
        XCTAssertEqual(r.message, "Queued Crescent.")
        XCTAssertEqual(returned, r, "the cancelled caller still gets the ask's result")
        XCTAssertEqual(responses.count, 2, "the model's second turn still happened")
        let plays = await roonCalls("searchAndPlay")
        XCTAssertEqual(plays, ["searchAndPlay Crescent z1 queue_next match=album/John Coltrane"])
    }

    /// Review Focus 4: a new ask replaces a pending plan; confirming the old
    /// one says it expired instead of running it.
    func test_confirmOfReplacedPlanShowsExpired() async throws {
        mock.on("POST", "/v1/responses",
                Self.chooseTurn("Crescent", "play_now", reply: "Crescent."),
                Self.textTurn("Nothing to do."))

        let first = try await client.ask(AskRequest(text: askText))
        let old = try XCTUnwrap(first.pending)
        let second = try await client.ask(AskRequest(text: "what is playing"))
        XCTAssertEqual(second.status, .done)
        XCTAssertNil(second.pending)

        do {
            _ = try await client.askConfirm(AskConfirmRequest(id: old.id, choice: .run))
            XCTFail("expected the plan to be gone")
        } catch let HubClientError.hub(e) {
            XCTAssertEqual(e, HubError.planGone)
        }
        let plays = await roonCalls("searchAndPlay")
        XCTAssertEqual(plays, [], "the replaced plan never ran")
    }

    /// With no handler installed the hub answers `not_signed_in` before it
    /// looks at the zone (Task 5 ruling), so an unknown zone isn't a 404.
    func test_noHandlerIsNotSignedInBeforeZone() async throws {
        await hub.setAskHandler(nil)
        let r = try await client.ask(AskRequest(text: askText, zone: "no-such-zone"))
        XCTAssertEqual(r, .failed(.notSignedIn))
        XCTAssertEqual(responses.count, 0)
    }
}
