import XCTest
@testable import CentipedeAsk

final class GoldenRedactorTests: XCTestCase {
    func testRedactsSecretsIdsEncryptedContentAndEmail() {
        let sse = """
        event: response.created
        data: {"type":"response.created","response":{"id":"resp_abc123","note":"tok_SECRET.part"}}

        data: {"type":"response.output_item.added","item":{"id":"rs_777","type":"reasoning","encrypted_content":"AAAA+/=="}}

        data: {"type":"response.output_item.done","item":{"id":"fc_1","call_id":"call_XYZ","name":"now_playing"}}

        data: {"type":"response.completed","response":{"id":"resp_abc123","user":"me@example.com","refresh":"rt_REFRESH"},"item":{"id":"rs_777","call_id":"call_XYZ"}}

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
}
