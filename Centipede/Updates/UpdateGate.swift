import Foundation
import RoonKit

/// Decides whether Sparkle may talk to the update feed. Pure logic, no
/// Sparkle import, so the fixture host (and its unit tests) compile it too.
///
/// Update checks run only while the Roon Core answers: away from the Core's
/// network (a laptop on the road) the app stays quiet and makes no update
/// traffic at all.
/// Every state but `.reachable` blocks, including `.unknown` at launch and
/// after sleep or a network change (`invalidate()`).
///
/// Background checks need more than `.reachable`: Sparkle's own timer runs
/// on wall time, so a check that fell due during sleep fires right after
/// wake, before any probe has run, while the last answer is still a stale
/// `.reachable`. So background checks go through only when the app started
/// them itself, right after a fresh `.reachable` probe
/// (`allowNextBackgroundCheck()`, a one-shot allowance).
final class UpdateGate {
    enum CheckKind {
        /// "Check for Updates…".
        case user
        /// Anything Sparkle runs without the user: its scheduled timer, or a
        /// `checkForUpdatesInBackground()` the app started.
        case background
    }

    /// How long an allowance stays good. Sparkle reaches the delegate a
    /// runloop hop or two after `checkForUpdatesInBackground()`; anything
    /// much later is not the check the allowance was for.
    static let allowanceWindow: TimeInterval = 60

    var reachability: Reachability = .unknown
    /// When the gate last let a check through.
    var lastCheck: Date?
    private var backgroundAllowance: Date?

    /// A user check may go ahead.
    func mayCheck() -> Bool {
        reachability == .reachable
    }

    /// Called by Sparkle's delegate for every check. A background check uses
    /// up the allowance whether or not it goes through.
    func mayPerform(_ kind: CheckKind, now: Date = Date()) -> Bool {
        switch kind {
        case .user:
            return mayCheck()
        case .background:
            let allowance = backgroundAllowance
            backgroundAllowance = nil
            guard let allowance, mayCheck() else { return false }
            return now.timeIntervalSince(allowance) <= Self.allowanceWindow
        }
    }

    /// The app is about to call `checkForUpdatesInBackground()` after a fresh
    /// `.reachable` probe.
    func allowNextBackgroundCheck(now: Date = Date()) {
        backgroundAllowance = now
    }

    /// The last answer is stale (sleep, network change): block until the
    /// next probe answers.
    func invalidate() {
        reachability = .unknown
        backgroundAllowance = nil
    }

    /// A check is overdue (or none has ever gone through).
    func shouldCatchUp(now: Date, interval: TimeInterval) -> Bool {
        guard let lastCheck else { return true }
        return now.timeIntervalSince(lastCheck) >= interval
    }
}
