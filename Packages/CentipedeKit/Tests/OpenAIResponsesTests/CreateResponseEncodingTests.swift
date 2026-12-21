import XCTest
import CentipedeCore
@testable import OpenAIResponses

final class CreateResponseEncodingTests: XCTestCase {
    private func encode(_ r: ResponsesRequest) throws -> [String: Any] {
        let data = try JSONEncoder().encode(r)
        return try JSONSerialization.jsonObject(with: data) as! [String: Any]
    }

    private func equal(_ a: Any?, _ b: [String: Any]) -> Bool {
        guard let a = a as? [String: Any] else { return false }
        return NSDictionary(dictionary: a).isEqual(to: b)
    }

    func testNamespaceToolRequestEncodesExactly() throws {
        let params: JSONValue = .object([
            "type": .string("object"),
            "properties": .object([:]),
            "additionalProperties": .bool(false),
        ])
        let req = ResponsesRequest(
            model: "test-model", instructions: "be brief",
            input: [.userText("hi"), .functionCallOutput(callId: "call_1", output: "{}")],
            tools: [.namespace(name: "centipede", description: "Roon controls", tools: [
                FunctionTool(name: "now_playing", description: "What's playing", parameters: params)
            ])])
        let json = try encode(req)
        XCTAssertEqual(Set(json.keys), ["instructions", "input", "model", "store", "stream", "tools"])
        XCTAssertEqual(json["store"] as? Bool, false)
        XCTAssertEqual(json["stream"] as? Bool, true)
        let tools = json["tools"] as! [[String: Any]]
        XCTAssertEqual(tools[0]["type"] as? String, "namespace")
        XCTAssertEqual(tools[0]["name"] as? String, "centipede")
        XCTAssertEqual(tools[0]["description"] as? String, "Roon controls")
        let inner = (tools[0]["tools"] as! [[String: Any]])[0]
        XCTAssertTrue(equal(inner, [
            "type": "function", "name": "now_playing", "description": "What's playing",
            "parameters": ["type": "object", "properties": [String: Any](), "additionalProperties": false],
            "strict": true,
        ]))
        let input = json["input"] as! [[String: Any]]
        XCTAssertTrue(equal(input[0], [
            "type": "message", "role": "user",
            "content": [["type": "input_text", "text": "hi"]],
        ]))
        XCTAssertTrue(equal(input[1], ["type": "function_call_output", "call_id": "call_1", "output": "{}"]))
    }

    func testOptionalFieldsEncodeOnlyWhenSet() throws {
        var req = ResponsesRequest(model: "m", instructions: "i", input: [], tools: [])
        XCTAssertNil(try encode(req)["reasoning"])
        req.reasoning = Reasoning(effort: "low")
        req.include = ["reasoning.encrypted_content"]
        req.parallelToolCalls = false
        let json = try encode(req)
        XCTAssertTrue(equal(json["reasoning"], ["effort": "low"]))
        XCTAssertEqual(json["include"] as? [String], ["reasoning.encrypted_content"])
        XCTAssertEqual(json["parallel_tool_calls"] as? Bool, false)
    }

    func testFunctionCallEncodesNamespaceOnlyWhenSet() throws {
        let a = try encode(ResponsesRequest(model: "m", instructions: "i", input: [
            .functionCall(callId: "c", namespace: nil, name: "n", arguments: "{}")], tools: []))
        let b = try encode(ResponsesRequest(model: "m", instructions: "i", input: [
            .functionCall(callId: "c", namespace: "ns", name: "n", arguments: "{}")], tools: []))
        XCTAssertTrue(equal((a["input"] as! [Any])[0],
            ["type": "function_call", "call_id": "c", "name": "n", "arguments": "{}"]))
        XCTAssertTrue(equal((b["input"] as! [Any])[0],
            ["type": "function_call", "call_id": "c", "namespace": "ns", "name": "n", "arguments": "{}"]))
    }

    func testRawItemRoundTripsVerbatim() throws {
        let text = #"{"type":"reasoning","id":"rs_1","encrypted_content":"abc","summary":[]}"#
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        XCTAssertEqual(value["id"]?.stringValue, "rs_1")
        let json = try encode(ResponsesRequest(model: "m", instructions: "i", input: [.raw(value)], tools: []))
        let expected = try JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any]
        XCTAssertTrue(equal((json["input"] as! [Any])[0], expected))
    }

    func testJSONValueIntegersStayIntegers() throws {
        let v = try JSONDecoder().decode(JSONValue.self, from: Data(#"{"n": 3}"#.utf8))
        let out = String(decoding: try JSONEncoder().encode(v), as: UTF8.self)
        XCTAssertEqual(out, #"{"n":3}"#)
    }
}
