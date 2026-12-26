import AppKit
import SwiftUI
import WidgetKit

/// What the widget says on its state line, by status.
enum NowPlayingCopy {
    static func stateLine(_ status: NowPlayingSnapshot.Status?, zone: String?) -> String? {
        switch status {
        case .playing, .paused: zone
        case .stopped: zone.map { "Nothing playing · \($0)" } ?? "Nothing playing"
        case .away: "Roon Core not reachable"
        case .notRunning: "Centipede isn't running"
        case nil: "Open Centipede to see what's playing"
        }
    }

    static func icon(_ status: NowPlayingSnapshot.Status?) -> String? {
        switch status {
        case .playing: "play.fill"
        case .paused: "pause.fill"
        default: nil
        }
    }

    static func dimsCover(_ status: NowPlayingSnapshot.Status?) -> Bool {
        switch status {
        case .paused, .away, .notRunning: true
        default: false
        }
    }

    /// The track fields apply only where a track is shown.
    static func showsTrack(_ status: NowPlayingSnapshot.Status?) -> Bool {
        status != nil && status != .stopped
    }
}

struct NowPlayingWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: NowPlayingEntry

    var body: some View {
        switch family {
        case .systemSmall: SmallView(entry: entry)
        default: MediumView(entry: entry)
        }
    }
}

private struct Cover: View {
    let image: NSImage?
    let dimmed: Bool

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Rectangle().fill(.fill.tertiary)
                    .overlay(Image(systemName: "music.note").font(.largeTitle).foregroundStyle(.secondary))
            }
        }
        .opacity(dimmed ? 0.6 : 1)
    }
}

private struct StateLine: View {
    let entry: NowPlayingEntry

    var body: some View {
        let s = entry.snapshot
        if let text = NowPlayingCopy.stateLine(entry.status, zone: s?.zone) {
            HStack(spacing: 4) {
                if let icon = NowPlayingCopy.icon(entry.status) {
                    Image(systemName: icon).imageScale(.small)
                }
                Text(text).lineLimit(1)
            }
        }
    }
}

private struct MediumView: View {
    let entry: NowPlayingEntry

    var body: some View {
        let s = entry.snapshot
        let track = NowPlayingCopy.showsTrack(entry.status)
        HStack(spacing: 12) {
            Cover(image: track ? entry.cover : nil, dimmed: NowPlayingCopy.dimsCover(entry.status))
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                if track, let title = s?.title {
                    Text(title).font(.headline).lineLimit(2)
                }
                if track, let artist = s?.artist {
                    Text(artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                if track, let album = s?.album {
                    Text(album).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                StateLine(entry: entry).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

private struct SmallView: View {
    let entry: NowPlayingEntry

    var body: some View {
        let s = entry.snapshot
        let track = NowPlayingCopy.showsTrack(entry.status)
        let playingOrPaused = entry.status == .playing || entry.status == .paused
        VStack(alignment: .leading, spacing: 1) {
            Spacer(minLength: 0)
            if track, let title = s?.title {
                Text(title).font(.subheadline.bold()).lineLimit(1)
            }
            if playingOrPaused {
                HStack(spacing: 4) {
                    if let icon = NowPlayingCopy.icon(entry.status) {
                        Image(systemName: icon).imageScale(.small)
                    }
                    Text(s?.artist ?? s?.zone ?? "").lineLimit(1)
                }
                .font(.caption)
                .opacity(0.85)
            } else if let text = NowPlayingCopy.stateLine(entry.status, zone: s?.zone) {
                Text(text).font(.caption).lineLimit(2).opacity(0.85)
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .padding(10)
        .background(alignment: .bottom) {
            LinearGradient(colors: [.black.opacity(0), .black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
                .frame(maxHeight: .infinity)
                .containerRelativeFrame(.vertical) { h, _ in h * 0.45 }
        }
        .containerBackground(for: .widget) {
            Cover(image: track ? entry.cover : nil, dimmed: NowPlayingCopy.dimsCover(entry.status))
        }
    }
}

// MARK: - Previews

extension NowPlayingEntry {
    static func preview(_ status: NowPlayingSnapshot.Status?) -> NowPlayingEntry {
        let snapshot = status.map {
            NowPlayingSnapshot(status: $0, zone: "HQPlayer", title: $0 == .stopped ? nil : "Nivedan",
                               artist: $0 == .stopped ? nil : "Debashish Bhattacharya",
                               album: $0 == .stopped ? nil : "Calcutta Chronicles: Indian Slide-Guitar Odyssey",
                               coverKey: nil, updatedAt: .now)
        }
        return NowPlayingEntry(date: .now, snapshot: snapshot, status: status, cover: nil)
    }
}

#Preview("Medium", as: .systemMedium) {
    CentipedeWidget()
} timeline: {
    NowPlayingEntry.preview(.playing)
    NowPlayingEntry.preview(.paused)
    NowPlayingEntry.preview(.stopped)
    NowPlayingEntry.preview(.away)
    NowPlayingEntry.preview(.notRunning)
    NowPlayingEntry.preview(nil)
}

#Preview("Small", as: .systemSmall) {
    CentipedeWidget()
} timeline: {
    NowPlayingEntry.preview(.playing)
    NowPlayingEntry.preview(.paused)
    NowPlayingEntry.preview(.stopped)
    NowPlayingEntry.preview(.notRunning)
    NowPlayingEntry.preview(nil)
}
