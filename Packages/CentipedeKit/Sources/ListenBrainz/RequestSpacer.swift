import Foundation

/// Keeps calls at least `interval` apart. ListenBrainz asks clients for no
/// more than one request per second; the hub owns one spacer and hands it to
/// every client it makes, since it builds a client per request.
public actor RequestSpacer {
    private let interval: TimeInterval
    private var next: Date = .distantPast

    public init(interval: TimeInterval) {
        self.interval = interval
    }

    /// Returns once this caller's slot has come. Slots are reserved before
    /// sleeping, so concurrent callers queue up instead of all waking at once.
    public func wait() async {
        let now = Date()
        let slot = max(now, next)
        next = slot.addingTimeInterval(interval)
        let delay = slot.timeIntervalSince(now)
        if delay > 0 {
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
    }
}
