import XCTest
@testable import CentipedeAsk

final class AuthorizationRequestTests: XCTestCase {
    private func query(_ url: URL) -> [String: String] {
        var out: [String: String] = [:]
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] { out[item.name] = item.value }
        return out
    }

    private let redirect = URL(string: "http://127.0.0.1:5555/auth/callback")!

    func testNewRegistrationURL() {
        let r = AuthorizationRequest(clientId: "dynamic_agent_client", isNewRegistration: true, redirectURI: redirect)
        let url = r.url(endpoints: .production, hostId: "urn:uuid:abc", idTokenHint: "ignored", loginHint: "ignored")
        XCTAssertEqual(url.host, "auth.openai.com")
        XCTAssertEqual(url.path, "/api/accounts/authorize")
        let q = query(url)
        XCTAssertEqual(Set(q.keys), ["client_id", "agent_name_hint", "ext_agent_host_id", "response_type", "redirect_uri",
                                     "scope", "resource", "state", "nonce", "code_challenge_method", "code_challenge"])
        XCTAssertEqual(q["client_id"], "dynamic_agent_client")
        XCTAssertEqual(q["agent_name_hint"], "Centipede")
        XCTAssertEqual(q["ext_agent_host_id"], "urn:uuid:abc")
        XCTAssertEqual(q["response_type"], "code")
        XCTAssertEqual(q["redirect_uri"], redirect.absoluteString)
        XCTAssertEqual(q["scope"], "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct")
        XCTAssertEqual(q["resource"], "https://api.openai.com/v1")
        XCTAssertEqual(q["code_challenge_method"], "S256")
        XCTAssertEqual(q["code_challenge"], r.pkce.challenge)
        XCTAssertEqual(q["state"], r.state)
        XCTAssertEqual(q["nonce"], r.nonce)
        XCTAssertNotEqual(r.state, r.nonce)
        let u = URLComponents(string: q["redirect_uri"]!)!
        XCTAssertEqual(u.host, "127.0.0.1")
        XCTAssertEqual(u.path, "/auth/callback")
    }

    func testReauthURL() {
        let r = AuthorizationRequest(clientId: "oaiapp_1", isNewRegistration: false, redirectURI: redirect)
        let q = query(r.url(endpoints: .production, hostId: "urn:uuid:abc", idTokenHint: "a.b.c", loginHint: "me+x@example.com"))
        XCTAssertEqual(q["client_id"], "oaiapp_1")
        XCTAssertNil(q["agent_name_hint"])
        XCTAssertEqual(q["ext_agent_host_id"], "urn:uuid:abc")
        XCTAssertEqual(q["id_token_hint"], "a.b.c")
        XCTAssertEqual(q["login_hint"], "me+x@example.com")
        let none = query(r.url(endpoints: .production, hostId: "h", idTokenHint: nil, loginHint: nil))
        XCTAssertNil(none["id_token_hint"])
        XCTAssertNil(none["login_hint"])
    }

    func testForceConsentAsksForConsentWithTheFullScopeSet() {
        let forced = AuthorizationRequest(clientId: "oaiapp_1", isNewRegistration: false, forceConsent: true,
                                          redirectURI: redirect)
        let q = query(forced.url(endpoints: .production, hostId: "h", idTokenHint: nil, loginHint: nil))
        XCTAssertEqual(q["prompt"], "consent")
        XCTAssertNil(q["force_reconsent"])
        XCTAssertEqual(q["scope"], "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct")
        for r in [AuthorizationRequest(clientId: "oaiapp_1", isNewRegistration: false, redirectURI: redirect),
                  AuthorizationRequest(clientId: "dynamic_agent_client", isNewRegistration: true, redirectURI: redirect)] {
            let plain = query(r.url(endpoints: .production, hostId: "h", idTokenHint: "a.b.c", loginHint: "x@y.z"))
            XCTAssertNil(plain["prompt"])
            XCTAssertNil(plain["force_reconsent"])
        }
    }

    func testPKCEChallengeMatchesRFC7636Example() {
        let p = PKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        XCTAssertEqual(p.challenge, "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    func testGeneratedVerifierIsValid() {
        let p = PKCE.make()
        XCTAssertTrue((43...128).contains(p.verifier.count))
        XCTAssertNotEqual(p.verifier, PKCE.make().verifier)
        XCTAssertFalse(p.challenge.contains("="))
    }
}
