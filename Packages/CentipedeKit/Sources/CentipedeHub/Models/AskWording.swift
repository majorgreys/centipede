import Foundation

/// What the popover and the CLI say for each ask failure. Our own wording
/// uses curly apostrophes (’), like the curly quotes around titles.
public enum AskWording {
    public static func text(for code: AskErrorCode) -> String {
        switch code {
        case .notSignedIn: return "Sign in with ChatGPT in Settings to ask."
        case .planUnavailable: return "ChatGPT plan use isn’t available right now."
        case .planLimit: return "You’ve hit your ChatGPT plan’s usage limit."
        case .notEligible: return "This ChatGPT account can’t be used for asks."
        case .unsupported: return "ChatGPT couldn’t handle that request."
        case .network: return "Couldn’t reach OpenAI. Check your connection."
        case .timeout: return "That took too long. Try again."
        case .model: return "ChatGPT’s answer couldn’t be used. Try again."
        }
    }

    public static let busy = "Another ask is still running."
    /// The ask ended without the model choosing anything it could say.
    public static let noPick = "Nothing to play for that."

    /// A plan step whose hub call was sent but hadn't answered when the plan’s time ran out.
    public static let noAnswerInTime = "No answer in time; it may still happen."
    /// A plan step never started because the plan’s time ran out.
    public static let outOfTime = "Ran out of time."
    /// The message of a confirmed plan in which no step ran and none may still land.
    public static let noneRan = "None of the steps ran."
    /// "Done 2 of 3.": how many of the steps ran, when one failed; "Done 0 of
    /// 3." when none ran but one may still land (centipede-2yy).
    public static func done(_ ran: Int, of total: Int) -> String { "Done \(ran) of \(total)." }

    /// The message of an ask the user stopped, and a plan step that never
    /// started because of the stop.
    public static let stopped = "Stopped."
    /// A plan step whose hub call was sent but hadn't answered when the user stopped the ask.
    public static let stoppedInFlight = "Stopped; it may still happen."
}
