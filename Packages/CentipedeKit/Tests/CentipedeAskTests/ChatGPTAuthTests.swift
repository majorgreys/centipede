import XCTest
import CentipedeCore
import OpenAIResponses
import OpenAIMock
@testable import CentipedeAsk

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var t: Date
    init(_ t: Date) { self.t = t }
    var now: Date { lock.lock(); defer { lock.unlock() }; return t }
    func advance(_ s: TimeInterval) { lock.lock(); t = t.addingTimeInterval(s); lock.unlock() }
}

private struct FailingHTTP: HTTPSending {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { throw ChatGPTError.network }
}

private struct SlowHTTP: HTTPSending {
    let inner: any HTTPSending
    let delay: Duration
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await Task.sleep(for: delay)
        return try await inner.send(request)
    }
}

/// Holds every request until released, in arrival order; `openAll` lets the
/// held ones and all later ones through.
private final class GatedHTTP: HTTPSending, @unchecked Sendable {
    private let inner: any HTTPSending
    private let lock = NSLock()
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var open = false
    init(inner: any HTTPSending) { self.inner = inner }

    var pending: Int { lock.lock(); defer { lock.unlock() }; return waiting.count }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            lock.lock()
            if open { lock.unlock(); c.resume(); return }
            waiting.append(c)
            lock.unlock()
        }
        return try await inner.send(request)
    }

    func releaseFirst() {
        lock.lock(); let c = waiting.isEmpty ? nil : waiting.removeFirst(); lock.unlock()
        c?.resume()
    }

    func releaseLast() {
        lock.lock(); let c = waiting.popLast(); lock.unlock()
        c?.resume()
    }

    func openAll() {
        lock.lock(); open = true; let all = waiting; waiting = []; lock.unlock()
        all.forEach { $0.resume() }
    }

    func waitForPending(_ n: Int) async {
        while pending < n { try? await Task.sleep(for: .milliseconds(2)) }
    }
}

/// Calls `onRevoke` with each revoked refresh token before forwarding it.
private struct RevokeHookHTTP: HTTPSending {
    let inner: any HTTPSending
    let onRevoke: @Sendable (String) -> Void
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if request.url?.path.hasSuffix("/revoke") == true, let body = request.httpBody,
           let token = String(decoding: body, as: UTF8.self).split(separator: "&")
               .first(where: { $0.hasPrefix("token=") })?.dropFirst("token=".count) {
            onRevoke(String(token))
        }
        return try await inner.send(request)
    }
}

final class ChatGPTAuthTests: XCTestCase {
    private var servers: [OpenAIMockServer] = []
    private var dirs: [URL] = []
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let tokenPath = "/api/accounts/oauth/token"

    override func tearDown() async throws {
        for s in servers { await s.stop() }
        servers = []
        for d in dirs { try? FileManager.default.removeItem(at: d) }
        dirs = []
    }

    private func startServer() async throws -> OpenAIMockServer {
        let s = try await OpenAIMockServer.start()
        servers.append(s)
        return s
    }

    private func makeStore() -> ChatGPTCredentialStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("auth-\(UUID().uuidString)")
        dirs.append(dir)
        return ChatGPTCredentialStore(configDir: dir)
    }

    private func seed(_ store: ChatGPTCredentialStore, expiresIn: TimeInterval, earliest: TimeInterval? = nil,
                      scopes: [String]? = nil) throws {
        try store.withLock {
            var c = try store.load()
            c.accounts["user-1"] = ChatGPTAccount(
                subject: "user-1", issuer: "https://auth.openai.com", clientId: "oaiapp_test", email: "a@b.c",
                idToken: "old.id.token",
                tokens: ChatGPTTokens(
                    accessToken: "at_old", refreshToken: "rt_old", tokenType: "Bearer",
                    expiresAt: start.addingTimeInterval(expiresIn),
                    earliestRefreshAt: earliest.map { start.addingTimeInterval($0) },
                    scopes: scopes ?? AuthorizationRequest.scopes.split(separator: " ").map(String.init),
                    savedAt: start))
            c.selectedSubject = "user-1"
            try store.save(c)
        }
    }

    private func makeAuth(_ server: OpenAIMockServer, _ store: ChatGPTCredentialStore, clock: Clock,
                          http: (any HTTPSending)? = nil) -> ChatGPTAuth {
        ChatGPTAuth(store: store, endpoints: .local(server.baseURL), http: http ?? URLSessionHTTP(),
                    now: { clock.now }, revocationBackoff: .milliseconds(5))
    }

    private func rotated(expiresIn: Int = 3600) -> MockResponse {
        .json(status: 200, MockFixtures.tokenResponse(accessToken: "at_new", refreshToken: "rt_new",
                                                      idToken: nil, expiresIn: expiresIn))
    }

    private func assertThrows(_ expected: ChatGPTError, file: StaticString = #filePath, line: UInt = #line,
                              _ body: () async throws -> Void) async {
        do { try await body(); XCTFail("expected \(expected)", file: file, line: line) }
        catch { XCTAssertEqual(error as? ChatGPTError, expected, file: file, line: line) }
    }

    func testFreshTokenReturnedWithoutRequest() async throws {
        let server = try await startServer()
        let store = makeStore()
        try seed(store, expiresIn: 3600)
        let auth = makeAuth(server, store, clock: Clock(start))
        let token = try await auth.accessToken()
        XCTAssertEqual(token, "at_old")
        XCTAssertEqual(server.requests(tokenPath).count, 0)
    }

    func testRefreshNearExpiryOmitsScopeAndRotatesAll() async throws {
        let server = try await startServer()
        server.on("POST", tokenPath, rotated())
        let store = makeStore()
        try seed(store, expiresIn: 100)
        let clock = Clock(start)
        let auth = makeAuth(server, store, clock: clock)
        let token = try await auth.accessToken()
        XCTAssertEqual(token, "at_new")

        let calls = server.requests(tokenPath)
        XCTAssertEqual(calls.count, 1)
        let f = calls[0].form
        XCTAssertEqual(Set(f.keys), ["client_id", "grant_type", "refresh_token", "resource"])
        XCTAssertEqual(f["grant_type"], "refresh_token")
        XCTAssertEqual(f["client_id"], "oaiapp_test")
        XCTAssertEqual(f["refresh_token"], "rt_old")
        XCTAssertEqual(f["resource"], server.baseURL.appendingPathComponent("v1").absoluteString)

        let saved = try store.load().accounts["user-1"]?.tokens
        XCTAssertEqual(saved?.accessToken, "at_new")
        XCTAssertEqual(saved?.refreshToken, "rt_new")
        XCTAssertEqual(saved?.expiresAt, start.addingTimeInterval(3600))
        XCTAssertEqual(saved?.savedAt, start)
        XCTAssertNil(saved?.earliestRefreshAt)
        let again = try await auth.accessToken()
        XCTAssertEqual(again, "at_new")
        XCTAssertEqual(server.requests(tokenPath).count, 1)
    }

    func testEarliestRefreshAtDefersRefresh() async throws {
        let server = try await startServer()
        server.on("POST", tokenPath, rotated())
        let store = makeStore()
        try seed(store, expiresIn: 200, earliest: 100)
        let clock = Clock(start)
        let auth = makeAuth(server, store, clock: clock)
        let before = try await auth.accessToken()
        XCTAssertEqual(before, "at_old")
        XCTAssertEqual(server.requests(tokenPath).count, 0)
        clock.advance(100)
        let after = try await auth.accessToken()
        XCTAssertEqual(after, "at_new")
        XCTAssertEqual(server.requests(tokenPath).count, 1)
    }

    func testConcurrentCallsRefreshOnce() async throws {
        let server = try await startServer()
        server.on("POST", tokenPath, rotated())
        let store = makeStore()
        try seed(store, expiresIn: 100)
        let auth = makeAuth(server, store, clock: Clock(start))
        let tokens = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<5 { group.addTask { try await auth.accessToken() } }
            var out: [String] = []
            for try await t in group { out.append(t) }
            return out
        }
        XCTAssertEqual(tokens, Array(repeating: "at_new", count: 5))
        XCTAssertEqual(server.requests(tokenPath).count, 1)
    }

    func testConcurrentRefreshAcrossStoresRefreshesOnce() async throws {
        let server = try await startServer()
        server.on("POST", tokenPath, rotated())
        let dirStore = makeStore()
        try seed(dirStore, expiresIn: 100)
        let clock = Clock(start)
        let slow = SlowHTTP(inner: URLSessionHTTP(), delay: .milliseconds(300))
        let a = makeAuth(server, dirStore, clock: clock, http: slow)
        let b = makeAuth(server, ChatGPTCredentialStore(configDir: dirStore.configDir), clock: clock, http: slow)
        async let ta = a.accessToken()
        async let tb = b.accessToken()
        let (ra, rb) = try await (ta, tb)
        XCTAssertEqual(ra, "at_new")
        XCTAssertEqual(rb, "at_new")
        XCTAssertEqual(server.requests(tokenPath).count, 1)
    }

    /// Runs `body` in an unstructured task and fails (without awaiting it) if it takes longer than `seconds`.
    private func withWatchdog(_ seconds: Double, _ body: @escaping @Sendable () async throws -> Void) async {
        let done = expectation(description: "body finished")
        let task = Task {
            do { try await body() } catch { XCTFail("body threw \(error)") }
            done.fulfill()
        }
        let result = await XCTWaiter().fulfillment(of: [done], timeout: seconds)
        if result != .completed { task.cancel(); XCTFail("deadlocked") }
    }

    func testSetModelDuringRefreshDoesNotDeadlock() async throws {
        let server = try await startServer()
        server.on("POST", tokenPath, rotated())
        let store = makeStore()
        try seed(store, expiresIn: 100)
        let auth = makeAuth(server, store, clock: Clock(start),
                            http: SlowHTTP(inner: URLSessionHTTP(), delay: .milliseconds(300)))
        await withWatchdog(5) {
            async let token = auth.accessToken()
            try await Task.sleep(for: .milliseconds(100))
            try await auth.setModel("gpt-x")
            let t = try await token
            XCTAssertEqual(t, "at_new")
        }
        XCTAssertEqual(try store.load().model, "gpt-x")
        XCTAssertEqual(try store.load().accounts["user-1"]?.tokens?.accessToken, "at_new")
    }

    func testCancelledSignOutStillClearsTokens() async throws {
        let server = try await startServer()
        let store = makeStore()
        try seed(store, expiresIn: 3600)
        let holder = ChatGPTCredentialStore(configDir: store.configDir)
        let held = Task { try await holder.withAsyncLock { try await Task.sleep(for: .milliseconds(400)) } }
        try await Task.sleep(for: .milliseconds(50))
        let auth = makeAuth(server, store, clock: Clock(start))
        let signOut = Task { await auth.signOut() }
        try await Task.sleep(for: .milliseconds(100))
        signOut.cancel()
        _ = await signOut.value
        try await held.value
        XCTAssertEqual(try store.load().selectedSubject, "user-1")
        XCTAssertNil(try store.load().accounts["user-1"]?.tokens)
    }

    func testAccessTokenDuringSignOutIsRefused() async throws {
        let server = try await startServer()
        server.on("POST", tokenPath, rotated())
        let store = makeStore()
        try seed(store, expiresIn: 100)
        let auth = makeAuth(server, store, clock: Clock(start),
                            http: SlowHTTP(inner: URLSessionHTTP(), delay: .milliseconds(300)))
        async let out = auth.signOut()
        try await Task.sleep(for: .milliseconds(100))
        await assertThrows(.notSignedIn) { _ = try await auth.accessToken() }
        _ = await out
        XCTAssertEqual(server.requests(tokenPath).count, 0)
        XCTAssertNil(try store.load().accounts["user-1"]?.tokens)
    }

    func testRefreshCancelledBySignOutReportsNotSignedIn() async throws {
        let server = try await startServer()
        server.on("POST", tokenPath, rotated())
        let store = makeStore()
        try seed(store, expiresIn: 100)
        let auth = makeAuth(server, store, clock: Clock(start),
                            http: SlowHTTP(inner: URLSessionHTTP(), delay: .milliseconds(500)))
        async let result: Result<String, Error> = {
            do { return .success(try await auth.accessToken()) } catch { return .failure(error) }
        }()
        try await Task.sleep(for: .milliseconds(100))
        _ = await auth.signOut()
        switch await result {
        case .failure(let e): XCTAssertEqual(e as? ChatGPTError, .notSignedIn)
        case .success: XCTFail("expected failure")
        }
    }

    func testTerminalRefreshErrorClearsTokensKeepsRegistration() async throws {
        let codes = ["invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
                     "refresh_token_invalidated", "refresh_token_reused"]
        for (i, code) in codes.enumerated() {
            let server = try await startServer()
            // Alternate the two error shapes.
            let body: JSONValue = i % 2 == 0 ? .object(["error": .string(code)])
                : .object(["error": .object(["code": .string(code)])])
            server.on("POST", tokenPath, .json(status: 400, body))
            let store = makeStore()
            try seed(store, expiresIn: 100)
            let auth = makeAuth(server, store, clock: Clock(start))
            await assertThrows(.refreshTerminal(code)) { _ = try await auth.accessToken() }
            let creds = try store.load()
            let account = creds.accounts["user-1"]
            XCTAssertNil(account?.tokens, code)
            XCTAssertNil(account?.idToken, code)
            XCTAssertEqual(account?.clientId, "oaiapp_test")
            XCTAssertEqual(creds.selectedSubject, "user-1")
            await assertThrows(.notSignedIn) { _ = try await auth.accessToken() }
        }
    }

    func testTransientErrorsKeepTokens() async throws {
        let server = try await startServer()
        server.on("POST", tokenPath, .json(status: 503, .object(["error": .string("unavailable")])))
        let store = makeStore()
        try seed(store, expiresIn: 100)
        let clock = Clock(start)
        await assertThrows(.server(503)) { _ = try await makeAuth(server, store, clock: clock).accessToken() }
        XCTAssertEqual(try store.load().accounts["user-1"]?.tokens?.refreshToken, "rt_old")
        await assertThrows(.network) {
            _ = try await makeAuth(server, store, clock: clock, http: FailingHTTP()).accessToken()
        }
        XCTAssertEqual(try store.load().accounts["user-1"]?.tokens?.refreshToken, "rt_old")
    }

    func testInvalidClientKeepsTokens() async throws {
        let server = try await startServer()
        server.on("POST", tokenPath, .json(status: 401, .object(["error": .string("invalid_client")])))
        let store = makeStore()
        try seed(store, expiresIn: 100)
        let auth = makeAuth(server, store, clock: Clock(start))
        await assertThrows(.invalidClient) { _ = try await auth.accessToken() }
        XCTAssertEqual(try store.load().accounts["user-1"]?.tokens?.refreshToken, "rt_old")
    }

    func testPlanUsageDisabled() async throws {
        let server = try await startServer()
        let store = makeStore()
        try seed(store, expiresIn: 3600, scopes: ["openid", "offline_access"])
        let auth = makeAuth(server, store, clock: Clock(start))
        await assertThrows(.planUsageDisabled) { _ = try await auth.accessToken() }
        XCTAssertEqual(server.requests(tokenPath).count, 0)
    }

    func testNotSignedInAndStatus() async throws {
        let server = try await startServer()
        let store = makeStore()
        let auth = makeAuth(server, store, clock: Clock(start))
        await assertThrows(.notSignedIn) { _ = try await auth.accessToken() }
        let out = await auth.status()
        XCTAssertEqual(out, .signedOut)
        try seed(store, expiresIn: 3600)
        try await auth.setModel("gpt-x")
        let signedIn = await auth.status()
        XCTAssertEqual(signedIn, .signedIn(email: "a@b.c", plan: nil, planUsageEnabled: true, model: "gpt-x"))
        XCTAssertEqual(try store.load().model, "gpt-x")
    }

    private func scriptRevocation(_ server: OpenAIMockServer, _ responses: MockResponse...) {
        server.on("GET", "/.well-known/openid-configuration",
                  .json(status: 200, MockFixtures.openIDConfiguration(base: server.baseURL)))
        let path = "/api/accounts/oauth/revoke"
        switch responses.count {
        case 1: server.on("POST", path, responses[0])
        default: server.on("POST", path, responses[0], responses[1])
        }
    }

    func testSignOutRevokes() async throws {
        let server = try await startServer()
        scriptRevocation(server, .text(status: 200, ""))
        let store = makeStore()
        try seed(store, expiresIn: 3600)
        let hostId = try store.load().hostId
        let auth = makeAuth(server, store, clock: Clock(start))
        let result = await auth.signOut()
        XCTAssertEqual(result, .revoked)
        let calls = server.requests("/api/accounts/oauth/revoke")
        XCTAssertEqual(calls.count, 1)
        let f = calls[0].form
        XCTAssertEqual(Set(f.keys), ["client_id", "token", "token_type_hint"])
        XCTAssertEqual(f["token"], "rt_old")
        XCTAssertEqual(f["token_type_hint"], "refresh_token")
        XCTAssertEqual(f["client_id"], "oaiapp_test")
        let creds = try store.load()
        XCTAssertEqual(creds.selectedSubject, "user-1", "sign-out keeps the account record for a later sign-in")
        XCTAssertEqual(creds.hostId, hostId)
        XCTAssertNil(creds.accounts["user-1"]?.tokens)
        XCTAssertNil(creds.accounts["user-1"]?.idToken)
        XCTAssertEqual(creds.accounts["user-1"]?.clientId, "oaiapp_test")
        let status = await auth.status()
        XCTAssertEqual(status, .signedOut)
        let saved = await auth.savedSubject()
        XCTAssertEqual(saved, "user-1")
    }

    func testSignOutRetriesThenLocalOnly() async throws {
        let server = try await startServer()
        scriptRevocation(server, .json(status: 503, .object([:])))
        let store = makeStore()
        try seed(store, expiresIn: 3600)
        let auth = makeAuth(server, store, clock: Clock(start))
        let result = await auth.signOut()
        XCTAssertEqual(result, .localOnly)
        XCTAssertEqual(server.requests("/api/accounts/oauth/revoke").count, 3)
        XCTAssertNil(try store.load().accounts["user-1"]?.tokens)
        XCTAssertEqual(try store.load().selectedSubject, "user-1")
    }

    func testSignOutWithoutNetworkClearsLocally() async throws {
        let server = try await startServer()
        let store = makeStore()
        try seed(store, expiresIn: 3600)
        let auth = makeAuth(server, store, clock: Clock(start), http: FailingHTTP())
        let result = await auth.signOut()
        XCTAssertEqual(result, .localOnly)
        XCTAssertNil(try store.load().accounts["user-1"]?.tokens)
        XCTAssertEqual(try store.load().selectedSubject, "user-1")
    }

    func testStatusAndSavedSubjectNeverCreateTheFile() async throws {
        let server = try await startServer()
        let store = makeStore()
        let auth = makeAuth(server, store, clock: Clock(start))
        let status = await auth.status()
        XCTAssertEqual(status, .signedOut)
        let saved = await auth.savedSubject()
        XCTAssertNil(saved)
        await assertThrows(.notSignedIn) { _ = try await auth.accessToken() }
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    func testSavedSubjectSurvivesTerminalRefresh() async throws {
        let server = try await startServer()
        server.on("POST", tokenPath, .json(status: 400, .object(["error": .string("invalid_grant")])))
        let store = makeStore()
        try seed(store, expiresIn: 100)
        let auth = makeAuth(server, store, clock: Clock(start))
        await assertThrows(.refreshTerminal("invalid_grant")) { _ = try await auth.accessToken() }
        let status = await auth.status()
        XCTAssertEqual(status, .signedOut)
        let saved = await auth.savedSubject()
        XCTAssertEqual(saved, "user-1")
    }

    func testOverlappingSignOutsKeepRefusingTokensUntilTheLastEnds() async throws {
        let server = try await startServer()
        scriptRevocation(server, .text(status: 200, ""))
        let store = makeStore()
        try seed(store, expiresIn: 3600)
        let gate = GatedHTTP(inner: URLSessionHTTP())
        let auth = makeAuth(server, store, clock: Clock(start), http: gate)
        let first = Task { await auth.signOut() }
        await gate.waitForPending(1)
        let second = Task { await auth.signOut() }
        await gate.waitForPending(2)
        // Let the first sign-out finish (discovery, then revocation).
        gate.releaseFirst()
        await gate.waitForPending(2)
        gate.releaseLast()
        _ = await first.value
        // Tokens appear again (say another process signed in) while the second is still running.
        try seed(store, expiresIn: 3600)
        await assertThrows(.notSignedIn) { _ = try await auth.accessToken() }
        gate.openAll()
        _ = await second.value
        let token = try? await auth.accessToken()
        XCTAssertNil(token)
    }

    func testSignOutAlsoRevokesATokenRotatedMeanwhile() async throws {
        let server = try await startServer()
        scriptRevocation(server, .text(status: 200, ""))
        let store = makeStore()
        try seed(store, expiresIn: 3600)
        let start = self.start
        let hook = RevokeHookHTTP(inner: URLSessionHTTP()) { token in
            guard token == "rt_old", var c = try? store.load(), var a = c.accounts["user-1"] else { return }
            // Another process refreshed while the old token was being revoked.
            a.tokens = ChatGPTTokens(accessToken: "at_new", refreshToken: "rt_new", tokenType: "Bearer",
                                     expiresAt: start.addingTimeInterval(3600), scopes: a.tokens!.scopes, savedAt: start)
            c.accounts["user-1"] = a
            try? store.save(c)
        }
        let auth = makeAuth(server, store, clock: Clock(start), http: hook)
        let result = await auth.signOut()
        XCTAssertEqual(result, .revoked)
        XCTAssertEqual(server.requests("/api/accounts/oauth/revoke").map { $0.form["token"] }, ["rt_old", "rt_new"])
        XCTAssertNil(try store.load().accounts["user-1"]?.tokens)
    }

    func testSignOutSkipsAForeignRevocationEndpoint() async throws {
        let server = try await startServer()
        var config = MockFixtures.openIDConfiguration(base: server.baseURL)
        if case .object(var o) = config { o["revocation_endpoint"] = .string("http://example.invalid/revoke"); config = .object(o) }
        server.on("GET", "/.well-known/openid-configuration", .json(status: 200, config))
        let store = makeStore()
        try seed(store, expiresIn: 3600)
        let sent = Clock(start)  // counts revocation attempts anywhere
        let hook = RevokeHookHTTP(inner: URLSessionHTTP()) { _ in sent.advance(1) }
        let auth = makeAuth(server, store, clock: Clock(start), http: hook)
        let result = await auth.signOut()
        XCTAssertEqual(result, .localOnly)
        XCTAssertEqual(sent.now, start, "the refresh token must not go to a foreign host")
        XCTAssertEqual(server.requests("/.well-known/openid-configuration").count, 1)
        XCTAssertNil(try store.load().accounts["user-1"]?.tokens)
    }

    func testRevocationEndpointMustMatchTheIssuer() {
        let issuer = ChatGPTEndpoints.production.issuer
        func ok(_ s: String) -> Bool { ChatGPTAuth.isTrustedRevocationEndpoint(URL(string: s)!, issuer: issuer) }
        XCTAssertTrue(ok("https://auth.openai.com/oauth/revoke"))
        XCTAssertFalse(ok("http://auth.openai.com/oauth/revoke"))
        XCTAssertFalse(ok("https://evil.example/oauth/revoke"))
        XCTAssertFalse(ok("https://auth.openai.com.evil.example/revoke"))
        XCTAssertFalse(ok("https://auth.openai.com:8443/revoke"))
        let local = URL(string: "http://127.0.0.1:5555")!
        XCTAssertTrue(ChatGPTAuth.isTrustedRevocationEndpoint(URL(string: "http://127.0.0.1:5555/revoke")!, issuer: local))
        XCTAssertFalse(ChatGPTAuth.isTrustedRevocationEndpoint(URL(string: "http://127.0.0.1:6666/revoke")!, issuer: local))
        XCTAssertFalse(ChatGPTAuth.isTrustedRevocationEndpoint(URL(string: "http://example.com:5555/revoke")!,
                                                               issuer: URL(string: "http://example.com:5555")!))
    }
}
