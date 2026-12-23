import SwiftUI
import CentipedeAsk
import CentipedeHub

// MARK: - AskModeView

/// The Ask screen, in place of the player: the now-playing strip, the
/// exchange (scrolling past 320 pt), the prompt field (hidden while a plan
/// waits: its buttons are the only thing to do then) and the footer.
struct AskModeView: View {
    static let exchangeMaxHeight: CGFloat = 320
    /// The end of the exchange, kept scrolled into view.
    static let bottomAnchorID = "ask.bottom"
    /// Just above a held plan's first line: scrolled to the top while a plan
    /// waits, so its first line shows however long the plan is.
    static let planTopID = "ask.planTop"

    let strip: NowPlayingStrip
    let phase: AskModel.Phase
    @Binding var draft: String
    /// A confirm is in flight: the plan's buttons are disabled.
    var confirming: Bool = false
    /// The global shortcut (or ⌘K, `/`) wants the field focused as soon as it shows.
    var focusPending: Bool = false
    /// Under the plan's buttons after a refused confirm.
    var confirmNote: String? = nil
    /// When the waiting plan was first shown, for its expiry countdown.
    var planShownAt: Date? = nil
    /// Return may confirm the plan (`AskModel.planArmed`).
    var planArmed: Bool = false
    /// Return in the field; true when it sent an ask.
    var onSubmit: () -> Bool = { false }
    var onConfirm: (AskChoice) -> Void = { _ in }
    var onReturn: () -> Void = {}
    var onOpenSettings: () -> Void = {}
    /// The Stop button, shown while an ask runs (`Phase.canStop`).
    var onStop: () -> Void = {}
    /// The field gained or lost focus; the popover's bare-key shortcuts
    /// stand down while it has it.
    var onFocusChange: (Bool) -> Void = { _ in }
    let footer: PopoverFooter

    @FocusState private var fieldFocused: Bool
    @State private var exchangeHeight: CGFloat = 0

    var body: some View {
        PopoverShell {
            VStack(spacing: 0) {
                strip
                hairline
                exchange
                if case .pending(let result, _) = phase {
                    AskPlanButtons(plan: result.pending, confirming: confirming, confirmNote: confirmNote,
                                   shownAt: planShownAt, armed: planArmed, onConfirm: onConfirm,
                                   onReturn: onReturn)
                } else {
                    // No dead field while a plan waits (centipede-kh3); the
                    // draft stays in the model and is back with the field.
                    hairline
                    field
                        .padding(.horizontal, PopoverSize.padding)
                        .padding(.vertical, 10)
                }
            }
        } footer: {
            footer
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ask.mode")
        .onChange(of: fieldFocused) { _, focused in onFocusChange(focused) }
        // Focus comes from `focusPending` (the pill, ⌘K, `/`, the global
        // shortcut) or a click, never from the popover opening.
        .onAppear { fieldFocused = focusPending && phase.canSubmit }
        .onChange(of: focusPending) { _, pending in if pending && phase.canSubmit { fieldFocused = true } }
        // The field goes while a plan waits: its focus must go too, or it
        // comes back stale and swallows `/` (the model asks for it back).
        .onChange(of: phase) { _, new in if case .pending = new { fieldFocused = false } }
        .onDisappear { onFocusChange(false) }
    }

    private var hairline: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 0.5)
    }

    /// Where the exchange is kept scrolled: a held plan's first line at the
    /// top (its buttons are outside the scroll), else the bottom, so the
    /// newest step or reply shows.
    static func scrollTarget(for phase: AskModel.Phase) -> (id: String, anchor: UnitPoint) {
        if case .pending = phase { return (planTopID, .top) }
        return (bottomAnchorID, .bottom)
    }

    /// As tall as its content up to `exchangeMaxHeight`, then it scrolls
    /// (see `scrollTarget`).
    private var exchange: some View {
        ScrollViewReader { reader in
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    AskExchangeView(phase: phase, onOpenSettings: onOpenSettings)
                    Color.clear
                        .frame(height: 0)
                        .accessibilityIdentifier(Self.bottomAnchorID)
                        .id(Self.bottomAnchorID)
                }
                .background {
                    GeometryReader { proxy in
                        Color.clear.preference(key: ExchangeHeightKey.self, value: proxy.size.height)
                    }
                }
            }
            .scrollIndicators(.automatic)
            .frame(height: min(max(exchangeHeight, 1), Self.exchangeMaxHeight))
            .onPreferenceChange(ExchangeHeightKey.self) { exchangeHeight = $0 }
            .onAppear { scroll(reader) }
            .onChange(of: phase) { _, _ in scroll(reader) }
            // The height settles a layout pass after the phase changes.
            .onChange(of: exchangeHeight) { _, _ in scroll(reader) }
        }
    }

    private func scroll(_ reader: ScrollViewProxy) {
        let target = Self.scrollTarget(for: phase)
        reader.scrollTo(target.id, anchor: target.anchor)
    }

    private var field: some View {
        HStack(spacing: 6) {
            AskOrb(size: 8, pulsing: false)
                .accessibilityHidden(true)
            TextField("Ask Centipede…", text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .focused($fieldFocused)
                // A sent ask gives up focus, so Space/arrows/M work while it
                // runs. Typing stays: Return that sends nothing keeps focus.
                .onSubmit { if onSubmit() { fieldFocused = false } }
                // Never disabled: disabling the field while it is being edited
                // ends editing with the sent text still in it, after `submit`
                // cleared the draft (centipede-5io). `submit` ignores Return
                // while an ask runs or a plan waits.
                .accessibilityIdentifier("ask.field")
                // Back after a plan: `focusPending` changed while it was
                // gone, so it takes the focus as it shows.
                .onAppear { if focusPending && phase.canSubmit { fieldFocused = true } }
            if phase.canStop {
                Button(action: onStop) {
                    Image(systemName: "stop.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Stop (Esc)")
                .accessibilityLabel("Stop")
                .accessibilityIdentifier("ask.stop")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(Color.primary.opacity(fieldFocused ? 0.09 : 0.06)))
        // Dimmed while Return sends nothing (an ask runs).
        .opacity(phase.canSubmit ? 1 : 0.6)
    }
}

private struct ExchangeHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
