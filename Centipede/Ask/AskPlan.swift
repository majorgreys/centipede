import Foundation
import CentipedeAsk
import CentipedeHub

/// What a waiting plan says above and below its lines: the lead, a count
/// summary for a long plan (centipede-4z0) and the expiry countdown
/// (centipede-064). Pure, so it is tested without a view.
enum AskPlan {
    /// Above the plan's lines (centipede-kh3).
    static let lead = "Waiting for your OK"
    /// Pick rows shown before "and N more".
    static let rowCap = 5
    /// The countdown shows from this many seconds left.
    static let countdownFrom = 30

    /// "Play 1 now · queue 24" for a plan longer than `rowCap` lines, from
    /// each line's lead (its `parts`), else the line itself. Nil for a short
    /// plan, or when any line is something it can't count (volume, older
    /// wording): a wrong total is worse than none.
    static func summary(_ plan: AskPending) -> String? {
        guard plan.lines.count > rowCap else { return nil }
        let parts = plan.parts.flatMap { $0.count == plan.lines.count ? $0 : nil }
        var play = 0, queue = 0, radio = 0
        for (i, line) in plan.lines.enumerated() {
            let text = parts?[i].lead ?? line
            if text.hasPrefix("Play") {
                play += 1
            } else if text.hasPrefix("Queue ") || text.hasPrefix("Add ") {
                queue += 1
            } else if text.hasPrefix("Start radio from") {
                radio += 1
            } else {
                return nil
            }
        }
        var pieces: [String] = []
        if play > 0 { pieces.append("play \(play) now") }
        if queue > 0 { pieces.append("queue \(queue)") }
        if radio > 0 { pieces.append("start \(radio) radio") }
        let joined = pieces.joined(separator: " · ")
        return joined.prefix(1).uppercased() + joined.dropFirst()
    }

    /// Whole seconds left before a plan shown at `shownAt` expires, rounded
    /// up, never below 0.
    static func secondsLeft(shownAt: Date, expiresInSec: Int, now: Date) -> Int {
        let left = Double(expiresInSec) - now.timeIntervalSince(shownAt)
        return max(0, Int(left.rounded(.up)))
    }

    /// "Expires in 0:24" once `countdownFrom` seconds or fewer are left; nil before.
    static func countdown(secondsLeft: Int) -> String? {
        guard secondsLeft <= countdownFrom else { return nil }
        let s = max(0, secondsLeft)
        return "Expires in \(s / 60):" + String(format: "%02d", s % 60)
    }
}
