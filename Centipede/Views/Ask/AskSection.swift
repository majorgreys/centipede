import SwiftUI
import CentipedeAsk
import CentipedeHub

// MARK: - AskSection

/// The popover's ask block, under the controls (and the list) and above the
/// footer of the now-playing and idle states: the "Ask…" field, then the
/// running ask, its answer, the plan waiting for Play, a failure, or the
/// sign-in hint.
struct AskSection: View {
    let phase: AskModel.Phase
    @Binding var draft: String
    var onSubmit: () -> Void = {}
    var onConfirm: (AskChoice) -> Void = { _ in }
    var onDismiss: () -> Void = {}
    var onOpenSettings: () -> Void = {}
    /// The field gained or lost focus; the popover's bare-key shortcuts
    /// stand down while it has it.
    var onFocusChange: (Bool) -> Void = { _ in }
    /// A confirm is in flight: the plan's buttons are disabled.
    var confirming: Bool = false
    /// The global shortcut wants the field focused as soon as it shows.
    var focusPending: Bool = false

    @FocusState private var fieldFocused: Bool

    static let usageURL = URL(string: "https://chatgpt.com/settings/usage")!

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 0.5)

            VStack(alignment: .leading, spacing: 8) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, PopoverSize.padding)
            .padding(.vertical, 10)
        }
        .onChange(of: fieldFocused) { _, focused in onFocusChange(focused) }
        // Focus comes only from a click, `/`, ⌘K or the global shortcut,
        // never from opening.
        .onAppear { fieldFocused = focusPending }
        .onDisappear { onFocusChange(false) }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .field:
            field
        case .signedOut:
            Button("Sign in with ChatGPT in Settings to ask", action: onOpenSettings)
                .buttonStyle(.link)
                .font(.system(size: 12))
                .accessibilityIdentifier("ask.signIn")
        case .running(let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Asking")
                    .accessibilityIdentifier("ask.spinner")
                Text(text)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.primary.opacity(0.70))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .answered(let result):
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    if let message = result.message, !message.isEmpty {
                        messageText(message)
                    }
                    ForEach(Array(result.actions.enumerated()), id: \.offset) { i, action in
                        ActionRow(action: action)
                            .accessibilityIdentifier("ask.action.\(i)")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                dismissButton
            }
            field
        case .pending(let result):
            pending(result)
        case .failed(let message, let code):
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    messageText(message)
                    if code == .planLimit {
                        Link("Usage", destination: Self.usageURL)
                            .font(.system(size: 12))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                dismissButton
            }
            field
        }
    }

    // MARK: Pieces

    private var field: some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkle")
                .font(.system(size: 11))
                .foregroundStyle(Color.primary.opacity(0.45))
            TextField("Ask…", text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .focused($fieldFocused)
                .onSubmit(onSubmit)
                .accessibilityIdentifier("ask.field")
                // A field that shows later (signed-out → field) or a request
                // while it already shows.
                .onAppear { if focusPending { fieldFocused = true } }
                .onChange(of: focusPending) { _, pending in if pending { fieldFocused = true } }
        }
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color.primary.opacity(fieldFocused ? 0.09 : 0.06)))
        .background { focusKeys }
    }

    /// ⌘K and `/` focus the field. `/` is a bare key, so it is only a
    /// shortcut while the field doesn't have focus (then it is typed).
    /// Key equivalents, like Space and M in `ControlsRow`: they reach the
    /// popover whatever has focus in it.
    private var focusKeys: some View {
        ZStack {
            Button("") { fieldFocused = true }
                .keyboardShortcut("k", modifiers: .command)
            Button("") { fieldFocused = true }
                .keyboardShortcut(fieldFocused ? nil : KeyboardShortcut("/", modifiers: []))
        }
        .buttonStyle(.plain)
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    private func messageText(_ message: String) -> some View {
        Text(message)
            .font(.system(size: 12))
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("ask.message")
    }

    private var dismissButton: some View {
        Button(action: onDismiss) {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.45))
                .frame(width: 16, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help("Dismiss")
        .accessibilityLabel("Dismiss")
        .accessibilityIdentifier("ask.dismiss")
    }

    @ViewBuilder
    private func pending(_ result: AskResult) -> some View {
        let plan = result.pending
        let lines = plan?.lines ?? []
        // What already ran (or failed) before the hold, so the user sees it while deciding.
        let done = result.actions.filter { $0.state != .pending }
        if let message = result.message, !message.isEmpty {
            messageText(message)
        }
        if !done.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(done.enumerated()), id: \.offset) { i, action in
                    ActionRow(action: action)
                        .accessibilityIdentifier("ask.done.\(i)")
                }
            }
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

#Preview("Ask states") {
    VStack(spacing: 12) {
        AskSection(phase: .field, draft: .constant(""))
        AskSection(phase: .running("put Crescent on after this"), draft: .constant(""))
        AskSection(phase: .answered(AskResult(status: .done, message: "Queued “Crescent”.",
                                              actions: [AskAction(state: .ran, line: "Queue “Crescent” after the current track")])),
                   draft: .constant(""))
        AskSection(phase: .pending(AskResult(status: .needsConfirmation, pending: AskPending(
            id: "p", lines: ["Play “A Love Supreme” now, replacing what's playing"], canQueue: true, expiresInSec: 120,
            hasPlay: true))),
                   draft: .constant(""))
        AskSection(phase: .failed(AskWording.text(for: .planLimit), code: .planLimit), draft: .constant(""))
        AskSection(phase: .signedOut, draft: .constant(""))
    }
    .frame(width: PopoverSize.width)
    .padding(20)
}
