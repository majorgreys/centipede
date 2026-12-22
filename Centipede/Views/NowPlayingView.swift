import SwiftUI
import RoonKit

// MARK: - NowPlayingView

/// The Playing (and paused) state: header, progress, compact controls and
/// footer, with an optional reconnecting banner on top, and the list section
/// (album tracks / queue) and the ask section between the controls and the footer.
struct NowPlayingView: View {
    let zone: Zone
    let isPlaying: Bool
    let artwork: Data?
    let elapsedSec: Int
    let totalSec: Int
    /// Roon delivers volume on the output's declared range (e.g. -80…-3 for HQPlayer
    /// in dB). nil = output has no volume control, or "Show volume slider" is off.
    let volume: Zone.Volume?
    let withReconnectingBanner: Bool
    /// "Track N of M" (album mode with "Show Track N of M" on), else nil.
    var caption: String? = nil
    /// The list section; nil when "Show track list or queue" is off.
    var trackList: TrackListSection? = nil
    /// The ask field and its result, under the list; nil hides it.
    var ask: AskSection? = nil

    var onTogglePlay: () -> Void = {}
    var onPrevious: () -> Void = {}
    var onNext: () -> Void = {}
    var onVolumeChange: (Int) -> Void = { _ in }
    var onMuteToggle: (Bool) -> Void = { _ in }
    var onPrefs: () -> Void = {}

    // MARK: Computed helpers

    private var trackTitle: String {
        zone.nowPlaying?.threeLine?.line1
            ?? zone.nowPlaying?.twoLine?.line1
            ?? zone.nowPlaying?.oneLine?.line1
            ?? "Unknown Track"
    }

    private var artistName: String {
        zone.nowPlaying?.threeLine?.line2
            ?? zone.nowPlaying?.twoLine?.line2
            ?? ""
    }

    private var albumName: String {
        zone.nowPlaying?.threeLine?.line3 ?? ""
    }

    // MARK: - Body

    var body: some View {
        PopoverShell {
            VStack(spacing: 0) {
                HeaderView(
                    title: trackTitle, artist: artistName, album: albumName,
                    caption: caption, artwork: artwork, dimmed: !isPlaying
                )

                ProgressRow(elapsedSec: elapsedSec, totalSec: totalSec)
                    .padding(.top, 12)

                ControlsRow(
                    isPlaying: isPlaying,
                    transportDisabled: false,
                    volume: volume,
                    onPrevious: onPrevious,
                    onTogglePlay: onTogglePlay,
                    onNext: onNext,
                    onVolumeChange: onVolumeChange,
                    onMuteToggle: onMuteToggle
                )
                .padding(.top, 8)
            }
            .padding(PopoverSize.padding)

            if let trackList {
                trackList
            }

            if let ask {
                ask
            }
        } banner: {
            if withReconnectingBanner {
                ReconnectingBanner()
            }
        } footer: {
            PopoverFooter(zoneName: zone.displayName, onPrefs: onPrefs)
        }
    }
}

// MARK: - Preview helpers

private func makePreviewZone(
    title: String = "Turquoise Hexagon Sun",
    artist: String = "Boards of Canada",
    album: String = "Music Has the Right to Children"
) -> Zone {
    // Build via JSON so we don't need a public NowPlaying.init
    let json = """
    {
      "zone_id": "office",
      "display_name": "HQPlayer",
      "state": "playing",
      "now_playing": {
        "three_line": {"line1": \(previewJSON(title)), "line2": \(previewJSON(artist)), "line3": \(previewJSON(album))},
        "length": 307,
        "seek_position": 130
      },
      "is_seek_allowed": true,
      "is_pause_allowed": true,
      "is_play_allowed": true,
      "is_previous_allowed": true,
      "is_next_allowed": true,
      "outputs": []
    }
    """
    return try! RoonJSON.decoder.decode(Zone.self, from: Data(json.utf8))  // swiftlint:disable:this force_try
}

private func previewJSON(_ s: String) -> String {
    let data = try? JSONSerialization.data(withJSONObject: s, options: .fragmentsAllowed)
    return data.flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
}

private let previewVolume = Zone.Volume(value: -35, min: -80, max: -3, isMuted: false)

/// Light and dark side by side.
private struct LightAndDark<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            content.environment(\.colorScheme, .light)
            content.environment(\.colorScheme, .dark)
        }
        .padding(20)
        .background(LinearGradient(colors: [.blue.opacity(0.4), .pink.opacity(0.4)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
    }
}

// MARK: - Previews

#Preview("Playing") {
    LightAndDark {
        NowPlayingView(
            zone: makePreviewZone(), isPlaying: true, artwork: nil,
            elapsedSec: 130, totalSec: 307, volume: previewVolume,
            withReconnectingBanner: false, caption: "Track 7 of 17"
        )
    }
}

#Preview("Paused") {
    LightAndDark {
        NowPlayingView(
            zone: makePreviewZone(), isPlaying: false, artwork: nil,
            elapsedSec: 130, totalSec: 307, volume: previewVolume,
            withReconnectingBanner: false
        )
    }
}

#Preview("Long two-line title") {
    LightAndDark {
        NowPlayingView(
            zone: makePreviewZone(
                title: "Concerto for Two Violins, Strings and Continuo in D Minor, BWV 1043: II. Largo ma non tanto",
                artist: "Hilary Hahn, Margaret Batjer, Los Angeles Chamber Orchestra, Jeffrey Kahane",
                album: "Bach: Violin Concertos (Deluxe Edition with Bonus Recordings)"
            ),
            isPlaying: true, artwork: nil,
            elapsedSec: 1204, totalSec: 3725, volume: previewVolume,
            withReconnectingBanner: false, caption: "Track 2 of 9"
        )
    }
}

#Preview("No volume") {
    LightAndDark {
        NowPlayingView(
            zone: makePreviewZone(), isPlaying: true, artwork: nil,
            elapsedSec: 130, totalSec: 307, volume: nil,
            withReconnectingBanner: false
        )
    }
}

#Preview("Reconnecting banner") {
    LightAndDark {
        NowPlayingView(
            zone: makePreviewZone(), isPlaying: false, artwork: nil,
            elapsedSec: 130, totalSec: 307, volume: previewVolume,
            withReconnectingBanner: true
        )
    }
}

// MARK: - Previews with the list section

private enum ListPreview {
    static let mhtrtc: [(String, Int)] = [
        ("Wildlife Analysis", 77), ("An Eagle in Your Mind", 383), ("The Color of the Fire", 105),
        ("Telephasic Workshop", 395), ("Triangles & Rhombuses", 110), ("Sixtyten", 348),
        ("Turquoise Hexagon Sun", 307), ("Kaini Industries", 59), ("Bocuma", 95),
        ("Roygbiv", 151), ("Rue the Whirl", 399), ("Aquarius", 358), ("Olson", 91),
        ("Pete Standing Alone", 371), ("Smokes Quantity", 187), ("Open the Light", 425),
        ("One Very Important Thought", 74),
    ]

    static func album(count: Int = 17, current: Int = 7) -> PlaybackList {
        let rows = mhtrtc.prefix(count).enumerated().map { i, t -> ListRow in
            let n = i + 1
            let phase: ListRow.Phase = n < current ? .played : (n == current ? .current : .upcoming)
            return ListRow(id: "album-\(i)", number: n, title: t.0, subtitle: nil, lengthSec: t.1,
                           imageKey: nil, phase: phase, jump: phase == .current ? nil : .queueItem(n))
        }
        return .album(rows: rows, current: current, total: count)
    }

    static let queue: PlaybackList = .queue(rows: [
        ("Avril 14th", "Aphex Twin", 125, ListRow.Phase.played), ("Kid A", "Radiohead", 284, .played),
        ("Teardrop", "Massive Attack", 329, .current), ("Roygbiv", "Boards of Canada", 151, .upcoming),
        ("Windowlicker", "Aphex Twin", 367, .upcoming), ("Glory Box", "Portishead", 308, .upcoming),
        ("Unfinished Sympathy", "Massive Attack", 308, .upcoming),
    ].enumerated().map { i, e in
        ListRow(id: "q-\(i)", number: nil, title: e.0, subtitle: e.1, lengthSec: e.2, imageKey: nil,
                phase: e.3, jump: e.3 == .upcoming ? .queueItem(i) : nil)
    })

    static func section(
        _ list: PlaybackList, detail: String, showLengths: Bool = true,
        pendingRowID: String? = nil, interactive: Bool = true
    ) -> TrackListSection {
        TrackListSection(
            list: list, isPlaying: true, showLengths: showLengths, detail: detail,
            pendingRowID: pendingRowID, jumpFailed: false, interactive: interactive,
            thumbnail: { _ in nil }
        )
    }

    static func view(
        _ section: TrackListSection, title: String = "Turquoise Hexagon Sun",
        artist: String = "Boards of Canada", album: String = "Music Has the Right to Children",
        caption: String? = "Track 7 of 17", banner: Bool = false
    ) -> NowPlayingView {
        NowPlayingView(
            zone: makePreviewZone(title: title, artist: artist, album: album),
            isPlaying: true, artwork: nil, elapsedSec: 130, totalSec: 307, volume: previewVolume,
            withReconnectingBanner: banner, caption: caption, trackList: section
        )
    }
}

#Preview("Album mode (mockup)") {
    LightAndDark { ListPreview.view(ListPreview.section(ListPreview.album(), detail: "7 of 17 · 38 min left")) }
}

#Preview("Queue mode (mockup)") {
    LightAndDark {
        ListPreview.view(ListPreview.section(ListPreview.queue, detail: "4 left · 22 min"),
                         title: "Teardrop", artist: "Massive Attack", album: "Mezzanine", caption: nil)
    }
}

#Preview("Short album") {
    LightAndDark {
        ListPreview.view(ListPreview.section(ListPreview.album(count: 3, current: 2), detail: "2 of 3 · 7 min left"),
                         title: "An Eagle in Your Mind", caption: "Track 2 of 3")
    }
}

#Preview("Lengths off") {
    LightAndDark {
        ListPreview.view(ListPreview.section(ListPreview.album(), detail: "7 of 17 · 38 min left", showLengths: false))
    }
}

#Preview("Pending row") {
    LightAndDark {
        ListPreview.view(ListPreview.section(ListPreview.album(), detail: "7 of 17 · 38 min left", pendingRowID: "album-9"))
    }
}

#Preview("Reconnecting, list disabled") {
    LightAndDark {
        ListPreview.view(ListPreview.section(ListPreview.album(), detail: "7 of 17 · 38 min left", interactive: false),
                         banner: true)
    }
}
