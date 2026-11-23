import Foundation
import os

/// Multicast fan-out: every subscriber gets its own `AsyncStream` with a
/// buffer of `bufferSize` that keeps the newest values, so a subscriber that
/// stops reading only loses its own oldest values and `publish` never blocks
/// or waits on anyone.
///
/// With `replayLatest`, a new subscriber first receives the most recent
/// published value (if any). Registration and replay happen under the same
/// lock as `publish`, so a subscriber never sees a stale value after a newer
/// one.
public final class EventBus<T: Sendable>: Sendable {
    public static var bufferSize: Int { 64 }

    private struct State: Sendable {
        var subscribers: [UInt64: AsyncStream<T>.Continuation] = [:]
        var nextId: UInt64 = 0
        var latest: T?
        var finished = false
    }

    private let replayLatest: Bool
    private let state = OSAllocatedUnfairLock(initialState: State())

    public init(replayLatest: Bool = false) {
        self.replayLatest = replayLatest
    }

    public func subscribe() -> AsyncStream<T> {
        let (stream, continuation) = AsyncStream<T>.makeStream(bufferingPolicy: .bufferingNewest(Self.bufferSize))
        let id: UInt64? = state.withLock { s in
            if s.finished {
                continuation.finish()
                return nil
            }
            let id = s.nextId
            s.nextId &+= 1
            s.subscribers[id] = continuation
            if replayLatest, let latest = s.latest { continuation.yield(latest) }
            return id
        }
        if let id {
            continuation.onTermination = { [weak self] _ in
                self?.state.withLock { _ = $0.subscribers.removeValue(forKey: id) }
            }
        }
        return stream
    }

    public func publish(_ value: T) {
        state.withLock { s in
            guard !s.finished else { return }
            if replayLatest { s.latest = value }
            for c in s.subscribers.values { c.yield(value) }
        }
    }

    /// Ends every current stream; later subscribers get an empty stream.
    public func finish() {
        let subs = state.withLock { s -> [AsyncStream<T>.Continuation] in
            s.finished = true
            defer { s.subscribers.removeAll() }
            return Array(s.subscribers.values)
        }
        for c in subs { c.finish() }
    }

    var subscriberCount: Int { state.withLock { $0.subscribers.count } }
}
