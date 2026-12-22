import XCTest
import CentipedeCore
import Security
import OpenAIResponses
@testable import OpenAIMock

final class OpenAIMockServerTests: XCTestCase {
    func testScriptedJSONAndRecording() async throws {
        let server = try await OpenAIMockServer.start()
        server.on("POST", "/api/accounts/oauth/token",
                  .json(status: 400, .object(["error": .string("invalid_grant")])),
                  .json(status: 200, .object(["ok": .bool(true)])))

        var req = URLRequest(url: server.baseURL.appendingPathComponent("api/accounts/oauth/token"))
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("grant_type=authorization_code&code=a%2Bb+c&redirect_uri=http%3A%2F%2F127.0.0.1%3A1%2Fauth%2Fcallback".utf8)

        let (d1, r1) = try await URLSession.shared.data(for: req)
        XCTAssertEqual((r1 as? HTTPURLResponse)?.statusCode, 400)
        XCTAssertEqual(try JSONDecoder().decode(JSONValue.self, from: d1)["error"]?.stringValue, "invalid_grant")
        let (_, r2) = try await URLSession.shared.data(for: req)
        XCTAssertEqual((r2 as? HTTPURLResponse)?.statusCode, 200)
        let (_, r3) = try await URLSession.shared.data(for: req)   // last response repeats
        XCTAssertEqual((r3 as? HTTPURLResponse)?.statusCode, 200)

        let seen = server.requests("/api/accounts/oauth/token")
        XCTAssertEqual(seen.count, 3)
        XCTAssertEqual(seen[0].method, "POST")
        XCTAssertEqual(seen[0].headers["content-type"], "application/x-www-form-urlencoded")
        XCTAssertEqual(seen[0].form["code"], "a+b c")
        XCTAssertEqual(seen[0].form["redirect_uri"], "http://127.0.0.1:1/auth/callback")
        XCTAssertNil(seen[0].json)

        let (_, miss) = try await URLSession.shared.data(from: server.baseURL.appendingPathComponent("nope"))
        XCTAssertEqual((miss as? HTTPURLResponse)?.statusCode, 404)
        XCTAssertEqual(server.requests("/nope").count, 1)
        await server.stop()
    }

    func testSSEChunksArriveInOrder() async throws {
        let server = try await OpenAIMockServer.start()
        server.on("POST", "/v1/responses", .sse(["{\"n\":1}", "{\"n\":2}", "{\"n\":3}"], chunkSize: 7))
        var req = URLRequest(url: server.baseURL.appendingPathComponent("v1/responses"))
        req.httpMethod = "POST"
        let (bytes, response) = try await URLSession.shared.bytes(for: req)
        XCTAssertEqual((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type"), "text/event-stream")
        var lines: [String] = []
        for try await line in bytes.lines where !line.isEmpty { lines.append(line) }
        XCTAssertEqual(lines, ["data: {\"n\":1}", "data: {\"n\":2}", "data: {\"n\":3}"])
        await server.stop()
    }

    func testTerminateMidStreamDropsConnection() async throws {
        let server = try await OpenAIMockServer.start()
        server.on("POST", "/v1/responses", .sse(["{\"n\":1}"], terminate: false))
        var req = URLRequest(url: server.baseURL.appendingPathComponent("v1/responses"))
        req.httpMethod = "POST"
        let (bytes, _) = try await URLSession.shared.bytes(for: req)
        var lines: [String] = []
        do {
            for try await line in bytes.lines where !line.isEmpty { lines.append(line) }
            XCTFail("stream should have failed")
        } catch {
            // connection dropped before the stream was complete
        }
        XCTAssertEqual(lines, ["data: {\"n\":1}"])
        await server.stop()
    }

    func testHangDoesNotBlockStop() async throws {
        let server = try await OpenAIMockServer.start()
        server.on("GET", "/hang", .hang)
        let task = Task { try await URLSession.shared.data(from: server.baseURL.appendingPathComponent("hang")) }
        let deadline = Date().addingTimeInterval(5)
        while server.requests("/hang").isEmpty && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(server.requests("/hang").count, 1)
        await server.stop()
        do { _ = try await task.value; XCTFail("hung request should fail on stop") } catch {}
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    func testRedirectIsServed() async throws {
        let server = try await OpenAIMockServer.start()
        server.on("GET", "/go", .redirect(to: "http://127.0.0.1:1/x"))
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
        let (_, response) = try await session.data(from: server.baseURL.appendingPathComponent("go"))
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 302)
        XCTAssertEqual(http.value(forHTTPHeaderField: "Location"), "http://127.0.0.1:1/x")
        await server.stop()
    }

    func testIdTokenFixtureVerifiesWithJWK() throws {
        let pair = MockFixtures.rsaKeyPair(kid: "k1")
        XCTAssertEqual(pair.jwk["kty"], "RSA")
        XCTAssertEqual(pair.jwk["kid"], "k1")
        XCTAssertEqual(pair.jwk["alg"], "RS256")
        XCTAssertFalse(pair.jwk["n"]!.contains("="))
        let token = MockFixtures.idToken(signedWith: pair.privateKey, kid: "k1",
                                         claims: ["iss": .string("https://auth.openai.com"), "exp": .number(4_000_000_000)])
        let parts = token.split(separator: ".").map(String.init)
        XCTAssertEqual(parts.count, 3)
        let header = try JSONDecoder().decode(JSONValue.self, from: MockFixtures.base64URLDecode(parts[0])!)
        XCTAssertEqual(header["kid"]?.stringValue, "k1")
        XCTAssertEqual(header["alg"]?.stringValue, "RS256")

        let pub = try XCTUnwrap(MockFixtures.publicKey(fromJWK: pair.jwk))
        let sig = MockFixtures.base64URLDecode(parts[2])!
        let input = Data((parts[0] + "." + parts[1]).utf8)
        XCTAssertTrue(SecKeyVerifySignature(pub, .rsaSignatureMessagePKCS1v15SHA256, input as CFData, sig as CFData, nil))
        XCTAssertFalse(SecKeyVerifySignature(pub, .rsaSignatureMessagePKCS1v15SHA256,
                                             Data("x".utf8) as CFData, sig as CFData, nil))
    }

    func testTokenResponseAndOpenIDConfiguration() throws {
        let t = MockFixtures.tokenResponse(idToken: "idt", earliestRefreshAt: 5)
        XCTAssertEqual(t["token_type"]?.stringValue, "Bearer")
        XCTAssertEqual(t["id_token"]?.stringValue, "idt")
        XCTAssertEqual(t["earliest_refresh_at"], .number(5))
        XCTAssertNil(MockFixtures.tokenResponse(idToken: nil)["id_token"])
        let base = URL(string: "http://127.0.0.1:9")!
        let c = MockFixtures.openIDConfiguration(base: base)
        XCTAssertEqual(c["token_endpoint"]?.stringValue, "http://127.0.0.1:9/api/accounts/oauth/token")
        XCTAssertEqual(c["revocation_endpoint"]?.stringValue, "http://127.0.0.1:9/api/accounts/oauth/revoke")
        XCTAssertEqual(c["jwks_uri"]?.stringValue, "http://127.0.0.1:9/.well-known/jwks.json")
    }
}
