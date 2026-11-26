import SwiftUI
import AppKit
import RoonKit

// MARK: - MenuBarLabel

/// The single icon shown in the macOS menubar for each Player.State.
///
/// Most states use the custom Centipede glyph (template PDF, auto-tints with
/// the menubar). Only the two "user must act" states get distinct SF Symbols
/// so they stand out at a glance:
///   awaitingPairing      → music.note.badge.plus, orange
///   localNetworkBlocked  → lock.shield, orange
///   everything else      → CentipedeMenuBar (centipede template glyph),
///                          opacity per spec
struct MenuBarLabel: View {
    /// Everything the status item shows. Derived from `Player.State` but
    /// deliberately coarser: a playing zone's seek position ticks every
    /// second, and on macOS 27 each status-item redraw is forwarded to
    /// MenuBarAgent. Rendering from this value (see `Player.menuBarAppearance`)
    /// redraws only when the icon, tint or tooltip actually changes.
    struct Appearance: Equatable {
        enum Icon: Equatable { case glyph, awaitingPairing, localNetworkBlocked }
        let icon: Icon
        let color: Color
        let tooltip: String

        init(state: Player.State) {
            switch state {
            case .awaitingPairing: icon = .awaitingPairing
            case .localNetworkBlocked: icon = .localNetworkBlocked
            default: icon = .glyph
            }
            color = MenuBarLabel.iconColor(for: state)
            tooltip = MenuBarLabel.tooltipText(for: state)
        }
    }

    let appearance: Appearance

    init(appearance: Appearance) { self.appearance = appearance }
    init(state: Player.State) { self.init(appearance: Appearance(state: state)) }

    var tooltipText: String { appearance.tooltip }
    var iconColor: Color { appearance.color }

    /// Spoken name of the status item. On macOS 27 the visible menubar item
    /// is a MenuBarAgent replica that exposes this (otherwise it reads the
    /// asset name "CentipedeMenuBar"). The fixture build uses a distinct name so
    /// UI tests click their own item, never the real Centipede's.
    #if CENTIPEDE_FIXTURES
    static let accessibilityName = "Centipede UITest"
    #else
    static let accessibilityName = "Centipede"
    #endif

    var body: some View {
        icon
            .foregroundStyle(iconColor)
            .accessibilityLabel(Text(Self.accessibilityName))
            .background(StatusItemTooltip(text: tooltipText))
    }

    @ViewBuilder
    private var icon: some View {
        switch appearance.icon {
        case .awaitingPairing:
            Image(systemName: "music.note.badge.plus")
        case .localNetworkBlocked:
            Image(systemName: "lock.shield")
        case .glyph:
            Image("CentipedeMenuBar")
                .renderingMode(.template)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 22, height: 18)
        }
    }

    // MARK: Tooltip per state

    static func tooltipText(for state: Player.State) -> String {
        switch state {
        case .searching:
            return "Centipede — looking for Roon Core"
        case .reconnecting:
            return "Centipede — reconnecting"
        case .awaitingPairing:
            return "Centipede — open Roon → Settings → Extensions to enable"
        case .playing(let zone):
            if let np = zone.nowPlaying, let line1 = np.threeLine?.line1 ?? np.twoLine?.line1 ?? np.oneLine?.line1 {
                return "\(zone.displayName) — \(line1)"
            }
            return zone.displayName
        case .idle(let zone):
            return "\(zone.displayName) — idle"
        case .zoneUnavailable(let name, _):
            return "Centipede — zone \"\(name)\" unavailable"
        case .failed(let reason):
            return "Centipede — \(reason)"
        case .localNetworkBlocked:
            return "Centipede — Local Network access required"
        case .away:
            return "Centipede — Roon Core not reachable"
        }
    }

    // MARK: Color / opacity per state

    /// Muted gray that matches other passive third-party menubar icons —
    /// reads as "passive present" rather than competing with the active
    /// system icons (battery/wifi/clock) which use full text intensity.
    static let mutedGray = Color(white: 0.62)

    static func iconColor(for state: Player.State) -> Color {
        switch state {
        case .searching, .reconnecting, .failed, .away:
            // Further dimmed — signals not-currently-live
            return Self.mutedGray.opacity(0.55)
        case .awaitingPairing:
            return .orange
        case .playing:
            return Self.mutedGray
        case .idle:
            return Self.mutedGray.opacity(0.85)
        case .zoneUnavailable:
            return Self.mutedGray.opacity(0.65)
        case .localNetworkBlocked:
            return .orange
        }
    }
}

// MARK: - StatusItemTooltip

/// Bridges SwiftUI MenuBarExtra → underlying NSStatusBarButton so we can set
/// .toolTip. SwiftUI hosts the label inside the status item's button; we walk
/// up our NSView's superview chain at first layout to find that NSButton and
/// install the tooltip directly. Updates on every text change.
private struct StatusItemTooltip: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSView {
        let v = TooltipFinder()
        v.tooltipText = text
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let v = nsView as? TooltipFinder else { return }
        v.tooltipText = text
        v.applyTooltip()
    }

    private final class TooltipFinder: NSView {
        var tooltipText: String = ""

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applyTooltip()
        }

        func applyTooltip() {
            // Walk up to the NSStatusBarButton (which is a private NSButton
            // subclass). Setting toolTip on it gives us the standard menubar
            // hover-tooltip surface — same affordance Roon, Spotify et al. use.
            //
            // This relies on SwiftUI's MenuBarExtra hosting an NSButton in the
            // superview chain. Apple has reshuffled this in past macOS major
            // releases (Ventura → Sonoma changed the chain depth) — the day
            // they swap out NSButton for something else, this loop silently
            // no-ops and the user loses the hover tooltip. Fail loudly in
            // debug builds so the regression surfaces in development before
            // it ships, while staying silent in release for a graceful
            // degradation rather than a crash.
            // Not attached yet (updateNSView can run before the view joins
            // the status item's window, and viewDidMoveToWindow also fires
            // on removal): the superview chain is incomplete, so there's
            // nothing to find — retry on the next viewDidMoveToWindow.
            guard window != nil else { return }
            var current: NSView? = self
            while let v = current {
                if let button = v as? NSButton {
                    if button.toolTip != tooltipText { button.toolTip = tooltipText }
                    return
                }
                current = v.superview
            }
            assertionFailure("TooltipFinder: NSButton not found in MenuBarExtra superview chain — SwiftUI hosting may have changed.")
        }
    }
}

// MARK: - Preview

#Preview("MenuBarLabel — all states") {
    let mockZone = Zone(
        id: ZoneID(rawValue: "preview"),
        displayName: "Office",
        state: .playing,
        nowPlaying: nil,
        isSeekAllowed: true,
        isPauseAllowed: true,
        isPlayAllowed: true,
        isPreviousAllowed: true,
        isNextAllowed: true,
        outputs: []
    )

    let states: [(String, Player.State)] = [
        ("searching",          .searching),
        ("awaitingPairing",    .awaitingPairing),
        ("playing",            .playing(mockZone)),
        ("idle",               .idle(mockZone)),
        ("zoneUnavailable",    .zoneUnavailable(zoneName: "Office", available: [])),
        ("reconnecting",       .reconnecting),
        ("failed",             .failed("Token revoked")),
        ("away",               .away),
    ]

    VStack(alignment: .leading, spacing: 14) {
        ForEach(states, id: \.0) { label, state in
            HStack(spacing: 12) {
                MenuBarLabel(state: state)
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 24, height: 22)
                Text(label)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
    }
    .padding(20)
    .background(.regularMaterial)
}
