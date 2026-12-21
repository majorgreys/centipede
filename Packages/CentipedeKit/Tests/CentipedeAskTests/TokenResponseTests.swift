import XCTest
@testable import CentipedeAsk

final class TokenResponseTests: XCTestCase {
    private let ok = HTTPURLResponse(url: URL(string: "https://auth.openai.com")!, statusCode: 200,
                                     httpVersion: nil, headerFields: nil)!

    private func reply(_ extra: String) throws -> TokenReply {
        let json = #"{"access_token":"a","refresh_token":"r","token_type":"Bearer""# + extra + "}"
        return try TokenEndpoint.parse(data: Data(json.utf8), response: ok, terminalCodes: [])
    }

    func testExpiresInAcceptsNumberOrNumericString() throws {
        XCTAssertEqual(try reply(#","expires_in":3600"#).expiresIn, 3600)
        XCTAssertEqual(try reply(#","expires_in":"1800""#).expiresIn, 1800)
    }

    func testExpiresInIsRequired() {
        for extra in ["", #","expires_in":"soon""#, #","expires_in":null"#] {
            XCTAssertThrowsError(try reply(extra), extra) { error in
                XCTAssertEqual(error as? ChatGPTError,
                               .api(status: 200, code: "malformed_response", param: nil, requestId: nil))
            }
        }
    }

    func testEarliestRefreshAtIsLenient() throws {
        XCTAssertEqual(try reply(#","expires_in":60,"earliest_refresh_at":1800000100"#).earliestRefreshAt, 1_800_000_100)
        XCTAssertEqual(try reply(#","expires_in":60,"earliest_refresh_at":"1800000100""#).earliestRefreshAt, 1_800_000_100)
        XCTAssertNil(try reply(#","expires_in":60,"earliest_refresh_at":"tomorrow""#).earliestRefreshAt)
        XCTAssertNil(try reply(#","expires_in":60,"earliest_refresh_at":{"x":1}"#).earliestRefreshAt)
        XCTAssertNil(try reply(#","expires_in":60"#).earliestRefreshAt)
    }

    func testStoredTokensUseTheParsedValues() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let t = TokenEndpoint.tokens(from: try reply(#","expires_in":"120","earliest_refresh_at":"1800000060""#),
                                     now: now, fallbackScopes: [])
        XCTAssertEqual(t.expiresAt, now.addingTimeInterval(120))
        XCTAssertEqual(t.earliestRefreshAt, Date(timeIntervalSince1970: 1_800_000_060))
    }
}
