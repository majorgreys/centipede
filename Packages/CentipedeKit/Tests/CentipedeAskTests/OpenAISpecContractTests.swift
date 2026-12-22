import XCTest
import CentipedeCore
import OpenAIResponses

/// Layer 3: the exact bytes `ChatGPTProvider` sends (a `ResponsesRequest`
/// through `JSONEncoder`, as in `turn`) are posted to a Steady mock built from
/// OpenAI's pinned OpenAPI spec (scripts/openai-spec-mock.sh). Steady answers
/// with `x-steady-request-valid` and `x-steady-error-count`; a valid request
/// has `true` and `0`. Skipped unless OPENAI_SPEC_MOCK_URL is set (make
/// openai-contract). Plan-only constraints stay covered by the layer 1 tests.
final class OpenAISpecContractTests: XCTestCase {
    private var base: URL!

    override func setUpWithError() throws {
        guard let raw = ProcessInfo.processInfo.environment["OPENAI_SPEC_MOCK_URL"], !raw.isEmpty,
              let url = URL(string: raw)
        else { throw XCTSkip("OPENAI_SPEC_MOCK_URL is not set (see make openai-contract)") }
        base = url
    }

    // MARK: fixtures

    private let tools: [Tool] = [.namespace(
        name: "centipede", description: "Roon controls",
        tools: [FunctionTool(
            name: "now_playing", description: "What is playing",
            parameters: .object([
                "type": .string("object"),
                "properties": .object(["zone": .object(["type": .string("string")])]),
                "required": .array([.string("zone")]),
                "additionalProperties": .bool(false),
            ]))])]

    private func request(input: [InputItem] = [.userText("hi")], reasoning: Reasoning? = nil,
                         include: [String]? = nil, parallel: Bool? = nil) -> ResponsesRequest {
        ResponsesRequest(model: "gpt-test", instructions: "be brief", input: input, tools: tools,
                         reasoning: reasoning, include: include, parallelToolCalls: parallel)
    }

    private struct Verdict {
        let status: Int
        let valid: Bool
        let errorCount: Int
        let headers: [String: String]
    }

    private func post(_ body: Data) async throws -> Verdict {
        var r = URLRequest(url: base.appendingPathComponent("responses"))
        r.httpMethod = "POST"
        r.timeoutInterval = 15
        r.httpBody = body
        r.setValue("Bearer contract-test", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let (_, response) = try await URLSession(configuration: .ephemeral).data(for: r)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        var headers: [String: String] = [:]
        for (k, v) in http.allHeaderFields { headers["\(k)".lowercased()] = "\(v)" }
        return Verdict(
            status: http.statusCode,
            valid: headers["x-steady-request-valid"] == "true",
            errorCount: Int(headers["x-steady-error-count"] ?? "") ?? -1,
            headers: headers)
    }

    private func assertAccepted(_ body: Data, _ what: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        let v = try await post(body)
        let detail = v.headers.filter { $0.key.hasPrefix("x-steady-error-") }
            .sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
        XCTAssertNotNil(v.headers["x-steady-request-valid"], "\(what): not a Steady response (status \(v.status))", file: file, line: line)
        XCTAssertEqual(v.status, 200, "\(what): \(detail)", file: file, line: line)
        XCTAssertTrue(v.valid, "\(what): \(detail)", file: file, line: line)
        XCTAssertEqual(v.errorCount, 0, "\(what): \(detail)", file: file, line: line)
    }

    // MARK: valid requests

    func testBaseRequestMatchesSpec() async throws {
        try await assertAccepted(try JSONEncoder().encode(request()), "base request")
    }

    func testReasoningOptionsMatchSpec() async throws {
        let body = try JSONEncoder().encode(
            request(reasoning: Reasoning(effort: "low"), include: ["reasoning.encrypted_content"], parallel: false))
        try await assertAccepted(body, "reasoning options")
    }

    /// The settings every ask turn sends.
    func testAskTurnSettingsMatchSpec() async throws {
        var r = request(reasoning: Reasoning(effort: "low"), include: ["reasoning.encrypted_content"], parallel: true)
        r.toolChoice = .string("required")
        try await assertAccepted(try JSONEncoder().encode(r), "ask turn settings")
    }

    func testTwoRoundRequestMatchesSpec() async throws {
        let reasoning = JSONValue.object([
            "type": .string("reasoning"), "id": .string("rs_1"),
            "summary": .array([]), "encrypted_content": .string("abc=="),
        ])
        let input: [InputItem] = [
            .userText("what is playing in the kitchen?"),
            .raw(reasoning),
            .functionCall(callId: "call_1", namespace: "centipede", name: "now_playing", arguments: #"{"zone":"Kitchen"}"#),
            .functionCallOutput(callId: "call_1", output: #"{"title":"So What"}"#),
        ]
        try await assertAccepted(try JSONEncoder().encode(request(input: input)), "two-round request")
    }

    // MARK: the check has teeth

    func testWrongTypeForModelIsRejected() async throws {
        var o = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request())) as? [String: Any])
        o["model"] = 5  // the spec has no required fields here, so break a type
        let v = try await post(try JSONSerialization.data(withJSONObject: o))
        XCTAssertNotNil(v.headers["x-steady-request-valid"])
        XCTAssertFalse(v.valid)
        XCTAssertGreaterThan(v.errorCount, 0)
    }

    func testBogusInputItemIsReported() async throws {
        let bogus = JSONValue.object(["type": .string("not_an_item_type")])
        let v = try await post(try JSONEncoder().encode(request(input: [.userText("hi"), .raw(bogus)])))
        XCTAssertNotNil(v.headers["x-steady-request-valid"])
        XCTAssertGreaterThan(v.errorCount, 0, "a bogus input item must be reported")
    }
}
