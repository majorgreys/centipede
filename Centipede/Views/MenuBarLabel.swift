import SwiftUI
import AppKit
import RoonKit

// MARK: - MenuBarLabel

/// The icon shown in the macOS menubar for each Player.State. The live
/// status item is AppKit (`StatusItemController`), which uses `Appearance`;
/// this view renders the same thing for previews.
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
        /// The experimental text beside the glyph, uncut (the status item
        /// fits it to the width). nil unless the setting is on and a track
        /// is loaded (and, with a "Clear after" setting, not paused too long).
        let title: MenuBarTitle?
        /// False only with "Hide the icon" on while `title` shows: without a
        /// title the item would be empty and the popover out of reach.
        let showsIcon: Bool

        /// `title`: the menu bar title settings, nil while they're off.
        /// With them off the appearance is exactly the icon-only one.
        /// `pausedTooLong`: the track has been paused for the setting's
        /// "Clear after" time (`Player` keeps the timer).
        init(state: Player.State, title options: MenuBarTitleOptions? = nil, pausedTooLong: Bool = false) {
            switch state {
            case .awaitingPairing: icon = .awaitingPairing
            case .localNetworkBlocked: icon = .localNetworkBlocked
            default: icon = .glyph
            }
            var color = MenuBarLabel.iconColor(for: state)
            var tooltip = MenuBarLabel.tooltipText(for: state)
            var title: MenuBarTitle?
            if let options, case .playing(let zone) = state,
               !(pausedTooLong && options.paused.clearAfter != nil && Self.isPaused(zone)),
               let t = MenuBarTitle(zone: zone, content: options.content, width: options.width) {
                title = t
                tooltip = "\(zone.displayName) — \(t.fullText)"
                // Dim so a glance tells paused from playing. Not `.loading`:
                // every track change passes through it.
                if Self.isPaused(zone) {
                    color = MenuBarLabel.mutedGray.opacity(MenuBarTitle.pausedOpacity)
                }
            }
            self.color = color
            self.tooltip = tooltip
            self.title = title
            showsIcon = !(options?.hideIcon == true && title != nil)
        }

        /// Paused or stopped with a track loaded: the title dims, and with a
        /// "Clear after" setting goes after a while. Not `.loading`.
        static func isPaused(_ zone: Zone) -> Bool {
            zone.state == .paused || zone.state == .stopped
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
        HStack(spacing: 4) {
            if appearance.showsIcon { icon }
            if let title = appearance.title {
                Text(title.fitted(font: .menuBarFont(ofSize: 0)))
                    .font(Font(NSFont.menuBarFont(ofSize: 0)))
                    .fixedSize()
            }
        }
        .foregroundStyle(iconColor)
        .accessibilityLabel(Text(Self.accessibilityName))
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
        case .noZones:
            return "Centipede — no Roon zones"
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
        case .zoneUnavailable, .noZones:
            return Self.mutedGray.opacity(0.65)
        case .localNetworkBlocked:
            return .orange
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
        ("noZones",            .noZones),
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
