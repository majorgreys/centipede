import XCTest
import OpenAIResponses
import OpenAIMock
@testable import CentipedeAsk

/// Replays the redacted streams recorded from the live ChatGPT route (see
/// CentipedeAskSmoke --record) through `ChatGPTProvider.turn`. Goldens load
/// through `Bundle.module`, so the tests don't depend on the checkout path.
///
/// The mock frames each payload as `data: <json>`; the recorded `event:` lines
/// are dropped (the provider reads the `type` field of the data).
final class GoldenReplayTests: ProviderTestCase {
    /// The `data:` payloads of a recording, split into one array per
    /// response (a new one starts at each `response.created`).
    private func rounds(_ name: String) throws -> [[String]] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "sse", subdirectory: "Goldens"))
        let text = try String(contentsOf: url, encoding: .utf8)
        var out: [[String]] = []
        for block in text.components(separatedBy: "\n\n") {
            guard let line = block.split(separator: "\n").first(where: { $0.hasPrefix("data: ") }) else { continue }
            let payload = String(line.dropFirst(6))
            if payload.contains(#""type":"response.created""#) { out.append([]) }
            XCTAssertFalse(out.isEmpty, "\(name): data before response.created")
            out[out.count - 1].append(payload)
        }
        return out
    }

    private func replay(_ name: String, round: Int, chunkSize: Int?) async throws -> TurnResult {
        let payloads = try rounds(name)[round]
        server.on("POST", "/v1/responses", .sse(payloads, chunkSize: chunkSize))
        return try await provider.turn(request())
    }

    private let nowPlaying = [FunctionCall(callId: "", namespace: "centipede", name: "now_playing", arguments: "{}")]

    private func assertCall(_ r: TurnResult, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(r.calls.count, 1, file: file, line: line)
        XCTAssertEqual(r.calls.first?.name, "now_playing", file: file, line: line)
        XCTAssertEqual(r.calls.first?.namespace, "centipede", file: file, line: line)
        XCTAssertEqual(r.calls.first?.arguments, "{}", file: file, line: line)
        XCTAssertEqual(r.text, "", file: file, line: line)
        XCTAssertEqual(r.reasoning.count, 0, file: file, line: line)
    }

    func testRoundCounts() throws {
        XCTAssertEqual(try rounds("text").count, 1)
        for name in ["tool", "effort", "include", "parallel"] { XCTAssertEqual(try rounds(name).count, 2, name) }
    }

    func testTextReply() async throws {
        for chunk in [nil, 1] as [Int?] {
            let r = try await replay("text", round: 0, chunkSize: chunk)
            XCTAssertEqual(r.text, "ok", "chunk \(String(describing: chunk))")
            XCTAssertTrue(r.calls.isEmpty)
            XCTAssertEqual(r.reasoning.count, 0)
        }
    }

    func testToolRoundsForEveryProbe() async throws {
        for name in ["tool", "effort", "include", "parallel"] {
            for chunk in [nil, 1] as [Int?] {
                assertCall(try await replay(name, round: 0, chunkSize: chunk))
                let second = try await replay(name, round: 1, chunkSize: chunk)
                XCTAssertEqual(second.text, "Now playing: **Test** 🎵", "\(name) chunk \(String(describing: chunk))")
                XCTAssertTrue(second.calls.isEmpty, name)
                XCTAssertEqual(second.reasoning.count, 0, name)
            }
        }
    }
}
