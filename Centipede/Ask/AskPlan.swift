import Foundation
import CentipedeAsk
import CentipedeHub

/// What a waiting plan says around its lines: the lead, what Queue instead
/// does (centipede-am1) and the expiry countdown (centipede-064). Pure, so
/// it is tested without a view.
enum AskPlan {
    /// Above the plan's lines (centipede-kh3).
    static let lead = "Waiting for your OK"
    /// Pick rows shown before "and N more".
    static let rowCap = 5
    /// The countdown shows from this many seconds left.
    static let countdownFrom = 30

    /// What Queue instead does with this plan (centipede-am1), for the
    /// button's help tag and VoiceOver hint: "Queues “A Love Supreme” after
    /// this track instead of playing it now. Still sets the volume to 40."
    /// It runs `AskPlan.queued()` in the kit: a play is queued after the
    /// current track, a radio is skipped, the rest still runs. Read from
    /// each line's lead (its `parts`), else the line. Nil when nothing plays now.
    static func queueInsteadHelp(_ plan: AskPending) -> String? {
        let parts = plan.parts.flatMap { $0.count == plan.lines.count ? $0 : nil }
        var plays: [String] = [], radios = 0, volume: String?
        for (i, line) in plan.lines.enumerated() {
            let lead = parts?[i].lead ?? line
            if lead == "Play" || lead.hasPrefix("Play ") {
                plays.append(parts?[i].title.map { "“\($0)”" } ?? quoted(parts?[i].subject ?? line) ?? "it")
            } else if lead.hasPrefix("Start radio from") {
                radios += 1
            } else if line.hasPrefix(volumePrefix) {
                volume = String(line.dropFirst(volumePrefix.count))
            }
        }
        guard let first = plays.first else { return nil }
        var sentences = [plays.count == 1
            ? "Queues \(first) after this track instead of playing it now."
            : "Queues \(plays.count) after this track instead of playing them now."]
        if radios == 1 { sentences.append("Skips the radio.") }
        if radios > 1 { sentences.append("Skips the \(radios) radios.") }
        if let volume { sentences.append("Still sets the volume to \(volume).") }
        return sentences.joined(separator: " ")
    }

    private static let volumePrefix = "Set the volume to "

    /// The first “…” in `text`, quotes included.
    private static func quoted(_ text: String) -> String? {
        guard let open = text.firstIndex(of: "“"),
              let close = text[text.index(after: open)...].firstIndex(of: "”") else { return nil }
        return String(text[open...close])
    }

    /// Whole seconds left before a plan shown at `shownAt` expires, rounded
    /// up, never below 0.
    static func secondsLeft(shownAt: Date, expiresInSec: Int, now: Date) -> Int {
        let left = Double(expiresInSec) - now.timeIntervalSince(shownAt)
        return max(0, Int(left.rounded(.up)))
    }

    /// The Cancel button's label: "Cancel (0:24)" once `countdownFrom`
    /// seconds or fewer are left (the countdown lives on the button it
    /// stands for, so it never squeezes beside the fixed-size buttons),
    /// else "Cancel": above 30 s, with no clock, and at 0.
    static func cancelLabel(secondsLeft: Int?) -> String {
        let base = AskPlanButtons.cancelLabel
        guard let secondsLeft, secondsLeft > 0, secondsLeft <= countdownFrom else { return base }
        return "\(base) (\(secondsLeft / 60):" + String(format: "%02d", secondsLeft % 60) + ")"
    }

    /// At 0 the plan has expired: `expiredText` shows by the buttons until
    /// the expiry clears it.
    static func isExpired(secondsLeft: Int?) -> Bool { secondsLeft.map { $0 <= 0 } ?? false }
    static let expiredText = "Expired"

    /// A reply containing the ask may add this many words and still be an echo.
    static let echoExtraWords = 3

    /// The reply only echoes the ask ("A long evening of Coltrane." under
    /// "Play a long evening of Coltrane"), so a waiting plan hides it:
    /// compared lowercased, letters, digits and spaces only, whitespace
    /// collapsed, as whole words. The reply is inside the ask, or the ask
    /// inside a reply that adds at most `echoExtraWords` words ("I couldn't
    /// find Kind of Blue, so…" says more). A reply with no words says
    /// nothing; an ask with no words is echoed by nothing.
    static func replyEchoesAsk(_ reply: String, ask: String) -> Bool {
        let r = normalised(reply), a = normalised(ask)
        if r.isEmpty { return true }
        if a.isEmpty { return false }
        let pr = " \(r) ", pa = " \(a) "
        if pa.contains(pr) { return true }
        return pr.contains(pa) && words(r) - words(a) <= echoExtraWords
    }

    private static func words(_ normalised: String) -> Int {
        normalised.split(separator: " ").count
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
