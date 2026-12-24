import Foundation
import os

/// How `firstOutcome(within:_:)` ended.
enum FirstOutcome<T: Sendable>: Sendable {
    case finished(Result<T, Error>)
    case timedOut
    case cancelled
}

/// Runs `work` and returns as soon as it finishes, `deadline` passes, or the
/// calling task is cancelled, whichever comes first. Unlike a task group it
/// never waits for `work` to stop: work stuck in a continuation that ignores
/// cancellation (a socket read) is cancelled and left behind, so the caller
/// must also unblock it (for HQPlayer, by disconnecting).
func firstOutcome<T: Sendable>(
    within deadline: Duration,
    _ work: @escaping @Sendable () async throws -> T
) async -> FirstOutcome<T> {
    if Task.isCancelled { return .cancelled }
    let gate = OutcomeGate<T>()
    return await withTaskCancellationHandler {
        await withCheckedContinuation { (cont: CheckedContinuation<FirstOutcome<T>, Never>) in
            gate.install(cont)
            let worker = Task {
                let result: Result<T, Error>
                do {
                    // The race may already be over (the caller was cancelled
                    // before this task started); don't start the work then.
                    if gate.isFinished { throw CancellationError() }
                    result = .success(try await work())
                } catch { result = .failure(error) }
                gate.finish(.finished(result))
            }
            let timer = Task {
                try? await Task.sleep(for: deadline)
                if !Task.isCancelled { gate.finish(.timedOut) }
            }
            gate.onFinish { worker.cancel(); timer.cancel() }
        }
    } onCancel: {
        gate.finish(.cancelled)
    }
}

/// Resumes its continuation once, with the first outcome reported; an outcome
/// reported before the continuation is installed (cancellation) is kept.
private final class OutcomeGate<T: Sendable>: @unchecked Sendable {
    private struct State {
        var cont: CheckedContinuation<FirstOutcome<T>, Never>?
        var outcome: FirstOutcome<T>?
        var cleanup: (@Sendable () -> Void)?
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    var isFinished: Bool { state.withLock { $0.outcome != nil } }

    func install(_ cont: CheckedContinuation<FirstOutcome<T>, Never>) {
        let early: FirstOutcome<T>? = state.withLock { s in
            if let outcome = s.outcome { return outcome }
            s.cont = cont
            return nil
        }
        if let early { cont.resume(returning: early) }
    }

    func onFinish(_ cleanup: @escaping @Sendable () -> Void) {
        let runNow = state.withLock { s -> Bool in
            if s.outcome != nil { return true }
            s.cleanup = cleanup
            return false
        }
        if runNow { cleanup() }
    }

    func finish(_ outcome: FirstOutcome<T>) {
        let (cont, cleanup) = state.withLock { s -> (CheckedContinuation<FirstOutcome<T>, Never>?, (@Sendable () -> Void)?) in
            guard s.outcome == nil else { return (nil, nil) }
            s.outcome = outcome
            let c = s.cont
            s.cont = nil
            let cl = s.cleanup
            s.cleanup = nil
            return (c, cl)
        }
        cont?.resume(returning: outcome)
        cleanup?()
    }
}
