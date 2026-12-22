import SwiftUI
import AppKit
import RoonKit

// MARK: - ControlsRow

/// One 32pt row: transport on the left, volume on the right. With no volume
/// (the output has no volume control, or "Show volume slider" is off and the
/// caller passes nil) the transport group centres and the M shortcut and
/// scroll-wheel volume go with the slider.
struct ControlsRow: View {
    let isPlaying: Bool
    /// The nothing-playing card: transport glyphs at 28%, no shortcuts.
    let transportDisabled: Bool
    /// Roon delivers volume on the output's declared range (e.g. -80…-3 dB for
    /// HQPlayer). nil hides the slider and centres the transport.
    let volume: Zone.Volume?

    var onPrevious: () -> Void = {}
    var onTogglePlay: () -> Void = {}
    var onNext: () -> Void = {}
    var onVolumeChange: (Int) -> Void = { _ in }
    var onMuteToggle: (Bool) -> Void = { _ in }

    static let height: CGFloat = 32

    /// False while the ask field has focus.
    @Environment(\.popoverKeysEnabled) private var keysEnabled

    /// `key` with no modifiers, or none while a text field has focus.
    private func bare(_ key: KeyEquivalent) -> KeyboardShortcut? {
        keysEnabled ? KeyboardShortcut(key, modifiers: []) : nil
    }

    var body: some View {
        HStack(spacing: 0) {
            if let volume {
                transport
                Spacer().frame(width: 16)
                VolumeControl(volume: volume, onVolumeChange: onVolumeChange, onMuteToggle: onMuteToggle)
            } else {
                Spacer(minLength: 0)
                transport
                Spacer(minLength: 0)
            }
        }
        .frame(height: Self.height)
    }

    // Keyboard shortcuts are scoped to the popover window (it becomes key
    // while shown), so Space / arrows / M only fire when the dropdown is
    // open — they don't shadow system-wide shortcuts.
    //
    // Unmodified Space/arrows/M intercept those keys for the entire popover
    // window, so they stand down while the ask field has focus
    // (`popoverKeysEnabled`, set by `DropdownView`); otherwise typing there
    // would play/pause, skip and mute.
    private var transport: some View {
        HStack(spacing: 2) {
            TransportButton(symbol: "backward.fill", isDisabled: transportDisabled, action: onPrevious)
                .keyboardShortcut(bare(.leftArrow))
                .accessibilityLabel("Previous track")
                .accessibilityIdentifier("transport.previous")

            TransportButton(
                symbol: isPlaying ? "pause.fill" : "play.fill",
                isPrimary: true,
                isDisabled: transportDisabled,
                action: onTogglePlay
            )
            .keyboardShortcut(bare(.space))
            .accessibilityLabel(isPlaying ? "Pause" : "Play")
            .accessibilityIdentifier("transport.playPause")

            TransportButton(symbol: "forward.fill", isDisabled: transportDisabled, action: onNext)
                .keyboardShortcut(bare(.rightArrow))
                .accessibilityLabel("Next track")
                .accessibilityIdentifier("transport.next")
        }
        .fixedSize()
    }
}

// MARK: - VolumeControl

/// Mute button — system Slider — numeric readout, with scroll-wheel volume
/// over the whole group. Operates on the output's declared range.
private struct VolumeControl: View {
    let volume: Zone.Volume
    @Environment(\.popoverKeysEnabled) private var keysEnabled
    var onVolumeChange: (Int) -> Void
    var onMuteToggle: (Bool) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var sliderValue: Double
    // Sub-tick scroll deltas accumulate here until they cross the per-step
    // threshold; trackpads emit many small fractional events per gesture.
    @State private var scrollAccumulator: Double = 0

    /// One dB per ~4 pts of scroll feels right on both wheel and trackpad —
    /// fast enough for a short flick to sweep a few dB, slow enough to land
    /// precisely on a target.
    private static let pointsPerStep: Double = 4

    init(
        volume: Zone.Volume,
        onVolumeChange: @escaping (Int) -> Void,
        onMuteToggle: @escaping (Bool) -> Void
    ) {
        self.volume = volume
        self.onVolumeChange = onVolumeChange
        self.onMuteToggle = onMuteToggle
        _sliderValue = State(initialValue: Double(volume.value))
    }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                onMuteToggle(!volume.isMuted)
            } label: {
                Image(systemName: volume.isMuted ? "speaker.slash.fill" : "speaker.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(volume.isMuted ? Color.accentColor : Color.primary.opacity(0.70))
                    .frame(width: 14, height: 14, alignment: .center)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .keyboardShortcut(keysEnabled ? KeyboardShortcut("m", modifiers: []) : nil)
            .help(volume.isMuted ? "Unmute" : "Mute")
            .accessibilityLabel(volume.isMuted ? "Unmute" : "Mute")
            .accessibilityIdentifier("volume.mute")

            Slider(
                value: $sliderValue,
                in: Double(volume.min)...Double(volume.max)
            ) { editing in
                // Fire only on drag-end. The drag-start tick sends the
                // current value back to Roon (a no-op API call), and
                // sending an in-flight value mid-drag would flood the
                // transport with intermediate set_volume requests for
                // every value the slider passes through.
                if !editing {
                    onVolumeChange(Int(sliderValue))
                }
            }
            .controlSize(.small)
            // Same weight as the progress bar's fill above it.
            // (Opaque greys: the system slider ignores a tint's alpha.)
            .tint(colorScheme == .dark ? Color(white: 0.84) : Color(white: 0.34))
            .accessibilityLabel("Volume")
            .accessibilityIdentifier("volume.slider")

            // Numeric readout (Roon's HQPlayer-style outputs are dB).
            Text("\(Int(sliderValue))")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(Color.primary.opacity(0.55))
                .frame(minWidth: 24, alignment: .trailing)
                .fixedSize()
        }
        .background(ScrollWheelHandler { deltaY in
            handleScroll(deltaY)
        })
        .onChange(of: volume.value) { _, new in
            sliderValue = Double(new)
        }
    }

    private func handleScroll(_ deltaY: Double) {
        // Positive scrollingDeltaY = scrolled up (with natural scrolling) =
        // volume up. macOS's natural-scroll preference is baked into the
        // event, so we don't second-guess it here.
        scrollAccumulator += deltaY
        let steps = (scrollAccumulator / Self.pointsPerStep).rounded(.towardZero)
        guard steps != 0 else { return }
        scrollAccumulator -= steps * Self.pointsPerStep

        let clamped = max(Double(volume.min), min(Double(volume.max), sliderValue + steps))
        guard Int(clamped) != Int(sliderValue) else { return }
        sliderValue = clamped
        onVolumeChange(Int(clamped))
    }
}

// MARK: - ScrollWheelHandler

/// Transparent NSView overlay that forwards scrollWheel deltaY to a SwiftUI
/// closure. Used to retrofit scroll input onto SwiftUI views (Slider in our
/// case) — SwiftUI 14+ has no first-class scroll-wheel gesture for non-
/// scrollable content.
struct ScrollWheelHandler: NSViewRepresentable {
    let onScroll: (Double) -> Void

    func makeNSView(context: Context) -> NSView {
        let v = ScrollCatcher()
        v.onScroll = onScroll
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? ScrollCatcher)?.onScroll = onScroll
    }

    private final class ScrollCatcher: NSView {
        var onScroll: ((Double) -> Void)?
        override func scrollWheel(with event: NSEvent) {
            onScroll?(Double(event.scrollingDeltaY))
        }
    }
}

// MARK: - Preview

#Preview("ControlsRow") {
    VStack(spacing: 16) {
        ControlsRow(isPlaying: true, transportDisabled: false,
                    volume: Zone.Volume(value: -35, min: -80, max: -3, isMuted: false))
        ControlsRow(isPlaying: false, transportDisabled: false,
                    volume: Zone.Volume(value: -35, min: -80, max: -3, isMuted: true))
        ControlsRow(isPlaying: true, transportDisabled: false, volume: nil)
        ControlsRow(isPlaying: false, transportDisabled: true,
                    volume: Zone.Volume(value: 40, min: 0, max: 100, isMuted: false))
    }
    .padding(14)
    .frame(width: 340)
    .background(.regularMaterial)
}

extension EnvironmentValues {
    /// The popover's bare-key shortcuts (Space, arrows, M) are on. False
    /// while the ask field has focus, so its text isn't taken as commands.
    @Entry var popoverKeysEnabled: Bool = true
}
