import SwiftUI
import CentipedeAsk
import CentipedeHub

// MARK: - AskExchangeView

/// Ask mode's exchange: the ready prompt, or the last ask as a chat bubble
/// with its finished steps and the current step (orb and shimmering line)
/// while it runs; once it has finished, the reply and what it did (no step
/// log), the plan waiting for Play, or a failure.
/// The plan's buttons are `AskPlanButtons`, which `AskModeView` keeps
/// outside the scrolling exchange.
struct AskExchangeView: View {
    let phase: AskModel.Phase
    var onOpenSettings: () -> Void = {}

    static let usageURL = URL(string: "https://chatgpt.com/settings/usage")!
    static let examples = ["“queue something calmer”", "“play another record by this artist”"]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, PopoverSize.padding)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .ready:
            ready
        case .running(let exchange):
            bubble(exchange.text)
            steps(exchange.trail.done)
            // After Play / Queue instead the reply stays above "Playing…".
            if let reply = exchange.reply, !reply.isEmpty {
                replyText(reply)
            }
            if let current = exchange.trail.current {
                HStack(spacing: 7) {
                    AskOrb(size: 9, pulsing: true)
                        .accessibilityIdentifier("ask.orb")
                    ShimmerText(current)
                        .font(.system(size: 12))
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("ask.current")
            }
        case .answered(let result, let exchange):
            // Finished: the steps were progress, and progress is over (centipede-yv5).
            bubble(exchange.text)
            let lone = Self.loneRan(result, exchange: exchange)
            replyAndNote(result: result, exchange: exchange, done: lone)
            if !lone {
                actions(result.actions, prefix: "ask.action")
            }
        case .pending(let result, let exchange):
            bubble(exchange.text)
            steps(exchange.trail.done)
            replyAndNote(result: result, exchange: exchange)
            pending(result)
        case .failed(let message, let code, let exchange, let ran):
            // No ticked steps: they would read as partial success (centipede-tbe).
            if let exchange {
                bubble(exchange.text)
            }
            failure(message)
            // What ran before it (a refused Play), past tense as elsewhere.
            if !ran.isEmpty {
                actions(ran, prefix: "ask.action")
            }
            if code == .planLimit {
                Link(Self.usageLinkTitle, destination: Self.usageURL)
                    .font(.system(size: 12))
                    .padding(.leading, AskActionStyle.indent)
            }
            if let code, Self.fixIsInSettings(code) {
                Button("Settings…", action: onOpenSettings)
                    .buttonStyle(.link)
                    .font(.system(size: 12))
                    .padding(.leading, AskActionStyle.indent)
                    .accessibilityIdentifier("ask.settings")
            }
        }
    }

    static let failedHeading = "Couldn't complete your ask"
    static let usageLinkTitle = "View ChatGPT usage"

    /// The reply: the exchange's, else the result's message when nothing was published.
    static func reply(_ result: AskResult, _ exchange: AskExchange) -> String? {
        exchange.reply.flatMap { $0.isEmpty ? nil : $0 } ?? result.message.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// One action, it ran, with nothing more to say (no detail, no note), and
    /// a reply to say it: the reply carries the green check and the row goes,
    /// so the same fact isn't on screen twice.
    static func loneRan(_ result: AskResult, exchange: AskExchange) -> Bool {
        guard result.actions.count == 1, let action = result.actions.first, action.state == .ran,
              action.detail?.isEmpty ?? true, let reply = reply(result, exchange) else { return false }
        let message = result.message.flatMap { $0.isEmpty ? nil : $0 }
        // A stopped ask lists what ran: a check on "Stopped." would read as done.
        guard message != AskWording.stopped else { return false }
        return message == nil || message == reply
    }

    /// Failures the user fixes in Settings → Ask (the ChatGPT account).
    static func fixIsInSettings(_ code: AskErrorCode) -> Bool {
        code == .notSignedIn || code == .notEligible
    }

    // MARK: Pieces

    private var ready: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("What should we play?")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
            ForEach(Self.examples, id: \.self) { example in
                Text(example)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.primary.opacity(0.55))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ask.ready")
    }

    private func bubble(_ text: String) -> some View {
        HStack {
            Spacer(minLength: 40)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(AskOrb.core.opacity(0.16)))
                .accessibilityIdentifier("ask.bubble")
        }
    }

    @ViewBuilder
    private func steps(_ lines: [String]) -> some View {
        ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: "checkmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color.primary.opacity(0.45))
                    .accessibilityHidden(true)
                Text(line)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.primary.opacity(0.60))
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("ask.step.\(i)")
        }
    }

    /// The reply (the exchange's, else the result's message when nothing was
    /// published), then a result message that says something else (e.g.
    /// "None of the steps ran.").
    /// `done`: the reply leads with the ran check (see `loneRan`).
    @ViewBuilder
    private func replyAndNote(result: AskResult, exchange: AskExchange, done: Bool = false) -> some View {
        let message = result.message.flatMap { $0.isEmpty ? nil : $0 }
        let reply = Self.reply(result, exchange)
        if let reply {
            if done {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: AskActionStyle.symbol(.ran))
                        .font(.system(size: 10))
                        .foregroundStyle(AskActionStyle.tint(.ran))
                        .accessibilityLabel(AskActionStyle.label(.ran))
                        .accessibilityIdentifier("ask.replyCheck")
                    replyText(reply)
                }
            } else {
                replyText(reply)
            }
        }
        if let message, message != reply {
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(Color.primary.opacity(0.60))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("ask.note")
        }
    }

    /// The reply outranks the action rows under it: 13 pt against 12.
    private func replyText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("ask.reply")
    }

    /// A failure: an orange warning and the heading, the message under it.
    private func failure(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: AskActionStyle.symbol(.failed))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(AskActionStyle.tint(.failed))
                    .accessibilityLabel(AskActionStyle.label(.failed))
                Text(Self.failedHeading)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("ask.failed")
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, AskActionStyle.indent)
                .accessibilityIdentifier("ask.failedMessage")
        }
    }

    /// The actions in groups (`AskActionGroup`): a shared lead said once,
    /// pick failures gathered at the end. Rows keep `<prefix>.<index>`.
    private func actions(_ list: [AskAction], prefix: String) -> some View {
        let groups = AskActionGroup.groups(list)
        return VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(groups.enumerated()), id: \.offset) { g, group in
                switch group {
                case .line(let i, let action):
                    ActionRow(action: action)
                        .accessibilityIdentifier("\(prefix).\(i)")
                case .list(let state, let lead, let rows):
                    ActionList(state: state, lead: lead, rows: rows, prefix: prefix)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("\(prefix).group.\(g)")
                }
            }
        }
    }

    @ViewBuilder
    private func pending(_ result: AskResult) -> some View {
        // What already ran (or failed) before the hold, so the user sees it while deciding.
        let done = result.actions.filter { $0.state != .pending }
        if !done.isEmpty {
            actions(done, prefix: "ask.planDone")
        }
        // `AskModeView` scrolls here, so the plan starts at the top.
        Color.clear
            .frame(height: 0)
            .accessibilityIdentifier(AskModeView.planTopID)
            .id(AskModeView.planTopID)
        if let plan = result.pending {
            actions(AskActionGroup.planActions(plan), prefix: "ask.action")
        }
    }

    /// Decision 20: **Play** when the plan has a play call, else **Continue**.
    static func primaryLabel(hasPlay: Bool) -> String {
        hasPlay ? "Play" : "Continue"
    }
}

// MARK: - ActionRow

/// One line of a finished ask (or of the steps that ran before a plan was
/// held): what ran, failed (with why), or was dropped.
private struct ActionRow: View {
    let action: AskAction

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 10))
                .foregroundStyle(tint)
                .accessibilityLabel(stateLabel)
            VStack(alignment: .leading, spacing: 1) {
                Text(AskActionGroup.text(action))
                    .font(.system(size: 12))
                    .foregroundStyle(action.state == .dropped ? Color.primary.opacity(0.45) : .primary)
                    .strikethrough(action.state == .dropped)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = action.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.primary.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var symbol: String { AskActionStyle.symbol(action.state) }
    private var tint: Color { AskActionStyle.tint(action.state) }
    private var stateLabel: String { AskActionStyle.label(action.state) }
}

// MARK: - ActionList

/// A group of actions sharing a lead: the lead once with the state's icon,
/// then one indented row per subject (with its detail, if any).
private struct ActionList: View {
    let state: AskActionState
    let lead: String
    let rows: [AskActionGroup.Row]
    let prefix: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: AskActionStyle.symbol(state))
                    .font(.system(size: 10))
                    .foregroundStyle(AskActionStyle.tint(state))
                    .accessibilityLabel(AskActionStyle.label(state))
                Text(lead)
                    .font(.system(size: 12))
                    .foregroundStyle(state == .dropped ? Color.primary.opacity(0.45) : .primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            ForEach(rows, id: \.index) { row in
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.subject)
                        .font(.system(size: 12))
                        .foregroundStyle(state == .dropped ? Color.primary.opacity(0.45) : Color.primary.opacity(0.85))
                        .strikethrough(state == .dropped)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail = row.detail {
                        Text(detail)
                            .font(.system(size: 11))
                            .foregroundStyle(Color.primary.opacity(0.55))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.leading, AskActionStyle.indent)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("\(prefix).\(row.index)")
            }
        }
    }
}

// MARK: - AskActionStyle

/// An action state's icon, tint and accessibility label.
enum AskActionStyle {
    /// The icon's width plus the row's spacing, so subjects line up with the lead's text.
    static let indent: CGFloat = 16

    static func symbol(_ state: AskActionState) -> String {
        switch state {
        case .ran: return "checkmark.circle.fill"
        case .pending: return "pause.circle"
        case .failed: return "exclamationmark.circle"
        case .dropped: return "minus.circle"
        }
    }

    static func tint(_ state: AskActionState) -> Color {
        switch state {
        case .ran: return .green
        case .failed: return .orange
        case .pending, .dropped: return Color.primary.opacity(0.45)
        }
    }

    static func label(_ state: AskActionState) -> String {
        switch state {
        case .ran: return "Done"
        case .pending: return "Waiting"
        case .failed: return "Failed"
        case .dropped: return "Not run"
        }
    }
}

// MARK: - AskPlanButtons

/// Play / Queue instead / Cancel for a held plan, and the note after a
/// refused confirm. Outside the exchange's scroll, so a long plan never
/// pushes them out of view.
struct AskPlanButtons: View {
    let plan: AskPending?
    /// A confirm is in flight: the buttons are disabled.
    var confirming: Bool = false
    var confirmNote: String? = nil
    var onConfirm: (AskChoice) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button(action: { onConfirm(.run) }) {
                    Text(AskExchangeView.primaryLabel(hasPlay: plan?.hasPlay ?? false))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .accessibilityIdentifier("ask.play")
                if plan?.canQueue == true {
                    Button(action: { onConfirm(.queue) }) { Text("Queue instead") }
                        .controlSize(.small)
                        .accessibilityIdentifier("ask.queueInstead")
                }
                Spacer(minLength: 0)
                Button(action: { onConfirm(.cancel) }) { Text("Cancel") }
                    .controlSize(.small)
                    .accessibilityIdentifier("ask.cancel")
            }
            .disabled(confirming)
            if let confirmNote {
                Text(confirmNote)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("ask.confirmNote")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, PopoverSize.padding)
        .padding(.vertical, 8)
    }
}

// MARK: - Previews

private let previewExchange: AskExchange = {
    var trail = AskTrail()
    trail.toolStarted("search")
    trail.toolEnded("search")
    return AskExchange(text: "put Crescent on after this", trail: trail, reply: nil)
}()

#Preview("Ask exchange states") {
    ScrollView {
        VStack(spacing: 12) {
            AskExchangeView(phase: .ready)
            AskExchangeView(phase: .running(previewExchange))
            AskExchangeView(phase: .answered(AskResult(status: .done, message: "Queued “Crescent”.",
                                                       actions: [AskAction(state: .ran, line: "Queue “Crescent” after the current track",
                                                                          lead: "Queued after the current track",
                                                                          subject: "“Crescent”")]),
                                             previewExchange))
            AskExchangeView(phase: .pending(AskResult(status: .needsConfirmation, pending: AskPending(
                id: "p", lines: ["Play “A Love Supreme” now, replacing what's playing"], canQueue: true, expiresInSec: 120,
                hasPlay: true)), previewExchange))
            AskExchangeView(phase: .failed(AskWording.text(for: .planLimit), code: .planLimit, exchange: previewExchange))
        }
    }
    .frame(width: PopoverSize.width, height: 700)
}
