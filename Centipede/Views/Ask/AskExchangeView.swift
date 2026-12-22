import SwiftUI
import CentipedeAsk
import CentipedeHub

// MARK: - AskExchangeView

/// Ask mode's exchange: the ready prompt, or the last ask as a chat bubble
/// with its finished steps, the current step (orb and shimmering line), the
/// reply and its action lines, the plan waiting for Play, or a failure.
struct AskExchangeView: View {
    let phase: AskModel.Phase
    /// A confirm is in flight: the plan's buttons are disabled.
    var confirming: Bool = false
    /// Under the plan's buttons after a refused confirm.
    var confirmNote: String? = nil
    var onConfirm: (AskChoice) -> Void = { _ in }
    var onDone: () -> Void = {}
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
            bubble(exchange.text)
            steps(exchange.trail.done)
            replyAndNote(result: result, exchange: exchange)
            actions(result.actions.enumerated().map { $0 }, prefix: "ask.action")
            doneButton
        case .pending(let result, let exchange):
            bubble(exchange.text)
            steps(exchange.trail.done)
            replyAndNote(result: result, exchange: exchange)
            pending(result)
        case .failed(let message, let code, let exchange):
            if let exchange {
                bubble(exchange.text)
                steps(exchange.trail.done)
            }
            replyText(message)
            if code == .planLimit {
                Link("Usage", destination: Self.usageURL)
                    .font(.system(size: 12))
            }
            if let code, Self.fixIsInSettings(code) {
                Button("Settings…", action: onOpenSettings)
                    .buttonStyle(.link)
                    .font(.system(size: 12))
                    .accessibilityIdentifier("ask.settings")
            }
            doneButton
        }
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
    @ViewBuilder
    private func replyAndNote(result: AskResult, exchange: AskExchange) -> some View {
        let message = result.message.flatMap { $0.isEmpty ? nil : $0 }
        let reply = exchange.reply.flatMap { $0.isEmpty ? nil : $0 } ?? message
        if let reply {
            replyText(reply)
        }
        if let message, message != reply {
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(Color.primary.opacity(0.60))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("ask.note")
        }
    }

    private func replyText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12.5))
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("ask.reply")
    }

    private func actions(_ list: [(offset: Int, element: AskAction)], prefix: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(list, id: \.offset) { i, action in
                ActionRow(action: action)
                    .accessibilityIdentifier("\(prefix).\(i)")
            }
        }
    }

    private var doneButton: some View {
        HStack {
            Spacer(minLength: 0)
            Button(action: onDone) { Text("Done") }
                .controlSize(.small)
                .accessibilityIdentifier("ask.done")
        }
    }

    @ViewBuilder
    private func pending(_ result: AskResult) -> some View {
        let plan = result.pending
        let lines = plan?.lines ?? []
        // What already ran (or failed) before the hold, so the user sees it while deciding.
        let done = result.actions.filter { $0.state != .pending }
        if !done.isEmpty {
            actions(done.enumerated().map { $0 }, prefix: "ask.planDone")
        }
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "pause.circle")
                        .font(.system(size: 10))
                        .foregroundStyle(Color.primary.opacity(0.45))
                    Text(line)
                        .font(.system(size: 12))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("ask.action.\(i)")
            }
        }
        HStack(spacing: 8) {
            Button(action: { onConfirm(.run) }) {
                Text(Self.primaryLabel(hasPlay: plan?.hasPlay ?? false))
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
                Text(action.line)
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

    private var symbol: String {
        switch action.state {
        case .ran: return "checkmark.circle"
        case .pending: return "pause.circle"
        case .failed: return "exclamationmark.circle"
        case .dropped: return "minus.circle"
        }
    }

    private var tint: Color {
        switch action.state {
        case .failed: return .orange
        default: return Color.primary.opacity(0.45)
        }
    }

    private var stateLabel: String {
        switch action.state {
        case .ran: return "Done"
        case .pending: return "Waiting"
        case .failed: return "Failed"
        case .dropped: return "Not run"
        }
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
                                                       actions: [AskAction(state: .ran, line: "Queue “Crescent” after the current track")]),
                                             previewExchange))
            AskExchangeView(phase: .pending(AskResult(status: .needsConfirmation, pending: AskPending(
                id: "p", lines: ["Play “A Love Supreme” now, replacing what's playing"], canQueue: true, expiresInSec: 120,
                hasPlay: true)), previewExchange))
            AskExchangeView(phase: .failed(AskWording.text(for: .planLimit), code: .planLimit, exchange: previewExchange))
        }
    }
    .frame(width: PopoverSize.width, height: 700)
}
