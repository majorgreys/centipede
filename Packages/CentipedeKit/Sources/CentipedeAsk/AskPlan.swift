import Foundation
import CentipedeHub

/// Picks held for the user: the first one would replace what's playing.
struct AskPlan: Sendable {
    var id: String
    var zone: String
    var picks: [AskPick]
    var createdAt: ContinuousClock.Instant
    /// The ask as it finished, shown again while the plan runs. In memory only.
    var exchange: AskExchange

    /// "Queue instead" is offered only when a pick plays now and isn't an
    /// artist: Roon only plays or starts radio from an artist, so a queued
    /// one would always fail (`AskChoose`).
    var canQueue: Bool { picks.contains { $0.action == .playNow && $0.kind != .artist } }

    /// The plan as "Queue instead" runs it: `play_now` becomes `queue_next`,
    /// `start_radio` is dropped.
    func queued() -> (run: [AskPick], dropped: [AskPick]) {
        var run: [AskPick] = []
        var dropped: [AskPick] = []
        for var pick in picks {
            switch pick.action {
            case .startRadio: dropped.append(pick)
            case .playNow: pick.action = .queueNext; run.append(pick)
            default: run.append(pick)
            }
        }
        return (run, dropped)
    }
}
