import SwiftUI
import CentipedeAsk
import CentipedeHub

// MARK: - AskModeView

/// The Ask screen, in place of the player: the now-playing strip, its
/// hairline (the only one: space, not a rule, sets the field off), the
/// exchange (scrolling past 320 pt), the prompt field (hidden while a plan
/// waits: its buttons are the only thing to do then) and the footer.
struct AskModeView: View {
    static let exchangeMaxHeight: CGFloat = 320
    /// The end of the exchange, kept scrolled into view.
    static let bottomAnchorID = "ask.bottom"
    /// A held plan's lead ("Waiting for your OK"): scrolled to the top while
    /// a plan waits, so it shows however long the plan is.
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
    /// An example row was clicked; true when it sent that ask.
    var onExample: (String) -> Bool = { _ in false }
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
                    // No rule above it: the exchange's 8 pt sets it off.
                    composer
                        .padding(.horizontal, PopoverSize.padding)
                        .padding(.bottom, 10)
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
        .onChange(of: focusPending) { _, pending in
            guard pending && phase.canSubmit else { return }
            // Already focused: no focus change to report, so report it, or
            // the pending focus would keep the popover keys off later.
            if fieldFocused { onFocusChange(true) } else { fieldFocused = true }
        }
        // The field goes while a plan waits: its focus must go too, or it
        // comes back stale and swallows `/` (the model asks for it back).
        .onChange(of: phase) { _, new in if case .pending = new { fieldFocused = false } }
        .onDisappear { onFocusChange(false) }
    }

    private var hairline: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 0.5)
            .accessibilityHidden(true)
            .accessibilityIdentifier("ask.hairline")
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
                    AskExchangeView(phase: phase, artist: strip.exampleArtist,
                                    onExample: { if onExample($0) { fieldFocused = false } },
                                    onOpenSettings: onOpenSettings)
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

    static let placeholder = "What should we play?"

    /// While an ask can be stopped the field teaches the key that does it;
    /// else it asks the question.
    static func placeholder(for phase: AskModel.Phase) -> String {
        phase.canStop ? "Esc to stop" : placeholder
    }

    static let composerHeight: CGFloat = 28

    /// The field's box, then Stop while an ask runs: outside the box, so it
    /// doesn't read as part of a disabled field. The row's height is fixed, so
    /// the popover doesn't jump between ready and running.
    private var composer: some View {
        HStack(spacing: 8) {
            field
            if phase.canStop {
                // The system button, for its bordered look and focus ring. No
                // shortcut of its own: Escape goes to `AskModel.handleEscape`.
                Button("Stop", action: onStop)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Stop (Esc)")
                    .accessibilityIdentifier("ask.stop")
            }
        }
        .frame(height: Self.composerHeight)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ask.composer")
    }

    /// No orb: the pill has it.
    private var field: some View {
        HStack(spacing: 0) {
            TextField(Self.placeholder(for: phase), text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .accessibilityLabel("Ask Centipede")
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
                // Not dimmed while an ask runs (centipede-edf): the
                // placeholder says "Esc to stop", and Return sends nothing.
        }
        .padding(.horizontal, 8)
        .frame(height: Self.composerHeight)
        .background(AskFieldChrome(focused: fieldFocused))
    }
}

// MARK: - AskFieldChrome

/// The field's rounded rect: a light fill, and a focus ring while it has
/// focus (the plain text field draws none of its own).
struct AskFieldChrome: View {
    let focused: Bool

    static let cornerRadius: CGFloat = 7
    static let ringWidth: CGFloat = 2
    static let ring = Color.accentColor.opacity(0.55)

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        shape
            .fill(Color.primary.opacity(focused ? 0.09 : 0.06))
            .overlay {
                if focused {
                    shape
                        .strokeBorder(Self.ring, lineWidth: Self.ringWidth)
                        .accessibilityIdentifier("ask.fieldRing")
                }
            }
    }
}

private struct ExchangeHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
