import SwiftUI
import RoonKit

// MARK: - ZoneUnavailableView

/// Shown when the selected zone ID no longer exists in the Roon Core's zone list.
/// Lists available zones so the user can switch without opening Roon.
struct ZoneUnavailableView: View {
    /// Icon column and gap shared by the headline and the zone rows, so the
    /// block has two left edges: icons, and text.
    fileprivate static let iconWidth: CGFloat = 16
    fileprivate static let iconGap: CGFloat = 8
    fileprivate static let textIndent: CGFloat = iconWidth + iconGap

    let zoneName: String
    let availableZones: [Zone]
    var onPickZone: (Zone) -> Void = { _ in }
    var onPrefs: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                // Headline row: warning icon + text
                HStack(spacing: Self.iconGap) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(Color.primary.opacity(0.6))
                        .frame(width: Self.iconWidth)

                    Text("Zone “\(zoneName)” is unavailable")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                }
                .padding(.bottom, 4)

                // Sub-copy
                Text("Pick a different zone to control:")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.primary.opacity(0.60))
                    .padding(.leading, Self.textIndent)
                    .padding(.bottom, 10)

                // Zone rows. Pulled out by their own 8 pt inset, so the row
                // icons sit under the warning icon and the names under the copy.
                VStack(spacing: 1) {
                    ForEach(availableZones) { zone in
                        ZoneRow(zone: zone) {
                            onPickZone(zone)
                        }
                    }
                }
                .padding(.horizontal, -ZoneRow.inset)
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 8)

            // Footer (draws its own hairline)
            PopoverFooter(
                onPrefs: onPrefs
            )
        }
        .frame(width: PopoverSize.width)
        .background { PopoverBackground() }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - ZoneRow

private struct ZoneRow: View {
    let zone: Zone
    var onTap: () -> Void = {}

    @State private var isHovered = false

    static let inset: CGFloat = 8

    private var nowPlayingLine: String? {
        if let np = zone.nowPlaying {
            return np.twoLine?.line1.appending(np.twoLine?.line2.map { " — \($0)" } ?? "")
                ?? np.oneLine?.line1
        }
        return nil
    }

    private var isIdle: Bool {
        zone.state != .playing && zone.state != .loading
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: ZoneUnavailableView.iconGap) {
                Image(systemName: "hifispeaker")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(Color.primary.opacity(0.65))
                    .frame(width: ZoneUnavailableView.iconWidth)

                VStack(alignment: .leading, spacing: 1) {
                    Text(zone.displayName)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if let playing = nowPlayingLine, !isIdle {
                        Text(playing)
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color.primary.opacity(0.55))
                            .lineLimit(1)
                    } else {
                        Text("idle")
                            .font(.system(size: 10.5).italic())
                            .foregroundStyle(Color.primary.opacity(0.55))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(isHovered ? Color.accentColor : Color.primary.opacity(0.4))
            }
            .padding(.horizontal, Self.inset)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovered ? Color.primary.opacity(0.07) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over in isHovered = over }
    }
}

// MARK: - Preview

#Preview("ZoneUnavailableView") {
    let zones: [Zone] = [
        Zone(
            id: ZoneID(rawValue: "living_room"),
            displayName: "Living Room",
            state: .playing,
            nowPlaying: nil,
            isSeekAllowed: true,
            isPauseAllowed: true,
            isPlayAllowed: true,
            isPreviousAllowed: true,
            isNextAllowed: true,
            outputs: []
        ),
        Zone(
            id: ZoneID(rawValue: "kitchen"),
            displayName: "Kitchen",
            state: .stopped,
            nowPlaying: nil,
            isSeekAllowed: false,
            isPauseAllowed: false,
            isPlayAllowed: true,
            isPreviousAllowed: false,
            isNextAllowed: false,
            outputs: []
        ),
        Zone(
            id: ZoneID(rawValue: "studio"),
            displayName: "Studio",
            state: .playing,
            nowPlaying: nil,
            isSeekAllowed: true,
            isPauseAllowed: true,
            isPlayAllowed: true,
            isPreviousAllowed: true,
            isNextAllowed: true,
            outputs: []
        ),
        Zone(
            id: ZoneID(rawValue: "bedroom"),
            displayName: "Bedroom",
            state: .stopped,
            nowPlaying: nil,
            isSeekAllowed: false,
            isPauseAllowed: false,
            isPlayAllowed: true,
            isPreviousAllowed: false,
            isNextAllowed: false,
            outputs: []
        ),
    ]

    ZoneUnavailableView(
        zoneName: "Office",
        availableZones: zones,
        onPickZone: { _ in }
    )
    .padding(20)
    .background(Color.orange.opacity(0.2))
}
