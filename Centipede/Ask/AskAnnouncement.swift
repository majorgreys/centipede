import AppKit
import CentipedeHub

/// What VoiceOver says when Ask mode's phase changes: the reply (or the
/// failure's reason) when an ask ends, "Stopped" for a stop, and the plan's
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
            if result.message == AskWording.stopped { return "Stopped" }
            return AskExchangeView.reply(result, exchange) ?? "Done"
        case .failed(let message, _, _, _):
            if case .failed = old { return nil }
            return message
        case .pending(let result, _):
            if case .pending(let before, _) = old, before.pending?.id == result.pending?.id { return nil }
            return planReady(result.pending)
        }
    }

    /// "Plan ready: Play now, Queue instead or Cancel", with the labels
    /// `AskPlanButtons` shows for this plan.
    static func planReady(_ plan: AskPending?) -> String {
        let primary = AskExchangeView.primaryLabel(hasPlay: plan?.hasPlay ?? false)
        if plan?.canQueue == true { return "Plan ready: \(primary), Queue instead or Cancel" }
        return "Plan ready: \(primary) or Cancel"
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
