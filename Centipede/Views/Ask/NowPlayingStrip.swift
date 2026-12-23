import SwiftUI
import RoonKit

// MARK: - NowPlayingStrip

/// Ask mode's slim now-playing row: 36 pt art, title and artist, and a
/// play/pause button (a button only, not a bare key). With nothing loaded
/// it reads "Nothing playing" and has no button.
struct NowPlayingStrip: View {
    static let artSize: CGFloat = 36

    let zone: Zone
    let artwork: Data?
    var onTogglePlay: () -> Void = {}

    private var title: String? {
        guard let np = zone.nowPlaying else { return nil }
        return np.threeLine?.line1 ?? np.twoLine?.line1 ?? np.oneLine?.line1 ?? "Unknown Track"
    }

    /// The artist line as Roon sends it (several are joined with " / ").
    private var artist: String {
        zone.nowPlaying?.threeLine?.line2 ?? zone.nowPlaying?.twoLine?.line2 ?? ""
    }

    /// The artist for the Ask example: only a three-line (track, artist,
    /// album) now-playing has one; a radio station's second line isn't.
    var exampleArtist: String? {
        zone.nowPlaying?.threeLine?.line2
    }

    private var isPlaying: Bool { zone.state == .playing }

    var body: some View {
        HStack(spacing: 10) {
            if let title {
                AlbumArtView(data: artwork, size: Self.artSize, cornerRadius: 5, bordered: true)
                    .opacity(isPlaying ? 1 : 0.75)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !artist.isEmpty {
                        Text(artist)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                TransportButton(symbol: isPlaying ? "pause.fill" : "play.fill", isPrimary: true,
                                action: onTogglePlay)
                    .accessibilityLabel(isPlaying ? "Pause" : "Play")
                    .accessibilityIdentifier("ask.strip.playPause")
            } else {
                DashedMusicNoteIcon(size: Self.artSize)
                Text("Nothing playing")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, PopoverSize.padding)
        .padding(.vertical, 10)
        .accessibilityIdentifier("ask.strip")
    }
}
