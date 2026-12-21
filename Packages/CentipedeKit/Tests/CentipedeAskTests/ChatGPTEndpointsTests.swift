import XCTest
@testable import CentipedeAsk

final class ChatGPTEndpointsTests: XCTestCase {
    func testProductionURLs() {
        let p = ChatGPTEndpoints.production
        XCTAssertEqual(p.issuer.absoluteString, "https://auth.openai.com")
        XCTAssertEqual(p.authorize.absoluteString, "https://auth.openai.com/api/accounts/authorize")
        XCTAssertEqual(p.token.absoluteString, "https://auth.openai.com/api/accounts/oauth/token")
        XCTAssertEqual(p.openIDConfiguration.absoluteString, "https://auth.openai.com/.well-known/openid-configuration")
        XCTAssertEqual(p.jwks.absoluteString, "https://auth.openai.com/.well-known/jwks.json")
        XCTAssertEqual(p.apiBase.absoluteString, "https://api.openai.com/v1")
        XCTAssertEqual(p.resource.absoluteString, "https://api.openai.com/v1")
    }

    func testLocalMapsEveryEndpointOntoBase() {
        let b = URL(string: "http://127.0.0.1:5555")!
        let l = ChatGPTEndpoints.local(b)
        XCTAssertEqual(l.issuer, b)
        XCTAssertEqual(l.authorize.absoluteString, "http://127.0.0.1:5555/api/accounts/authorize")
        XCTAssertEqual(l.token.absoluteString, "http://127.0.0.1:5555/api/accounts/oauth/token")
        XCTAssertEqual(l.openIDConfiguration.absoluteString, "http://127.0.0.1:5555/.well-known/openid-configuration")
        XCTAssertEqual(l.jwks.absoluteString, "http://127.0.0.1:5555/.well-known/jwks.json")
        XCTAssertEqual(l.apiBase.absoluteString, "http://127.0.0.1:5555/v1")
        XCTAssertEqual(l.resource.absoluteString, "http://127.0.0.1:5555/v1")
    }
}
