import SwiftUI
import AppKit

// MARK: - TransportButton

/// Transport control button for the compact controls row.
/// - Primary (play/pause): 32pt circle filled `primary` 8%, 16pt glyph.
/// - Secondary (previous/next): 30×30 hit area, 14pt glyph, no fill until hovered.
/// Disabled buttons (the nothing-playing card) draw their glyph at 28% and
/// the primary circle at 5%: fainter than the live 8%, still a visible shape.
/// The button style adds no dimming of its own, so those are the drawn values
/// (`.plain` would halve them again).
struct TransportButton: View {
    let symbol: String
    var isPrimary: Bool = false
    var isDisabled: Bool = false
    var action: () -> Void = {}

    @State private var isHovered = false

    private var diameter: CGFloat { isPrimary ? 32 : 30 }
    private var iconSize: CGFloat { isPrimary ? 16 : 14 }

    /// VoiceOver-friendly label derived from the SF Symbol when no caller
    /// provides .accessibilityLabel of their own. Per-instance overrides win
    /// (e.g. ControlsRow attaches state-aware "Pause"/"Play" labels).
    private var defaultAccessibilityLabel: String {
        switch symbol {
        case "play.fill": return "Play"
        case "pause.fill": return "Pause"
        case "playpause.fill": return "Play or pause"
        case "stop.fill": return "Stop"
        case "backward.fill": return "Previous track"
        case "forward.fill": return "Next track"
        default: return symbol  // last resort: read the symbol name
        }
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(isDisabled ? 0.28 : 0.90))
                .frame(width: diameter, height: diameter)
                .background(buttonBackground)
                .clipShape(Circle())
                .contentShape(Circle())
        }
        .buttonStyle(TransportButtonStyle())
        .disabled(isDisabled)
        .onHover { over in isHovered = over }
        .onDisappear { isHovered = false }
        .accessibilityLabel(defaultAccessibilityLabel)
    }

    @ViewBuilder
    private var buttonBackground: some View {
        let hovered = isHovered && !isDisabled
        if isPrimary {
            Color.primary.opacity(isDisabled ? 0.05 : (hovered ? 0.16 : 0.08))
        } else if hovered {
            Color.primary.opacity(0.07)
        } else {
            Color.clear
        }
    }
}

/// The label as drawn, dimmed only while pressed.
private struct TransportButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
    }
}

// MARK: - LinkButton

/// An inline text button styled as a hyperlink.
/// - `role: .destructive` renders in red.
struct LinkButton: View {
    let title: String
    var role: ButtonRole? = nil
    var action: () -> Void = {}

    private var textColor: Color {
        role == .destructive ? .red : .accentColor
    }

    var body: some View {
        Button(role: role, action: action) {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(textColor)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

// MARK: - AlbumArtView

/// Shows album artwork from raw `Data`, or a placeholder tile if `data` is nil.
/// Decodes the JPEG into NSImage once per data change rather than on every
/// SwiftUI body run — the parent view re-renders on every seek tick during
/// playback, so re-decoding there shows up as wasted CPU.
struct AlbumArtView: View {
    let data: Data?
    var size: CGFloat = 72
    var cornerRadius: CGFloat = 6
    /// Draws a 0.5pt `primary` 8% hairline around the art (header art).
    var bordered: Bool = false
    /// Adds a soft drop shadow (black 18%, radius 8, y 3) (header art).
    var shadowed: Bool = false

    @State private var decoded: NSImage?

    var body: some View {
        Group {
            if let decoded {
                Image(nsImage: decoded)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                artworkPlaceholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            if bordered {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            }
        }
        .shadow(color: .black.opacity(shadowed ? 0.18 : 0), radius: shadowed ? 8 : 0, y: shadowed ? 3 : 0)
        .onChange(of: data, initial: true) { _, newData in
            decoded = newData.flatMap { NSImage(data: $0) }
        }
    }

    private var artworkPlaceholder: some View {
        ZStack {
            Color.secondary.opacity(0.15)
            Image(systemName: "music.note")
                .font(.system(size: size * 0.33, weight: .medium))
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - DashedMusicNoteIcon

/// Dashed-stroke rounded square with a music.note inside: the "no art"
/// placeholder of the nothing-playing card (64pt there).
struct DashedMusicNoteIcon: View {
    var size: CGFloat = 64

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.04))
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 0.75, dash: [3, 2.5]))
                .foregroundStyle(Color.primary.opacity(0.25))
            Image(systemName: "music.note")
                .font(.system(size: size * 0.34, weight: .regular))
                .foregroundStyle(Color.primary.opacity(0.45))
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Preview

#Preview("Components") {
    VStack(spacing: 24) {
        // Transport buttons
        HStack(spacing: 12) {
            TransportButton(symbol: "backward.fill")
            TransportButton(symbol: "play.fill", isPrimary: true)
            TransportButton(symbol: "forward.fill")
        }

        // Disabled transport
        HStack(spacing: 12) {
            TransportButton(symbol: "backward.fill", isDisabled: true)
            TransportButton(symbol: "play.fill", isPrimary: true, isDisabled: true)
            TransportButton(symbol: "forward.fill", isDisabled: true)
        }

        // Link buttons
        HStack(spacing: 16) {
            LinkButton(title: "Enter host manually")
            LinkButton(title: "Reset and re-pair", role: .destructive)
        }

        // Album art
        HStack(spacing: 12) {
            AlbumArtView(data: nil, size: 116, cornerRadius: 10, bordered: true, shadowed: true)
            AlbumArtView(data: nil, size: 48)
        }

        // Dashed icon
        DashedMusicNoteIcon()
    }
    .padding(24)
    .background(.regularMaterial)
}
