import XCTest
@testable import CentipedeAsk

final class GoldenRedactorTests: XCTestCase {
    func testRedactsSecretsIdsEncryptedContentAndEmail() {
        let sse = """
        event: response.created
        data: {"type":"response.created","response":{"id":"resp_abc123","note":"tok_SECRET.part"}}

        data: {"type":"response.output_item.added","item":{"id":"rs_777","type":"reasoning","encrypted_content":"AAAA+/=="}}

        data: {"type":"response.output_item.done","item":{"id":"fc_1","call_id":"call_XYZ","name":"now_playing"}}

        data: {"type":"response.completed","response":{"id":"resp_abc123","contact":"me@example.com","refresh":"rt_REFRESH"},"item":{"id":"rs_777","call_id":"call_XYZ"}}

        """
        let out = GoldenRedactor.redact(sse: sse, secrets: ["tok_SECRET.part", "rt_REFRESH"])
        for leaked in ["tok_SECRET", "rt_REFRESH", "me@example.com", "AAAA", "resp_abc123", "rs_777", "call_XYZ", "fc_1"] {
            XCTAssertFalse(out.contains(leaked), "leaked \(leaked)")
        }
        XCTAssertTrue(out.contains(#""encrypted_content":"<redacted>""#))
        XCTAssertTrue(out.contains("<email>"))
        // resp_abc123 is the first id, rs_777 the second, fc_1 the third, call_XYZ the fourth.
        XCTAssertEqual(out.components(separatedBy: #""id":"<id-1>""#).count - 1, 2)
        XCTAssertEqual(out.components(separatedBy: #""id":"<id-2>""#).count - 1, 2)
        XCTAssertEqual(out.components(separatedBy: #""call_id":"<id-4>""#).count - 1, 2)
        XCTAssertTrue(out.contains(#""name":"now_playing""#))
    }

    func testRedactsAnyKeyEndingInIdAndEscapedEmail() {
        let sse = #"data: {"response_id":"resp_9","previous_response_id":"resp_8","conversation_id":"c1","mail":"x\u0040y.com"}"#
        let out = GoldenRedactor.redact(sse: sse, secrets: [])
        for leaked in ["resp_9", "resp_8", "\"c1\"", "x\\u0040y.com"] { XCTAssertFalse(out.contains(leaked), leaked) }
        XCTAssertTrue(out.contains(#""response_id":"<id-1>""#))
        XCTAssertTrue(out.contains(#""previous_response_id":"<id-2>""#))
        XCTAssertTrue(out.contains(#""conversation_id":"<id-3>""#))
    }

    func testRedactsAccountDerivedEchoFields() {
        let sse = #"data: {"response":{"prompt_cache_key":"pck-77","safety_identifier":"sid-88","user":"u-99","metadata":{"a":{"b":"deep"},"c":"d"},"role":"user","model":"m"}}"#
        let out = GoldenRedactor.redact(sse: sse, secrets: [])
        for leaked in ["pck-77", "sid-88", "u-99", "deep"] { XCTAssertFalse(out.contains(leaked), leaked) }
        XCTAssertTrue(out.contains(#""prompt_cache_key":"<redacted>""#))
        XCTAssertTrue(out.contains(#""metadata":"<redacted>","role":"user","model":"m""#), out)
    }

    func testRedactsItemIdsAnywhereIncludingObjectKeys() {
        let fc = "fc_" + String(repeating: "a1", count: 12), msg = "msg_" + String(repeating: "0f", count: 12)
        let sse = #"data: {"usage":{"attribution":{"items":{"\#(fc)":{"n":1},"\#(msg)":{"n":2}}}},"ref":"\#(fc)"}"#
        let out = GoldenRedactor.redact(sse: sse, secrets: [])
        XCTAssertFalse(out.contains(fc)); XCTAssertFalse(out.contains(msg))
        XCTAssertTrue(out.contains(#""<item-1>":{"n":1},"<item-2>":{"n":2}"#), out)
        XCTAssertTrue(out.contains(#""ref":"<item-1>""#), out)
        // Short or non-hex tokens are left alone.
        XCTAssertEqual(GoldenRedactor.redact(sse: "fc_abc call_zzzzzzzzzzzzzzzzzzzzzzzz", secrets: []),
                       "fc_abc call_zzzzzzzzzzzzzzzzzzzzzzzz")
    }

    func testLooksLeaky() {
        XCTAssertTrue(GoldenRedactor.looksLeaky("Authorization: Bearer abc"))
        XCTAssertTrue(GoldenRedactor.looksLeaky("eyJhbGciOi.eyJzdWIi.sig_-x"))
        XCTAssertTrue(GoldenRedactor.looksLeaky("a@b.com"))
        XCTAssertTrue(GoldenRedactor.looksLeaky(#"a\u0040b.com"#))
        XCTAssertFalse(GoldenRedactor.looksLeaky(#"data: {"type":"response.completed"}"#))
    }
}
