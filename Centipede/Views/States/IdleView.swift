import SwiftUI
import RoonKit

// MARK: - IdleView

/// Shown when a zone is connected but not playing: the compact
/// nothing-playing card. 64pt dashed placeholder + copy, the controls row
/// with transport disabled and volume live, the ask section, footer. No list.
struct IdleView: View {
    let zone: Zone
    /// nil = output has no volume control, or "Show volume slider" is off.
    let volume: Zone.Volume?
    /// The ask field and its result, under the controls; nil hides it.
    var ask: AskSection? = nil
    var onVolumeChange: (Int) -> Void = { _ in }
    var onMuteToggle: (Bool) -> Void = { _ in }
    var onPrefs: () -> Void = {}

    var body: some View {
        PopoverShell {
            VStack(spacing: 0) {
                HStack(alignment: .center, spacing: 12) {
                    DashedMusicNoteIcon(size: 64)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("Nothing playing")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        Text("Start something in Roon to see it here.")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.primary.opacity(0.60))
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                ControlsRow(
                    isPlaying: false,
                    transportDisabled: true,
                    volume: volume,
                    onVolumeChange: onVolumeChange,
                    onMuteToggle: onMuteToggle
                )
                .padding(.top, 12)
            }
            .padding(PopoverSize.padding)

            if let ask {
                ask
            }
        } footer: {
            PopoverFooter(zoneName: zone.displayName, onPrefs: onPrefs)
        }
    }
}

// MARK: - Preview

private let previewIdleZone = Zone(
    id: ZoneID(rawValue: "office"),
    displayName: "HQPlayer",
    state: .stopped,
    nowPlaying: nil,
    isSeekAllowed: false,
    isPauseAllowed: false,
    isPlayAllowed: true,
    isPreviousAllowed: false,
    isNextAllowed: false,
    outputs: []
)

#Preview("IdleView") {
    HStack(alignment: .top, spacing: 20) {
        ForEach([ColorScheme.light, .dark], id: \.self) { scheme in
            VStack(spacing: 20) {
                IdleView(zone: previewIdleZone,
                         volume: Zone.Volume(value: -35, min: -80, max: -3, isMuted: false))
                IdleView(zone: previewIdleZone, volume: nil)
            }
            .environment(\.colorScheme, scheme)
        }
    }
    .padding(20)
    .background(Color.teal.opacity(0.2))
}
