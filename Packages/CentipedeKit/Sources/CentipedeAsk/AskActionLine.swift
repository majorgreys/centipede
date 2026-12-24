import Foundation
import CentipedeHub

/// One line per pick, for the popover, the CLI and the HTTP API; and the
/// same line split into a lead (the action phrase) and a subject (what the
/// pick names), so the popover can say a shared action once.
public enum AskActionLine {
    /// The lead of a pick Roon had no result for.
    public static let notFoundLead = "Not found"

    /// `replacing` is for a held first pick that plays now over what's playing.
    public static func line(_ pick: AskPick, replacing: Bool) -> String {
        let what = subject(pick)
        switch pick.action {
        case .playNow: return replacing ? "Play \(what) now, replacing what’s playing" : "Play \(what)"
        case .queueNext: return "Queue \(what) after the current track"
        case .addToQueue: return "Add \(what) to the end of the queue"
        case .startRadio: return "Start radio from \(what)"
        }
    }

    /// A ran action's `line` in the past tense, for data without a lead
    /// (older builds, non-pick steps): `line` itself stays the plan's
    /// wording, which the CLI and the API print. A line it doesn't know is
    /// returned as is.
    public static func ranLine(_ line: String) -> String {
        // Older builds wrote a straight apostrophe.
        for replacingSuffix in [" now, replacing what’s playing", " now, replacing what's playing"]
        where line.hasPrefix("Play ") && line.hasSuffix(replacingSuffix) {
            return "Played " + line.dropFirst(5).dropLast(replacingSuffix.count) + ", replacing what was playing"
        }
        let verbs = [("Queue ", "Queued "), ("Add ", "Added "), ("Play ", "Played "),
                     ("Start radio from ", "Started radio from "), ("Set the volume to ", "Volume set to ")]
        for (now, past) in verbs where line.hasPrefix(now) {
            return past + line.dropFirst(now.count)
        }
        return line
    }

    /// A group's lead with its count after the verb: "Added 2 to the end of
    /// the queue". A lead that ends on its object ("Started radio from") is
    /// returned as is.
    public static func counted(_ lead: String, _ count: Int) -> String {
        counted(lead, count, by: nil)
    }

    /// `counted` with a shared artist said once, after the count: "Add 24
    /// by John Coltrane to the end of the queue" (centipede-4a1). A lead
    /// that can't take a count is returned as is (`takesCount`).
    public static func counted(_ lead: String, _ count: Int, by artist: String?) -> String {
        inserting("\(count)" + (artist.map { " by \($0)" } ?? ""), into: lead) ?? lead
    }

    /// "N of M" where a count goes: "Added 2 of 3 to the end of the queue"
    /// (centipede-8eu). Nil for a lead that can't take a count.
    public static func counted(_ lead: String, _ count: Int, of total: Int) -> String? {
        inserting("\(count) of \(total)", into: lead)
    }

    /// A lead that ends on its object ("Started radio from") has nowhere to
    /// put a count, or an artist.
    public static func takesCount(_ lead: String) -> Bool { !lead.hasSuffix(" from") }

    /// `phrase` after the lead's verb (its first word).
    private static func inserting(_ phrase: String, into lead: String) -> String? {
        guard takesCount(lead) else { return nil }
        guard let space = lead.firstIndex(where: { $0 == " " || $0 == "," }) else { return "\(lead) \(phrase)" }
        return "\(lead[..<space]) \(phrase)\(lead[space...])"
    }

    /// "“X” by Y", or "“X”" with no artist.
    public static func subject(_ pick: AskPick) -> String {
        "“\(pick.title)”" + (pick.artist.map { " by \($0)" } ?? "")
    }

    /// The action phrase: past tense for what ran, as planned otherwise.
    public static func lead(_ action: PlayAction, replacing: Bool, state: AskActionState) -> String {
        let ran = state == .ran
        switch action {
        case .playNow:
            if replacing { return ran ? "Played, replacing what was playing" : "Play now, replacing what’s playing" }
            return ran ? "Played" : "Play"
        case .queueNext: return ran ? "Queued after the current track" : "Queue after the current track"
        case .addToQueue: return ran ? "Added to the end of the queue" : "Add to the end of the queue"
        case .startRadio: return ran ? "Started radio from" : "Start radio from"
        }
    }

    public static func parts(_ pick: AskPick, replacing: Bool) -> AskLineParts {
        AskLineParts(lead: lead(pick.action, replacing: replacing, state: .pending), subject: subject(pick),
                     title: pick.title, artist: pick.artist)
    }

    /// The pick's action, with `line`, `lead`, `subject`, `title` and `artist`.
    public static func action(_ pick: AskPick, replacing: Bool, state: AskActionState,
                              detail: String? = nil) -> AskAction {
        action(pick, replacing: replacing, state: state, detail: detail,
               lead: lead(pick.action, replacing: replacing, state: state))
    }

    private static func action(_ pick: AskPick, replacing: Bool, state: AskActionState, detail: String?,
                               lead: String) -> AskAction {
        AskAction(state: state, line: line(pick, replacing: replacing), detail: detail, lead: lead,
                  subject: subject(pick), title: pick.title, artist: pick.artist)
    }

    /// A failed pick: lead "Not found" when Roon had no result for it.
    public static func failed(_ pick: AskPick, replacing: Bool, error: Error) -> AskAction {
        let hubError = error as? HubError
        let message = hubError?.message ?? error.localizedDescription
        guard hubError?.code == .notFound else {
            return action(pick, replacing: replacing, state: .failed, detail: message)
        }
        return action(pick, replacing: replacing, state: .failed, detail: message, lead: notFoundLead)
    }
}
