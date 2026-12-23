import Foundation

/// The lines an ask shows while it runs: the steps it has finished and the
/// one it is on. Fixed wording only, never tool arguments or output.
public struct AskTrail: Sendable, Equatable {
    /// Finished lines, in order, past tense, consecutive duplicates merged.
    public private(set) var done: [String] = []
    /// The line being worked on; nil once the ask has finished.
    public private(set) var current: String?
    /// A confirmed plan is running (after Play or Queue instead), which Stop
    /// leaves alone.
    public private(set) var isConfirming = false

    public static let thinking = "Thinking…"
    public static let choosing = "Choosing what to play…"
    public static let playing = "Playing…"
    public static let queueing = "Queueing…"

    public init() {
        current = Self.thinking
    }

    /// The line shown while the tool `name` runs.
    public static func line(forTool name: String) -> String {
        switch name {
        case "search": return "Searching Roon"
        case "library_artist", "library_album": return "Looking in your library"
        case "library_random": return "Picking from your library"
        case "recent_history": return "Checking what you've played"
        case "list_playlists": return "Reading your playlists"
        case _ where name.hasPrefix("listens_"): return "Checking your listening stats"
        default: return "Looking something up"
        }
    }

    /// The line once the tool `name` has finished: the same step, done.
    public static func doneLine(forTool name: String) -> String {
        switch name {
        case "search": return "Searched Roon"
        case "library_artist", "library_album": return "Looked in your library"
        case "library_random": return "Picked from your library"
        case "recent_history": return "Checked what you've played"
        case "list_playlists": return "Read your playlists"
        case _ where name.hasPrefix("listens_"): return "Checked your listening stats"
        default: return "Looked something up"
        }
    }

    /// A tool with the same line as the last finished one picks that line up again.
    public mutating func toolStarted(_ name: String) {
        if done.last == Self.doneLine(forTool: name) { done.removeLast() }
        current = Self.line(forTool: name)
    }

    /// The finished step goes into `done` in the past tense (`doneLine`).
    public mutating func toolEnded(_ name: String) {
        guard current == Self.line(forTool: name) else { return }
        done.append(Self.doneLine(forTool: name))
        current = Self.thinking
    }

    public mutating func choosing() {
        current = Self.choosing
    }


    public mutating func confirming(queue: Bool) {
        current = queue ? Self.queueing : Self.playing
        isConfirming = true
    }

    public mutating func finish() {
        current = nil
    }
}

/// One ask as the popover shows it: the text, its trail and the reply.
/// In memory only.
public struct AskExchange: Sendable, Equatable {
    public var text: String
    public var trail: AskTrail
    public var reply: String?

    public init(text: String, trail: AskTrail, reply: String?) {
        self.text = text; self.trail = trail; self.reply = reply
    }
}

/// A step the ask loop reports as it runs.
public enum AskLoopStep: Sendable, Equatable {
    case toolStarted(String)
    case toolEnded(String)
    case choosing
}
