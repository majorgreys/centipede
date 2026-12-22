import Foundation
import CentipedeCore
import CentipedeTools

/// A held plan waiting for the user: the calls the confirm rule held back,
/// with the ask's own snapshot, volume ledger and titles, so running it judges
/// and describes the calls exactly as the ask did.
struct AskPlan: Sendable {
    var id: String
    var zone: String
    var calls: [HeldCall]
    var createdAt: ContinuousClock.Instant
    var snapshot: ZoneSnapshot
    var ledger: VolumeLedger
    var titles: AskTitles
    /// The ask text, shown again while the plan runs. In memory only.
    var text: String

    /// "Queue instead" is offered only when the plan has a `play_now` play.
    var canQueue: Bool {
        calls.contains { Self.playAction($0) == "play_now" }
    }

    /// The plan holds a call that starts playback now, so the popover's
    /// primary button reads Play (Decision 20): a `play`/`play_browse_item`
    /// with `play_now` or `start_radio`, or `play_from_queue` (it starts a
    /// chosen track). Queue-only plays (`queue_next`, `add_to_queue`) don't.
    var hasPlay: Bool {
        calls.contains { call in
            if call.name == "play_from_queue" { return true }
            let action = Self.playAction(call)
            return action == "play_now" || action == "start_radio"
        }
    }

    /// The plan as "Queue instead" runs it (Decision 3): every `queue_next`
    /// play (converted from `play_now` or held as one) first, as one group in
    /// reverse order; then the other calls in planned order. `start_radio`
    /// plays and every other call that interrupts (judged against the ask's
    /// snapshot and ledger) are dropped, in planned order.
    func queued() -> (run: [HeldCall], dropped: [HeldCall]) {
        var group: [HeldCall] = []
        var others: [HeldCall] = []
        var dropped: [HeldCall] = []
        for call in calls {
            switch Self.playAction(call) {
            case "play_now", "queue_next":
                var args = call.args
                args["action"] = .string("queue_next")
                let line = AskActionLine.describe(call.name, args, titles: titles, interruptsPlaying: false,
                                                  snapshot: snapshot)
                group.append(HeldCall(name: call.name, args: args, line: line, kind: .change))
            case "start_radio":
                dropped.append(call)
            default:
                if AskToolsLegacy.kind(call.name, call.args, in: snapshot, ledger: ledger) == .interrupt {
                    dropped.append(call)
                } else {
                    others.append(call)
                }
            }
        }
        return (group.reversed() + others, dropped)
    }

    /// The action of a `play`/`play_browse_item` call (`play_now` when not
    /// given, as the tools default); nil for any other tool.
    static func playAction(_ call: HeldCall) -> String? {
        guard call.name == "play" || call.name == "play_browse_item" else { return nil }
        return call.args["action"]?.stringValue ?? "play_now"
    }
}
