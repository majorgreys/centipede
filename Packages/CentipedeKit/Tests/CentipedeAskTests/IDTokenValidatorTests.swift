import XCTest
import CentipedeCore
import Security
import OpenAIResponses
import OpenAIMock
@testable import CentipedeAsk

final class IDTokenValidatorTests: XCTestCase {
    private let clientId = "client_abc"
    private let nonce = "n-123"
    private static let pair = MockFixtures.rsaKeyPair()
    private var servers: [OpenAIMockServer] = []

    private func startServer() async throws -> OpenAIMockServer {
        let s = try await OpenAIMockServer.start()
        servers.append(s)
        return s
    }

    override func tearDown() async throws {
        for s in servers { await s.stop() }
        servers = []
    }

    private func makeValidator(_ server: OpenAIMockServer, jwk: [String: String]? = nil) -> IDTokenValidator {
        let jwk = jwk ?? Self.pair.jwk
        server.on("GET", "/.well-known/jwks.json",
                  .json(status: 200, .object(["keys": .array([.object(jwk.mapValues { .string($0) })])])))
        return IDTokenValidator(endpoints: .local(server.baseURL), http: URLSessionHTTP())
    }

    private func claims(_ server: OpenAIMockServer, exp: Double? = nil, _ overrides: [String: JSONValue] = [:]) -> [String: JSONValue] {
        var c: [String: JSONValue] = [
            "iss": .string(server.baseURL.absoluteString), "aud": .string(clientId),
            "sub": .string("user-1"), "email": .string("a@b.c"), "nonce": .string(nonce),
            "exp": .number(exp ?? Date().timeIntervalSince1970 + 3600),
        ]
        for (k, v) in overrides { c[k] = v }
        return c
    }

    private func token(_ c: [String: JSONValue], kid: String = "test-key") -> String {
        MockFixtures.idToken(signedWith: Self.pair.privateKey, kid: kid, claims: c)
    }

    private func assertInvalid(_ reason: String, _ body: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async {
        do { try await body(); XCTFail("expected failure", file: file, line: line) }
        catch { XCTAssertEqual(error as? ChatGPTError, .invalidIDToken(reason), file: file, line: line) }
    }

    func testValidTokenReturnsClaims() async throws {
        let server = try await startServer()
        let v = makeValidator(server)
        let exp = Date().timeIntervalSince1970 + 3600
        let got = try await v.validate(token(claims(server, exp: exp)), clientId: clientId, nonce: nonce)
        XCTAssertEqual(got.subject, "user-1")
        XCTAssertEqual(got.email, "a@b.c")
        XCTAssertEqual(got.issuer, server.baseURL.absoluteString)
        XCTAssertEqual(got.expiresAt.timeIntervalSince1970, exp, accuracy: 0.001)
    }

    func test_planClaim() async throws {
        let server = try await startServer()
        let v = makeValidator(server)
        let withPlan = token(claims(server, ["https://api.openai.com/auth": .object(["chatgpt_plan_type": .string("plus")])]))
        let got = try await v.validate(withPlan, clientId: clientId, nonce: nonce)
        XCTAssertEqual(got.plan, "plus")
        let without = try await v.validate(token(claims(server)), clientId: clientId, nonce: nonce)
        XCTAssertNil(without.plan)
    }

    func testAudienceArrayAccepted() async throws {
        let server = try await startServer()
        let v = makeValidator(server)
        let t = token(claims(server, ["aud": .array([.string("x"), .string(clientId)])]))
        _ = try await v.validate(t, clientId: clientId, nonce: nonce)
    }

    func testWrongSignatureRejected() async throws {
        let server = try await startServer()
        let v = makeValidator(server)
        let other = MockFixtures.rsaKeyPair()
        let t = MockFixtures.idToken(signedWith: other.privateKey, kid: "test-key", claims: claims(server))
        await assertInvalid("signature") { _ = try await v.validate(t, clientId: clientId, nonce: nonce) }
    }

    func testWrongIssuer() async throws {
        let server = try await startServer()
        let v = makeValidator(server)
        let t = token(claims(server, ["iss": .string("https://evil.example")]))
        await assertInvalid("issuer") { _ = try await v.validate(t, clientId: clientId, nonce: nonce) }
    }

    func testWrongAudience() async throws {
        let server = try await startServer()
        let v = makeValidator(server)
        let t = token(claims(server, ["aud": .string("someone-else")]))
        await assertInvalid("audience") { _ = try await v.validate(t, clientId: clientId, nonce: nonce) }
    }

    func testExpiredBeyondLeeway() async throws {
        let server = try await startServer()
        let fixed = Date(timeIntervalSince1970: 1_800_000_000)
        server.on("GET", "/.well-known/jwks.json",
                  .json(status: 200, .object(["keys": .array([.object(Self.pair.jwk.mapValues { .string($0) })])])))
        let v = IDTokenValidator(endpoints: .local(server.baseURL), http: URLSessionHTTP(), now: { fixed })
        let old = token(claims(server, exp: fixed.timeIntervalSince1970 - 6))
        await assertInvalid("expired") { _ = try await v.validate(old, clientId: clientId, nonce: nonce) }
        let recent = token(claims(server, exp: fixed.timeIntervalSince1970 - 4))
        _ = try await v.validate(recent, clientId: clientId, nonce: nonce)
    }

    func testWrongNonce() async throws {
        let server = try await startServer()
        let v = makeValidator(server)
        await assertInvalid("nonce") { _ = try await v.validate(token(claims(server)), clientId: clientId, nonce: "other") }
    }

    func testMissingSubject() async throws {
        let server = try await startServer()
        let v = makeValidator(server)
        var c = claims(server)
        c["sub"] = nil
        await assertInvalid("subject") { _ = try await v.validate(token(c), clientId: clientId, nonce: nonce) }
    }

    func testNonRS256Rejected() async throws {
        let server = try await startServer()
        let v = makeValidator(server)
        func b64(_ d: Data) -> String {
            d.base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }
        let enc = JSONEncoder()
        let header = b64(try enc.encode(JSONValue.object(["alg": .string("HS256"), "kid": .string("test-key")])))
        let payload = b64(try enc.encode(JSONValue.object(claims(server))))
        let t = "\(header).\(payload).\(b64(Data("sig".utf8)))"
        await assertInvalid("alg") { _ = try await v.validate(t, clientId: clientId, nonce: nonce) }
    }

    func testUnknownKidRefetchesOnce() async throws {
        let server = try await startServer()
        let v = makeValidator(server)
        let t = token(claims(server), kid: "rotated")
        await assertInvalid("kid") { _ = try await v.validate(t, clientId: clientId, nonce: nonce) }
        XCTAssertEqual(server.requests("/.well-known/jwks.json").count, 1)
        // A known kid afterwards is served from the cache.
        _ = try await v.validate(token(claims(server)), clientId: clientId, nonce: nonce)
        XCTAssertEqual(server.requests("/.well-known/jwks.json").count, 1)
    }

    func testRotatedKeyFoundAfterRefetch() async throws {
        let server = try await startServer()
        let v = makeValidator(server)
        _ = try await v.validate(token(claims(server)), clientId: clientId, nonce: nonce)
        let rotated = MockFixtures.rsaKeyPair(kid: "k2")
        server.on("GET", "/.well-known/jwks.json",
                  .json(status: 200, .object(["keys": .array([.object(rotated.jwk.mapValues { .string($0) })])])))
        let t = MockFixtures.idToken(signedWith: rotated.privateKey, kid: "k2", claims: claims(server))
        _ = try await v.validate(t, clientId: clientId, nonce: nonce)
        XCTAssertEqual(server.requests("/.well-known/jwks.json").count, 2)
    }
}
