import Foundation

/// How the connection loop treats an `.away` from the reachability monitor.
/// (Copied from the app's `Centipede/AwayPolicy.swift`, which goes when the
/// app moves onto the hub.)
public enum AwayPolicy {
    /// An `.away` this soon after a network path change is put down to it.
    public static let pathChangeWindow: Duration = .seconds(5)
    /// Pause before re-probing an `.away` that may be one slow probe. The
    /// hub uses `Hub.Timing.confirm` (same default).
    public static let confirmDelay: Duration = .seconds(5)

    /// Whether to re-probe before tearing the session down. Only a connected
    /// session hit by a periodic probe gets a second look: one probe over its
    /// 2 s budget must not drop a working session for a minute. With nothing
    /// connected, or right after the network changed (laptop woke on another
    /// network), go away at once.
    public static func confirmBeforeTeardown(clientConnected: Bool, sinceLastPathChange: Duration?) -> Bool {
        confirmBeforeTeardown(clientConnected: clientConnected, sinceLastPathChange: sinceLastPathChange,
                              window: pathChangeWindow)
    }

    /// Same, with the path-change window given (`Hub.Timing.pathChangeWindow`).
    public static func confirmBeforeTeardown(clientConnected: Bool, sinceLastPathChange: Duration?, window: Duration) -> Bool {
        guard clientConnected else { return false }
        guard let since = sinceLastPathChange else { return true }
        return since > window
    }
}

/// Remembers when the network path last changed. Fed from NWPathMonitor's
/// queue, read from the hub.
public final class PathChangeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var last: ContinuousClock.Instant?
    private let now: @Sendable () -> ContinuousClock.Instant

    /// `now` is the hub's clock (`Hub.Timing.now`), so tests can move it.
    public init(now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }) {
        self.now = now
    }

    public func mark() {
        let t = now()
        lock.withLock { last = t }
    }

    /// Time since the last path change; nil before the first.
    public func sinceLast() -> Duration? {
        let t = now()
        return lock.withLock { last.map { t - $0 } }
    }

    /// Passes `changes` through unchanged, marking the time of each element
    /// and calling `onChange` (from the path monitor's context) for each.
    public func observing(
        _ changes: AsyncStream<Bool>,
        onChange: (@Sendable () -> Void)? = nil
    ) -> AsyncStream<Bool> {
        AsyncStream { continuation in
            let task = Task { [self] in
                for await satisfied in changes {
                    mark()
                    onChange?()
                    continuation.yield(satisfied)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
