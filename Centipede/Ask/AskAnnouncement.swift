import AppKit
import CentipedeAsk
import CentipedeHub

/// What VoiceOver says when Ask mode's phase changes: the reply, or the
/// built first line when a pick failed (as the screen shows), or the
/// failure's heading, when an ask ends, "Stopped" for a stop, and the plan's
/// buttons when one starts waiting. Once per transition: the countdown
/// isn't a phase change, and the same phase or the same plan back says
/// nothing. Sending, Cancel and the ready screen aren't news.
enum AskAnnouncement {
    static func text(from old: AskModel.Phase, to new: AskModel.Phase) -> String? {
        guard old != new else { return nil }
        switch new {
        case .ready, .running:
            return nil
        case .answered(let result, let exchange):
            if case .answered = old { return nil }
            return finished(result, exchange)
        case .failed(let message, _, _, _):
            if case .failed = old { return nil }
            return AskExchangeView.failureHeading(message)
        case .pending(let result, _):
            if case .pending(let before, _) = old, before.pending?.id == result.pending?.id { return nil }
            return planReady(result.pending)
        }
    }

    /// An ask (or a confirmed plan) that ended. After Play / Queue instead
    /// the exchange's reply is the model's sentence from before the hold, so
    /// the result's own message follows it when it says something else
    /// (alone for `noneRan`: the old reply would read as success).
    static func finished(_ result: AskResult, _ exchange: AskExchange) -> String {
        let message = result.message.flatMap { $0.isEmpty ? nil : $0 }
        // A pick failed: the screen's built first line, then our own note.
        if let outcome = AskExchangeView.outcome(result) {
            guard let note = AskExchangeView.ownNote(result, outcome: outcome) else { return outcome }
            return joined(outcome, note == AskWording.stopped ? "Stopped" : note)
        }
        if message == AskWording.stopped { return "Stopped" }
        // Cancelled elsewhere (the CLI): done, nothing said, every pick dropped.
        if message == nil, !result.actions.isEmpty, result.actions.allSatisfy({ $0.state == .dropped }) {
            return "Cancelled"
        }
        if message == AskWording.noneRan { return AskWording.noneRan }
        let reply = exchange.reply.flatMap { $0.isEmpty ? nil : $0 }
        switch (reply, message) {
        case let (reply?, message?) where reply != message: return "\(reply) \(message)"
        case let (reply?, _): return reply
        case let (nil, message?): return message
        case (nil, nil): return "Done"
        }
    }

    /// "Plan ready: Play now, Queue instead or Cancel", with the labels
    /// `AskPlanButtons` shows for this plan.
    static func planReady(_ plan: AskPending?) -> String {
        let primary = AskExchangeView.primaryLabel(hasPlay: plan?.hasPlay ?? false)
        let cancel = AskPlanButtons.cancelLabel
        if plan?.canQueue == true { return "Plan ready: \(primary), \(AskPlanButtons.queueLabel) or \(cancel)" }
        return "Plan ready: \(primary) or \(cancel)"
    }

    /// Two sentences as one: a period between them unless the first already ends one.
    static func joined(_ first: String, _ second: String) -> String {
        guard let last = first.last, !".?!…".contains(last) else { return "\(first) \(second)" }
        return "\(first). \(second)"
    }

    /// Posts `text` as a high-priority VoiceOver announcement.
    @MainActor
    static func post(_ text: String) {
        guard let app = NSApp else { return }
        NSAccessibility.post(element: app, notification: .announcementRequested, userInfo: [
            .announcement: text,
            .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }
}
