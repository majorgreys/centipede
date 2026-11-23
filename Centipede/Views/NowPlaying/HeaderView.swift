import SwiftUI

// MARK: - HeaderView

/// Now-playing header: 116pt art on the left, the text column on the right.
struct HeaderView: View {
    static let artSize: CGFloat = 116

    let title: String
    let artist: String
    let album: String
    /// "Track N of M", pinned to the bottom of the text column. nil hides it.
    let caption: String?
    let artwork: Data?
    /// Paused: the art drops to 75% opacity.
    let dimmed: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AlbumArtView(
                data: artwork, size: Self.artSize,
                cornerRadius: 10, bordered: true, shadowed: true
            )
            .opacity(dimmed ? 0.75 : 1)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                if !artist.isEmpty {
                    Text(artist)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.primary.opacity(0.75))
                        .lineLimit(1)
                }

                if !album.isEmpty {
                    Text(album)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.primary.opacity(0.55))
                        .lineLimit(2)
                }

                Spacer(minLength: 0)

                if let caption {
                    Text(caption)
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(Color.primary.opacity(0.55))
                        .lineLimit(1)
                        .accessibilityIdentifier("header.caption")
                }
            }
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: Self.artSize)
    }
}

// MARK: - Preview

#Preview("HeaderView") {
    VStack(spacing: 20) {
        HeaderView(
            title: "Turquoise Hexagon Sun", artist: "Boards of Canada",
            album: "Music Has the Right to Children", caption: "Track 7 of 17",
            artwork: nil, dimmed: false
        )
        HeaderView(
            title: "Concerto for Two Violins, Strings and Continuo in D Minor, BWV 1043: II. Largo ma non tanto",
            artist: "Hilary Hahn, Margaret Batjer, Los Angeles Chamber Orchestra, Jeffrey Kahane",
            album: "Bach: Violin Concertos (Deluxe Edition with Bonus Recordings)", caption: nil,
            artwork: nil, dimmed: true
        )
    }
    .padding(14)
    .frame(width: 340)
    .background(.regularMaterial)
}
