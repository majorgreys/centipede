import Foundation
import os
import CentipedeCore
@testable import CentipedeAsk

/// An `AskProvider` that answers each turn from a script and records every
/// request it got.
final class ScriptedProvider: AskProvider, @unchecked Sendable {
    enum Step: Sendable {
        /// Tool calls (and optional reasoning items) for this turn.
        case calls([FunctionCall], reasoning: [JSONValue] = [])
        /// A closing turn with this text and no calls.
        case text(String)
        case fail(Error)
        /// Never answers (until cancelled).
        case hang
        /// Runs `action` first, then answers with `step`.
        indirect case after(@Sendable () -> Void, Step)
    }

    private struct State {
        var steps: [Step]
        var requests: [TurnRequest] = []
        /// Answered when the script runs out.
        var fallback: Step?
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(_ steps: [Step], repeating fallback: Step? = nil) {
        lock = OSAllocatedUnfairLock(initialState: State(steps: steps, fallback: fallback))
    }

    var requests: [TurnRequest] { lock.withLock { $0.requests } }

    func turn(_ request: TurnRequest) async throws -> TurnResult {
        let step = lock.withLock { s -> Step? in
            s.requests.append(request)
            return s.steps.isEmpty ? s.fallback : s.steps.removeFirst()
        }
        return try await answer(step ?? .text(""))
    }

    private func answer(_ step: Step) async throws -> TurnResult {
        switch step {
        case .calls(let calls, let reasoning):
            return TurnResult(text: "", calls: calls, reasoning: reasoning, requestId: nil)
        case .text(let text):
            return TurnResult(text: text, calls: [], reasoning: [], requestId: nil)
        case .fail(let error):
            throw error
        case .hang:
            try await Task.sleep(for: .seconds(3600))
            throw CancellationError()
        case .after(let action, let next):
            action()
            return try await answer(next)
        }
    }
}

private let callCounter = OSAllocatedUnfairLock(initialState: 0)

/// A call to `name` with `args` encoded as JSON (or `raw` arguments verbatim).
func call(_ name: String, _ args: [String: JSONValue] = [:], raw: String? = nil) -> FunctionCall {
    let id = callCounter.withLock { n -> Int in n += 1; return n }
    let text: String
    if let raw {
        text = raw
    } else {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        text = String(decoding: try! encoder.encode(JSONValue.object(args)), as: UTF8.self)
    }
    return FunctionCall(callId: "call_\(id)", namespace: "centipede", name: name, arguments: text)
}
