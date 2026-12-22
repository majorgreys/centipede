import Foundation
import os
import CentipedeCore
@testable import CentipedeAsk

/// An `AskProvider` that answers each turn from a script and records every
/// request it got. As a `ModelListing` it answers `models` and counts the calls.
final class ScriptedProvider: AskProvider, ModelListing, @unchecked Sendable {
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
        /// Waits at `gate` (ignoring cancellation) until it opens, then answers with `step`.
        indirect case wait(Gate, Step)
    }

    private struct State {
        var steps: [Step]
        var requests: [TurnRequest] = []
        /// Answered when the script runs out.
        var fallback: Step?
        var models: [ChatGPTModel] = [ChatGPTModel(slug: "gpt-test", displayName: "GPT Test")]
        var listModelsCalls = 0
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(_ steps: [Step], repeating fallback: Step? = nil) {
        lock = OSAllocatedUnfairLock(initialState: State(steps: steps, fallback: fallback))
    }

    var requests: [TurnRequest] { lock.withLock { $0.requests } }
    var listModelsCalls: Int { lock.withLock { $0.listModelsCalls } }
    var models: [ChatGPTModel] {
        get { lock.withLock { $0.models } }
        set { lock.withLock { $0.models = newValue } }
    }

    func listModels() async throws -> [ChatGPTModel] {
        lock.withLock { s in s.listModelsCalls += 1; return s.models }
    }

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
        case .wait(let gate, let next):
            await gate.pass()
            return try await answer(next)
        }
    }
}

/// A one-shot gate: `pass()` marks it reached and waits until `open()`.
/// The wait ignores cancellation, so a leaked cancellation shows up after it.
final class Gate: @unchecked Sendable {
    private struct State {
        var open = false
        var reached = false
        var passers: [CheckedContinuation<Void, Never>] = []
        var watchers: [CheckedContinuation<Void, Never>] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func pass() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let resume = lock.withLock { s -> (Bool, [CheckedContinuation<Void, Never>]) in
                s.reached = true
                let watchers = s.watchers
                s.watchers = []
                if s.open { return (true, watchers) }
                s.passers.append(c)
                return (false, watchers)
            }
            resume.1.forEach { $0.resume() }
            if resume.0 { c.resume() }
        }
    }

    /// Returns once something is waiting at (or went through) the gate.
    func reached() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let now = lock.withLock { s -> Bool in
                if s.reached { return true }
                s.watchers.append(c)
                return false
            }
            if now { c.resume() }
        }
    }

    func open() {
        let passers = lock.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.open = true
            defer { s.passers = [] }
            return s.passers
        }
        passers.forEach { $0.resume() }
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
