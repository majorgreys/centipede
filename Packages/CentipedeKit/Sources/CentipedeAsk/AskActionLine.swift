import Foundation
import CentipedeHub

/// One line per pick, for the popover, the CLI and the HTTP API.
public enum AskActionLine {
    /// `replacing` is for a held first pick that plays now over what's playing.
    public static func line(_ pick: AskPick, replacing: Bool) -> String {
        let what = "“\(pick.title)”" + (pick.artist.map { " by \($0)" } ?? "")
        switch pick.action {
        case .playNow: return replacing ? "Play \(what) now, replacing what's playing" : "Play \(what)"
        case .queueNext: return "Queue \(what) after the current track"
        case .addToQueue: return "Add \(what) to the end of the queue"
        case .startRadio: return "Start radio from \(what)"
        }
    }
}
