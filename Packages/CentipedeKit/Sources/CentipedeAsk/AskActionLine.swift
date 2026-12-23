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
        case .playNow: return replacing ? "Play \(what) now, replacing what's playing" : "Play \(what)"
        case .queueNext: return "Queue \(what) after the current track"
        case .addToQueue: return "Add \(what) to the end of the queue"
        case .startRadio: return "Start radio from \(what)"
        }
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
            if replacing { return ran ? "Played, replacing what was playing" : "Play now, replacing what's playing" }
            return ran ? "Played" : "Play"
        case .queueNext: return ran ? "Queued after the current track" : "Queue after the current track"
        case .addToQueue: return ran ? "Added to the end of the queue" : "Add to the end of the queue"
        case .startRadio: return ran ? "Started radio from" : "Start radio from"
        }
    }

    public static func parts(_ pick: AskPick, replacing: Bool) -> AskLineParts {
        AskLineParts(lead: lead(pick.action, replacing: replacing, state: .pending), subject: subject(pick))
    }

    /// The pick's action, with `line`, `lead` and `subject`.
    public static func action(_ pick: AskPick, replacing: Bool, state: AskActionState,
                              detail: String? = nil) -> AskAction {
        AskAction(state: state, line: line(pick, replacing: replacing), detail: detail,
                  lead: lead(pick.action, replacing: replacing, state: state), subject: subject(pick))
    }

    /// A failed pick: lead "Not found" when Roon had no result for it.
    public static func failed(_ pick: AskPick, replacing: Bool, error: Error) -> AskAction {
        let hubError = error as? HubError
        let message = hubError?.message ?? error.localizedDescription
        guard hubError?.code == .notFound else {
            return action(pick, replacing: replacing, state: .failed, detail: message)
        }
        return AskAction(state: .failed, line: line(pick, replacing: replacing), detail: message,
                         lead: notFoundLead, subject: subject(pick))
    }
}
