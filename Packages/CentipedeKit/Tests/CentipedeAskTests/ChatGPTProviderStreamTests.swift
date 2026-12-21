import XCTest
import OpenAIResponses
import OpenAIMock
@testable import CentipedeAsk

final class ChatGPTProviderStreamTests: ProviderTestCase {
    private func delta(_ s: String) -> String { #"{"type":"response.output_text.delta","delta":"\#(s)"}"# }

    private func assertThrows(_ expected: ChatGPTError, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await provider.turn(request())
            XCTFail("expected \(expected)", file: file, line: line)
        } catch let e as ChatGPTError {
            XCTAssertEqual(e, expected, file: file, line: line)
        } catch {
            XCTFail("unexpected \(error)", file: file, line: line)
        }
    }

    func testTextAndFunctionCall() async throws {
        let completed = #"""
        {"type":"response.completed","response":{"output":[
          {"type":"reasoning","id":"rs_1","summary":[]},
          {"type":"function_call","call_id":"call_1","namespace":"centipede","name":"now_playing","arguments":"{}"}]}}
        """#.replacingOccurrences(of: "\n", with: "")
        server.on("POST", "/v1/responses", .sse([delta("Hel"), delta("lo"), completed]))
        let r = try await provider.turn(request())
        XCTAssertEqual(r.text, "Hello")
        XCTAssertEqual(r.calls, [FunctionCall(callId: "call_1", namespace: "centipede", name: "now_playing", arguments: "{}")])
        XCTAssertEqual(r.reasoning.count, 1)
        XCTAssertEqual(r.reasoning[0]["id"]?.stringValue, "rs_1")
    }

    func testStreamTapReceivesRawSSE() async throws {
        server.on("POST", "/v1/responses", .sse([Self.completedEmpty]))
        let box = TapBox()
        let tapped = ChatGPTProvider(auth: provider.auth, endpoints: provider.endpoints,
                                     streamTap: { box.text = $0 })
        _ = try await tapped.turn(request())
        XCTAssertTrue(box.text.contains("response.completed"))
    }

    func testTextFromCompletedMessageWhenNoDeltas() async throws {
        let completed = #"{"type":"response.completed","response":{"output":[{"type":"message","content":[{"type":"output_text","text":"Hi there"}]}]}}"#
        server.on("POST", "/v1/responses", .sse([completed]))
        let r = try await provider.turn(request())
        XCTAssertEqual(r.text, "Hi there")
    }

    func testChunkedFramesAcrossWrites() async throws {
        server.on("POST", "/v1/responses", .sse([delta("Hel"), delta("lo"), Self.completedEmpty], chunkSize: 5))
        let r = try await provider.turn(request())
        XCTAssertEqual(r.text, "Hello")
    }

    func testStreamWithoutCompletedIsInterrupted() async {
        server.on("POST", "/v1/responses", .sse([delta("Hel")], terminate: false))
        await assertThrows(.streamInterrupted)
    }

    func testCleanEndWithoutCompletedIsInterrupted() async {
        server.on("POST", "/v1/responses", .sse([delta("Hel")]))
        await assertThrows(.streamInterrupted)
    }

    func testLateUsageLimitFailure() async {
        let failed = #"{"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded","message":"m"}}}"#
        server.on("POST", "/v1/responses", .sse([delta("a"), delta("b"), failed]))
        await assertThrows(.streamFailed(code: "subscription_sharing_usage_limit_exceeded"))
    }

    func testIncomplete() async {
        server.on("POST", "/v1/responses", .sse([delta("a"), #"{"type":"response.incomplete","response":{}}"#]))
        await assertThrows(.streamIncomplete)
    }

    func testErrorEvent() async {
        server.on("POST", "/v1/responses", .sse([#"{"type":"error","code":"server_error","message":"x"}"#]))
        await assertThrows(.streamFailed(code: "server_error"))
    }

    func testInvalidFrame() async {
        server.on("POST", "/v1/responses", .sse(["not json"]))
        await assertThrows(.invalidStream)
    }

    func testUnknownEventsIgnored() async throws {
        server.on("POST", "/v1/responses", .sse([
            #"{"type":"response.reasoning_summary.delta","delta":"x"}"#,
            #"{"type":"response.future_thing","foo":1}"#,
            delta("ok"), Self.completedEmpty]))
        let r = try await provider.turn(request())
        XCTAssertEqual(r.text, "ok")
    }

    func testStatusTable() async {
        let cases: [(Int, String, String?)] = [
            (429, "subscription_sharing_usage_limit_exceeded", nil),
            (403, "subscription_sharing_user_not_eligible", nil),
            (403, "subscription_sharing_route_not_supported", nil),
            (403, "chatpass_v2_scope_not_authorized", nil),
            (400, "subscription_sharing_unsupported_capability", "tools"),
            (401, "subscription_sharing_invalid_user", nil),
            (503, "subscription_sharing_usage_unavailable", nil),
        ]
        for (status, code, param) in cases {
            server.on("POST", "/v1/responses", .json(
                status: status,
                .object(["error": .object(["code": .string(code), "param": param.map { .string($0) } ?? .null])]),
                headers: ["x-request-id": "req_1"]))
            let before = server.requests("/v1/responses").count
            await assertThrows(.api(status: status, code: code, param: param, requestId: "req_1"))
            XCTAssertEqual(server.requests("/v1/responses").count, before + 1, "no retry for \(code)")
        }
    }

    func testDetailBodiesAreAdmission() async {
        for status in [401, 403, 503] {
            server.on("POST", "/v1/responses", .json(status: status, .object(["detail": .string("x")])))
            await assertThrows(.admission(status))
        }
        server.on("POST", "/v1/responses", .text(status: 403, ""))
        await assertThrows(.admission(403))
        server.on("POST", "/v1/responses", .text(status: 503, "<html>nope</html>"))
        await assertThrows(.admission(503))
    }

    func testOtherStatusWithoutStructuredError() async {
        server.on("POST", "/v1/responses", .json(status: 500, .object(["x": .number(1)]), headers: ["x-request-id": "r9"]))
        await assertThrows(.api(status: 500, code: nil, param: nil, requestId: "r9"))
    }

    func testRedirectRefused() async {
        server.on("POST", "/v1/responses", .redirect(to: server.baseURL.appendingPathComponent("elsewhere").absoluteString))
        server.on("POST", "/elsewhere", .sse([Self.completedEmpty]))
        await assertThrows(.api(status: 302, code: nil, param: nil, requestId: nil))
        XCTAssertEqual(server.requests("/elsewhere").count, 0)
    }

    func testListModelsKeepsListVisibleInOrder() async throws {
        server.on("GET", "/v1/models", .json(status: 200, .object(["models": .array([
            .object(["slug": .string("b"), "display_name": .string("B"), "visibility": .string("list"), "extra": .number(1)]),
            .object(["slug": .string("hidden"), "display_name": .string("H"), "visibility": .string("hide")]),
            .object(["display_name": .string("no slug"), "visibility": .string("list")]),
            .object(["slug": .string("a"), "display_name": .string("A"), "visibility": .string("list")]),
        ])])))
        let models = try await provider.listModels()
        XCTAssertEqual(models, [ChatGPTModel(slug: "b", displayName: "B"), ChatGPTModel(slug: "a", displayName: "A")])
        XCTAssertEqual(server.requests("/v1/models")[0].headers["authorization"], "Bearer \(token)")
    }

    func testListModelsMapsErrors() async {
        server.on("GET", "/v1/models", .json(status: 401, .object(["detail": .string("x")])))
        do { _ = try await provider.listModels(); XCTFail() } catch { XCTAssertEqual(error as? ChatGPTError, .admission(401)) }
    }

    func testCancelMidStream() async throws {
        server.on("POST", "/v1/responses", .sse([delta("a"), delta("b"), delta("c"), Self.completedEmpty], chunkSize: 20, delayMs: 300))
        let task = Task { try await provider.turn(request()) }
        try await Task.sleep(for: .milliseconds(400))
        task.cancel()
        do { _ = try await task.value; XCTFail("expected cancellation") }
        catch is CancellationError {}
        catch { XCTFail("unexpected \(error)") }
    }
}

private final class TapBox: @unchecked Sendable { var text = "" }
