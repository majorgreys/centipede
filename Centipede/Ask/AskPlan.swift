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

    /// "Play 1 now, then queue 24" for a plan longer than `rowCap` lines, from
    /// each line's lead (its `parts`), else the line itself. Nil for a short
    /// plan, or when any line is something it can't count (volume, older
    /// wording): a wrong total is worse than none.
    static func summary(_ plan: AskPending) -> String? {
        guard plan.lines.count > rowCap else { return nil }
        let parts = plan.parts.flatMap { $0.count == plan.lines.count ? $0 : nil }
        var play = 0, queue = 0, radio = 0
        for (i, line) in plan.lines.enumerated() {
            let text = parts?[i].lead ?? line
            if text == "Play" || text.hasPrefix("Play ") {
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
        if radio == 1 { pieces.append("start radio") }
        if radio > 1 { pieces.append("start \(radio) radios") }
        // A sequence: "A, then B"; "A, B, then C".
        let joined = pieces.count > 1
            ? pieces.dropLast().joined(separator: ", ") + ", then " + pieces.last!
            : pieces.joined()
        return joined.prefix(1).uppercased() + joined.dropFirst()
    }

    /// Whole seconds left before a plan shown at `shownAt` expires, rounded
    /// up, never below 0.
    static func secondsLeft(shownAt: Date, expiresInSec: Int, now: Date) -> Int {
        let left = Double(expiresInSec) - now.timeIntervalSince(shownAt)
        return max(0, Int(left.rounded(.up)))
    }

    /// "Cancels in 0:24" (what happens at 0, beside the Cancel button)
    /// once `countdownFrom` seconds or fewer are left, "Expired" at 0
    /// (until the expiry clears the plan); nil before.
    static func countdown(secondsLeft: Int) -> String? {
        guard secondsLeft <= countdownFrom else { return nil }
        guard secondsLeft > 0 else { return "Expired" }
        return "Cancels in \(secondsLeft / 60):" + String(format: "%02d", secondsLeft % 60)
    }
    /// The countdown turns `.primary` for this many seconds before 0.
    static let urgentFrom = 10

    /// The last `urgentFrom` seconds: the countdown is `.primary`, not
    /// `.secondary`. Not at 0 ("Expired" is past urging).
    static func countdownIsUrgent(secondsLeft: Int) -> Bool {
        secondsLeft > 0 && secondsLeft <= urgentFrom
    }

    /// The reply only echoes the ask ("A long evening of Coltrane." under
    /// "Play a long evening of Coltrane"), so a waiting plan hides it:
    /// compared lowercased, letters, digits and spaces only, whitespace
    /// collapsed, either containing the other. A reply with no words says
    /// nothing; an ask with no words is echoed by nothing.
    static func replyEchoesAsk(_ reply: String, ask: String) -> Bool {
        let r = normalised(reply), a = normalised(ask)
        if r.isEmpty { return true }
        if a.isEmpty { return false }
        return r.contains(a) || a.contains(r)
    }

    private static func normalised(_ text: String) -> String {
        let kept = String(String.UnicodeScalarView(text.lowercased().unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0)
        }))
        return kept.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// How long a plan is on screen before Return can confirm it.
    static let armDelay: TimeInterval = 0.75

    /// Return may confirm the plan: it has been on screen `armDelay` and no
    /// draft is kept (typing meant for a follow-up), so a Return that was
    /// for the field never confirms a plan the user hasn't read. Clicks are
    /// never gated.
    static func armed(shownAt: Date?, now: Date, draft: String) -> Bool {
        guard let shownAt else { return false }
        return now.timeIntervalSince(shownAt) >= armDelay
            && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
