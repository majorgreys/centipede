import SwiftUI

// MARK: - AskPill

/// The footer's Ask pill, as `DropdownView` sets it in the environment
/// (nil hides it: signed out, or no zone on screen).
struct AskPill {
    /// In Ask mode: a filled capsule.
    var lit: Bool
    /// An ask runs while the player shows: the orb pulses.
    var pulsing: Bool
    var action: () -> Void

    /// Only behind the player: in Ask mode the exchange's current-step orb
    /// is the one that moves.
    static func pulses(phase: AskModel.Phase, inAskMode: Bool) -> Bool {
        if case .running = phase { return !inAskMode }
        return false
    }
}

extension EnvironmentValues {
    @Entry var askPill: AskPill? = nil
}

/// The orb plus "Ask" in a capsule, left of the footer's gear.
struct AskPillButton: View {
    let pill: AskPill

    @State private var isHovered = false

    /// Readable on the tint (a named exception to the semantic greys).
    static let idleLabel = Color.primary.opacity(0.7)

    /// What a click does. Lit, not "Esc": Escape stops or cancels first.
    static func help(lit: Bool) -> String {
        lit ? "Back to player" : "Ask (⌘K)"
    }

    var body: some View {
        Button(action: pill.action) {
            HStack(spacing: 4) {
                AskOrb(size: 10, pulsing: pill.pulsing)
                    .overlay {
                        if pill.lit {
                            Circle().strokeBorder(Color.white.opacity(0.7), lineWidth: 0.75)
                        }
                    }
                Text("Ask")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(pill.lit ? Color.white : Self.idleLabel)
            }
            .padding(.leading, 5)
            .padding(.trailing, 8)
            .frame(height: 20)
            .background(Capsule().fill(background))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .onDisappear { isHovered = false }
        .help(Self.help(lit: pill.lit))
        .accessibilityLabel("Ask")
        .accessibilityValue(pill.lit ? "On" : "Off")
        .accessibilityIdentifier("ask.pill")
    }

    private var background: Color {
        if pill.lit { return AskOrb.core }
        return AskOrb.core.opacity(isHovered ? 0.22 : 0.14)
    }
}
