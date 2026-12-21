import XCTest
import OpenAIResponses
import OpenAIMock
@testable import CentipedeAsk

final class ChatGPTSignInTests: XCTestCase {
    private static let pair = MockFixtures.rsaKeyPair()
    private var servers: [OpenAIMockServer] = []
    private var dirs: [URL] = []

    override func tearDown() async throws {
        for s in servers { await s.stop() }
        servers = []
        for d in dirs { try? FileManager.default.removeItem(at: d) }
        dirs = []
    }

    private func startServer() async throws -> OpenAIMockServer {
        let s = try await OpenAIMockServer.start()
        s.on("GET", "/.well-known/jwks.json",
             .json(status: 200, .object(["keys": .array([.object(Self.pair.jwk.mapValues { .string($0) })])])))
        servers.append(s)
        return s
    }

    private func makeStore() -> ChatGPTCredentialStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("signin-\(UUID().uuidString)")
        dirs.append(dir)
        return ChatGPTCredentialStore(configDir: dir)
    }

    private func idToken(_ server: OpenAIMockServer, aud: String, nonce: String, sub: String = "user-1") -> String {
        MockFixtures.idToken(signedWith: Self.pair.privateKey, kid: "test-key", claims: [
            "iss": .string(server.baseURL.absoluteString), "aud": .string(aud), "sub": .string(sub),
            "email": .string("a@b.c"), "nonce": .string(nonce),
            "exp": .number(Date().timeIntervalSince1970 + 3600),
        ])
    }

    private func authQuery(_ url: URL) -> [String: String] {
        var out: [String: String] = [:]
        for i in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] { out[i.name] = i.value }
        return out
    }

    /// GETs `redirect` with `query` (and optional path) on 127.0.0.1.
    private func hit(_ redirect: String, path: String? = nil, _ query: [String: String]) async {
        var c = URLComponents(string: redirect)!
        if let path { c.path = path }
        c.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        _ = try? await URLSession.shared.data(from: c.url!)
    }

    private func makeSignIn(_ server: OpenAIMockServer, store: ChatGPTCredentialStore, timeout: Duration = .seconds(2),
                            open: @escaping @Sendable (URL) async -> Void) -> ChatGPTSignIn {
        let http = URLSessionHTTP()
        return ChatGPTSignIn(store: store, endpoints: .local(server.baseURL), http: http,
                             validator: IDTokenValidator(endpoints: .local(server.baseURL), http: http),
                             openURL: open, timeout: timeout)
    }

    private func assertThrows(_ expected: ChatGPTError, file: StaticString = #filePath, line: UInt = #line,
                              _ body: () async throws -> Void) async {
        do { try await body(); XCTFail("expected \(expected)", file: file, line: line) }
        catch { XCTAssertEqual(error as? ChatGPTError, expected, file: file, line: line) }
    }

    private func tokenCalls(_ s: OpenAIMockServer) -> [RecordedRequest] { s.requests("/api/accounts/oauth/token") }

    private func scriptToken(_ server: OpenAIMockServer, aud: String, nonce: String, sub: String = "user-1",
                             scope: String? = nil) {
        let id = idToken(server, aud: aud, nonce: nonce, sub: sub)
        let reply = scope.map { MockFixtures.tokenResponse(idToken: id, scope: $0) } ?? MockFixtures.tokenResponse(idToken: id)
        server.on("POST", "/api/accounts/oauth/token", .json(status: 200, reply))
    }

    /// A saved account; `session` adds a live token set (signed in), without
    /// it the account is signed out but keeps its registration.
    private func seedAccount(_ store: ChatGPTCredentialStore, server: OpenAIMockServer, sub: String = "user-1",
                             clientId: String = "oaiapp_test", session: Bool = true) throws {
        try store.withLock {
            var c = try store.load()
            let tokens = ChatGPTTokens(accessToken: "at_old", refreshToken: "rt_old", tokenType: "Bearer",
                                       expiresAt: Date().addingTimeInterval(3600), scopes: ["openid"], savedAt: Date())
            c.accounts[sub] = ChatGPTAccount(subject: sub, issuer: server.baseURL.absoluteString, clientId: clientId,
                                             email: "a@b.c", idToken: "old.id.token", tokens: session ? tokens : nil)
            c.selectedSubject = sub
            try store.save(c)
        }
    }

    func testNewRegistrationHappyPath() async throws {
        let server = try await startServer()
        let store = makeStore()
        let signIn = makeSignIn(server, store: store) { url in
            let q = self.authQuery(url)
            XCTAssertEqual(q["client_id"], "dynamic_agent_client")
            XCTAssertEqual(q["agent_name_hint"], "Centipede")
            self.scriptToken(server, aud: "oaiapp_test", nonce: q["nonce"]!)
            await self.hit(q["redirect_uri"]!, ["code": "code-1", "state": q["state"]!, "client_id": "oaiapp_test"])
        }
        let account = try await signIn.signIn()
        XCTAssertEqual(account.subject, "user-1")
        XCTAssertEqual(account.clientId, "oaiapp_test")
        XCTAssertEqual(account.email, "a@b.c")
        XCTAssertTrue(account.planUsageEnabled)
        XCTAssertEqual(account.tokens?.accessToken, "at_test")
        XCTAssertEqual(account.tokens?.refreshToken, "rt_test")

        let calls = tokenCalls(server)
        XCTAssertEqual(calls.count, 1)
        let f = calls[0].form
        XCTAssertEqual(f["grant_type"], "authorization_code")
        XCTAssertEqual(f["client_id"], "oaiapp_test")
        XCTAssertEqual(f["code"], "code-1")
        XCTAssertNotNil(f["code_verifier"])
        XCTAssertTrue(f["redirect_uri"]!.hasPrefix("http://127.0.0.1:"))
        XCTAssertEqual(f["resource"], server.baseURL.appendingPathComponent("v1").absoluteString)

        let saved = try store.load()
        XCTAssertEqual(saved.accounts["user-1"], account)
        XCTAssertEqual(saved.selectedSubject, "user-1")
    }

    func testAccessDeniedStopsWithoutExchange() async throws {
        let server = try await startServer()
        let signIn = makeSignIn(server, store: makeStore()) { url in
            let q = self.authQuery(url)
            await self.hit(q["redirect_uri"]!, ["error": "access_denied", "state": q["state"]!])
        }
        await assertThrows(.accessDenied) { _ = try await signIn.signIn() }
        XCTAssertEqual(tokenCalls(server).count, 0)
    }

    func testWrongStateIsIgnoredUntilTimeout() async throws {
        let server = try await startServer()
        let signIn = makeSignIn(server, store: makeStore(), timeout: .milliseconds(300)) { url in
            let q = self.authQuery(url)
            await self.hit(q["redirect_uri"]!, ["code": "c", "state": "forged", "client_id": "oaiapp_test"])
        }
        await assertThrows(.signInTimedOut) { _ = try await signIn.signIn() }
        XCTAssertEqual(tokenCalls(server).count, 0)
    }

    func testNewRegistrationWithoutClientIdIsIncomplete() async throws {
        let server = try await startServer()
        let signIn = makeSignIn(server, store: makeStore()) { url in
            let q = self.authQuery(url)
            await self.hit(q["redirect_uri"]!, ["code": "c", "state": q["state"]!])
        }
        await assertThrows(.registrationIncomplete) { _ = try await signIn.signIn() }
        XCTAssertEqual(tokenCalls(server).count, 0)
    }

    func testReauthUsesSavedAccountAndSucceeds() async throws {
        let server = try await startServer()
        let store = makeStore()
        try seedAccount(store, server: server)
        let signIn = makeSignIn(server, store: store) { url in
            let q = self.authQuery(url)
            XCTAssertEqual(q["client_id"], "oaiapp_test")
            XCTAssertNil(q["agent_name_hint"])
            XCTAssertEqual(q["id_token_hint"], "old.id.token")
            XCTAssertEqual(q["login_hint"], "a@b.c")
            self.scriptToken(server, aud: "oaiapp_test", nonce: q["nonce"]!)
            await self.hit(q["redirect_uri"]!, ["code": "c", "state": q["state"]!])
        }
        let account = try await signIn.signIn(subject: "user-1")
        XCTAssertEqual(account.clientId, "oaiapp_test")
        XCTAssertNotEqual(account.idToken, "old.id.token")
    }

    func testReauthWithoutSessionOmitsIdTokenHint() async throws {
        let server = try await startServer()
        let store = makeStore()
        try seedAccount(store, server: server, session: false)
        let hostId = try store.load().hostId
        let signIn = makeSignIn(server, store: store) { url in
            let q = self.authQuery(url)
            XCTAssertEqual(q["client_id"], "oaiapp_test")
            XCTAssertNil(q["agent_name_hint"])
            XCTAssertEqual(q["ext_agent_host_id"], hostId)
            XCTAssertNil(q["id_token_hint"])
            XCTAssertEqual(q["login_hint"], "a@b.c")
            XCTAssertNil(q["prompt"])
            self.scriptToken(server, aud: "oaiapp_test", nonce: q["nonce"]!)
            await self.hit(q["redirect_uri"]!, ["code": "c", "state": q["state"]!])
        }
        let account = try await signIn.signIn(subject: "user-1")
        XCTAssertEqual(account.clientId, "oaiapp_test")
        XCTAssertEqual(try store.load().hostId, hostId)
        XCTAssertEqual(tokenCalls(server).first?.form["client_id"], "oaiapp_test")
    }

    func testForceConsentReauthAsksForConsent() async throws {
        let server = try await startServer()
        let store = makeStore()
        try seedAccount(store, server: server)
        let signIn = makeSignIn(server, store: store) { url in
            let q = self.authQuery(url)
            XCTAssertEqual(q["client_id"], "oaiapp_test")
            XCTAssertEqual(q["prompt"], "consent")
            XCTAssertEqual(q["scope"], AuthorizationRequest.scopes)
            self.scriptToken(server, aud: "oaiapp_test", nonce: q["nonce"]!)
            await self.hit(q["redirect_uri"]!, ["code": "c", "state": q["state"]!])
        }
        let account = try await signIn.signIn(subject: "user-1", forceConsent: true)
        XCTAssertTrue(account.planUsageEnabled)
    }

    func testReauthRejectsDifferentClientId() async throws {
        let server = try await startServer()
        let store = makeStore()
        try seedAccount(store, server: server)
        let signIn = makeSignIn(server, store: store) { url in
            let q = self.authQuery(url)
            await self.hit(q["redirect_uri"]!, ["code": "c", "state": q["state"]!, "client_id": "oaiapp_other"])
        }
        await assertThrows(.clientIdMismatch) { _ = try await signIn.signIn(subject: "user-1") }
        XCTAssertEqual(tokenCalls(server).count, 0)
    }

    func testReauthRejectsDifferentAccount() async throws {
        let server = try await startServer()
        let store = makeStore()
        try seedAccount(store, server: server)
        let before = try store.load()
        let signIn = makeSignIn(server, store: store) { url in
            let q = self.authQuery(url)
            self.scriptToken(server, aud: "oaiapp_test", nonce: q["nonce"]!, sub: "user-2")
            await self.hit(q["redirect_uri"]!, ["code": "c", "state": q["state"]!])
        }
        await assertThrows(.accountMismatch) { _ = try await signIn.signIn(subject: "user-1") }
        XCTAssertEqual(try store.load(), before)
    }

    func testMissingPlanScopeKeepsSignIn() async throws {
        let server = try await startServer()
        let store = makeStore()
        let signIn = makeSignIn(server, store: store) { url in
            let q = self.authQuery(url)
            self.scriptToken(server, aud: "oaiapp_test", nonce: q["nonce"]!,
                             scope: "openid profile email offline_access resource.invoke")
            await self.hit(q["redirect_uri"]!, ["code": "c", "state": q["state"]!, "client_id": "oaiapp_test"])
        }
        let account = try await signIn.signIn()
        XCTAssertFalse(account.planUsageEnabled)
        XCTAssertEqual(try store.load().accounts["user-1"], account)
    }

    func testNoScopeAnywhereMeansNoPlanUsage() async throws {
        let server = try await startServer()
        let store = makeStore()
        let signIn = makeSignIn(server, store: store) { url in
            let q = self.authQuery(url)
            let id = self.idToken(server, aud: "oaiapp_test", nonce: q["nonce"]!)
            server.on("POST", "/api/accounts/oauth/token", .json(status: 200, .object([
                "access_token": .string("at"), "refresh_token": .string("rt"), "token_type": .string("Bearer"),
                "expires_in": .number(3600), "id_token": .string(id),
            ])))
            await self.hit(q["redirect_uri"]!, ["code": "c", "state": q["state"]!, "client_id": "oaiapp_test"])
        }
        let account = try await signIn.signIn()
        XCTAssertEqual(account.tokens?.scopes, [])
        XCTAssertFalse(account.planUsageEnabled)
    }

    func testCallbackErrorOtherThanAccessDeniedIsAuthorizationFailed() async throws {
        let server = try await startServer()
        let signIn = makeSignIn(server, store: makeStore()) { url in
            let q = self.authQuery(url)
            await self.hit(q["redirect_uri"]!, ["error": "server_error", "error_description": "boom",
                                                "state": q["state"]!])
        }
        await assertThrows(.authorizationFailed(code: "server_error")) { _ = try await signIn.signIn() }
        XCTAssertEqual(tokenCalls(server).count, 0)
    }

    func testTimeoutClosesListenerAndSavesNothing() async throws {
        let server = try await startServer()
        let store = makeStore()
        let port = PortBox()
        let signIn = makeSignIn(server, store: store, timeout: .milliseconds(200)) { url in
            port.set(URL(string: self.authQuery(url)["redirect_uri"]!)!.port!)
        }
        await assertThrows(.signInTimedOut) { _ = try await signIn.signIn() }
        let p = try XCTUnwrap(port.value)
        var refused = false
        do { _ = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(p)/auth/callback")!) }
        catch { refused = true }
        XCTAssertTrue(refused)
        let saved = try store.load()
        XCTAssertTrue(saved.accounts.isEmpty)
        XCTAssertNil(saved.selectedSubject)
    }

    func testStrayRequestsAreIgnored() async throws {
        let server = try await startServer()
        let signIn = makeSignIn(server, store: makeStore()) { url in
            let q = self.authQuery(url)
            self.scriptToken(server, aud: "oaiapp_test", nonce: q["nonce"]!)
            await self.hit(q["redirect_uri"]!, path: "/favicon.ico", [:])
            await self.hit(q["redirect_uri"]!, ["code": "evil", "state": "wrong", "client_id": "oaiapp_evil"])
            await self.hit(q["redirect_uri"]!, ["code": "code-1", "state": q["state"]!, "client_id": "oaiapp_test"])
        }
        let account = try await signIn.signIn()
        XCTAssertEqual(account.clientId, "oaiapp_test")
        XCTAssertEqual(tokenCalls(server).count, 1)
        XCTAssertEqual(tokenCalls(server)[0].form["code"], "code-1")
    }

    func testCancelThrowsCancelled() async throws {
        let server = try await startServer()
        let signIn = makeSignIn(server, store: makeStore(), timeout: .seconds(10)) { _ in }
        let task = Task { try await signIn.signIn() }
        try await Task.sleep(for: .milliseconds(200))
        await signIn.cancel()
        do { _ = try await task.value; XCTFail("expected cancel") }
        catch { XCTAssertEqual(error as? ChatGPTError, .cancelled) }
    }

    func testCancelDuringExchangeSavesNothing() async throws {
        let server = try await startServer()
        let store = makeStore()
        let holder = SignInBox()
        let signIn = makeSignIn(server, store: store) { url in
            let q = self.authQuery(url)
            self.scriptToken(server, aud: "oaiapp_test", nonce: q["nonce"]!)
            Task {
                // Cancel as soon as the token request has been received.
                while self.tokenCalls(server).isEmpty { try? await Task.sleep(for: .milliseconds(1)) }
                await holder.value?.cancel()
            }
            await self.hit(q["redirect_uri"]!, ["code": "c", "state": q["state"]!, "client_id": "oaiapp_test"])
        }
        holder.value = signIn
        await assertThrows(.cancelled) { _ = try await signIn.signIn() }
        let saved = try store.load()
        XCTAssertTrue(saved.accounts.isEmpty)
        XCTAssertNil(saved.selectedSubject)
    }

    func testSecondSignInCancelsFirst() async throws {
        let server = try await startServer()
        let count = PortBox()
        let signIn = makeSignIn(server, store: makeStore(), timeout: .seconds(10)) { url in
            let q = self.authQuery(url)
            let n = count.increment()
            if n == 2 {
                self.scriptToken(server, aud: "oaiapp_test", nonce: q["nonce"]!)
                await self.hit(q["redirect_uri"]!, ["code": "c", "state": q["state"]!, "client_id": "oaiapp_test"])
            }
        }
        let first = Task { try await signIn.signIn() }
        try await Task.sleep(for: .milliseconds(200))
        let second = try await signIn.signIn()
        XCTAssertEqual(second.subject, "user-1")
        do { _ = try await first.value; XCTFail("expected cancel") }
        catch { XCTAssertEqual(error as? ChatGPTError, .cancelled) }
    }

    func testTokenEndpointErrors() async throws {
        let cases: [(MockResponse, ChatGPTError)] = [
            (.json(status: 400, .object(["error": .string("invalid_grant")])), .refreshTerminal("invalid_grant")),
            (.json(status: 401, .object(["error": .string("invalid_client")])), .invalidClient),
            (.json(status: 400, .object(["error": .string("bad_thing")])),
             .api(status: 400, code: "bad_thing", param: nil, requestId: nil)),
            (.text(status: 503, "down"), .server(503)),
        ]
        for (reply, expected) in cases {
            let server = try await startServer()
            server.on("POST", "/api/accounts/oauth/token", reply)
            let signIn = makeSignIn(server, store: makeStore()) { url in
                let q = self.authQuery(url)
                await self.hit(q["redirect_uri"]!, ["code": "c", "state": q["state"]!, "client_id": "oaiapp_test"])
            }
            await assertThrows(expected) { _ = try await signIn.signIn() }
            XCTAssertEqual(tokenCalls(server).count, 1)
        }
    }
}

private final class PortBox: @unchecked Sendable {
    private let lock = NSLock()
    private var port: Int?
    var value: Int? { lock.lock(); defer { lock.unlock() }; return port }
    func set(_ p: Int) { lock.lock(); port = p; lock.unlock() }
    func increment() -> Int { lock.lock(); defer { lock.unlock() }; port = (port ?? 0) + 1; return port! }
}

private final class SignInBox: @unchecked Sendable {
    var value: ChatGPTSignIn?
}
