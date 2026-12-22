import XCTest
import CentipedeCore
import OpenAIResponses
import OpenAIMock
@testable import CentipedeAsk

final class ChatGPTProviderRequestTests: ProviderTestCase {
    private func send(_ r: TurnRequest) async throws -> RecordedRequest {
        server.on("POST", "/v1/responses", .sse([Self.completedEmpty]))
        _ = try await provider.turn(r)
        return try XCTUnwrap(server.requests("/v1/responses").last)
    }

    private func object(_ r: RecordedRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: r.body) as? [String: Any])
    }

    func testRequestShapeIsExact() async throws {
        let r = try await send(request())
        XCTAssertEqual(r.method, "POST")
        XCTAssertEqual(r.headers["authorization"], "Bearer \(token)")
        XCTAssertEqual(r.headers["content-type"], "application/json")
        XCTAssertEqual(r.headers["accept"], "text/event-stream")
        let o = try object(r)
        XCTAssertEqual(Set(o.keys), ["input", "instructions", "model", "store", "stream", "tools"])
        XCTAssertEqual(o["store"] as? Bool, false)
        XCTAssertEqual(o["stream"] as? Bool, true)
        XCTAssertEqual(o["model"] as? String, "gpt-test")
        XCTAssertEqual(o["instructions"] as? String, "be brief")
        let tools = try XCTUnwrap(o["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.count, 1)
        XCTAssertEqual(tools[0]["type"] as? String, "namespace")
        XCTAssertEqual(tools[0]["name"] as? String, "centipede")
        let inner = try XCTUnwrap(tools[0]["tools"] as? [[String: Any]])
        XCTAssertEqual(inner[0]["type"] as? String, "function")
        XCTAssertEqual(inner[0]["name"] as? String, "now_playing")
        XCTAssertEqual(inner[0]["strict"] as? Bool, true)
        let forbidden = ["background", "conversation", "max_output_tokens", "max_tool_calls", "metadata",
                         "moderation", "multi_agent", "prompt", "prompt_cache_retention", "safety_identifier",
                         "temperature", "top_logprobs", "top_p", "truncation", "user", "previous_response_id"]
        XCTAssertTrue(Set(forbidden).isDisjoint(with: o.keys))
        XCTAssertNil(r.headers["openai-organization"])
        XCTAssertNil(r.headers["openai-project"])
    }

    func testEnvironmentIsIgnored() async throws {
        let before = try object(try await send(request()))
        for k in ["OPENAI_API_KEY", "OPENAI_BASE_URL", "OPENAI_LOG", "OPENAI_ORG_ID"] { setenv(k, "bogus-\(k)", 1) }
        defer { for k in ["OPENAI_API_KEY", "OPENAI_BASE_URL", "OPENAI_LOG", "OPENAI_ORG_ID"] { unsetenv(k) } }
        let r = try await send(request())
        let all = server.requests("/v1/responses")
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(r.headers["authorization"], "Bearer \(token)")
        XCTAssertEqual(Set(try object(all[1]).keys), Set(before.keys))
        XCTAssertNil(all[1].headers["openai-organization"])
    }

    func testReasoningOptionsEncodeOnlyWhenSet() async throws {
        let o = try object(try await send(request(effort: "low", encrypted: true, parallel: false)))
        XCTAssertEqual(Set(o.keys), ["input", "instructions", "model", "store", "stream", "tools",
                                     "reasoning", "include", "parallel_tool_calls"])
        XCTAssertEqual((o["reasoning"] as? [String: Any])?["effort"] as? String, "low")
        XCTAssertEqual(o["include"] as? [String], ["reasoning.encrypted_content"])
        XCTAssertEqual(o["parallel_tool_calls"] as? Bool, false)
    }

    func test_toolChoiceEncodedWhenSet() async throws {
        var r = request()
        r.toolChoice = .string("required")
        let o = try object(try await send(r))
        XCTAssertEqual(o["tool_choice"] as? String, "required")
    }

    func test_toolChoiceOmittedWhenNil() async throws {
        let o = try object(try await send(request()))
        XCTAssertNil(o["tool_choice"])
    }

    func testPassthroughReasoningIsResentVerbatim() async throws {
        let item = JSONValue.object([
            "type": .string("reasoning"), "id": .string("rs_1"),
            "summary": .array([]), "encrypted_content": .string("abc=="),
        ])
        let o = try object(try await send(request(input: [.userText("hi"), .raw(item)])))
        let input = try XCTUnwrap(o["input"] as? [[String: Any]])
        XCTAssertEqual(input.count, 2)
        let raw = input[1]
        XCTAssertEqual(Set(raw.keys), ["type", "id", "summary", "encrypted_content"])
        XCTAssertEqual(raw["type"] as? String, "reasoning")
        XCTAssertEqual(raw["id"] as? String, "rs_1")
        XCTAssertEqual(raw["encrypted_content"] as? String, "abc==")
        XCTAssertEqual((raw["summary"] as? [Any])?.count, 0)
    }
}
