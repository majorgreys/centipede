// The Now Playing widget. Reads what the app wrote to
// ~/.config/centipede/widget/ (see Shared/NowPlayingSnapshot.swift); the app
// reloads it on every change, and it re-reads every 15 minutes on its own so
// a stale snapshot (the app stopped without saying so) shows "Centipede
// isn't running".
import AppKit
import SwiftUI
import WidgetKit

struct NowPlayingEntry: TimelineEntry {
    let date: Date
    /// nil: nothing written yet (or unreadable).
    let snapshot: NowPlayingSnapshot?
    let status: NowPlayingSnapshot.Status?
    let cover: NSImage?

    static func load(now: Date = .now, dir: URL = WidgetFiles.defaultDir()) -> NowPlayingEntry {
        guard let read = WidgetFiles.read(in: dir) else {
            return NowPlayingEntry(date: now, snapshot: nil, status: nil, cover: nil)
        }
        // Only a cover the snapshot names: never another track's.
        let cover = read.snapshot.coverKey != nil ? read.cover.flatMap(NSImage.init(data:)) : nil
        return NowPlayingEntry(date: now, snapshot: read.snapshot,
                               status: read.snapshot.effectiveStatus(now: now), cover: cover)
    }
}

struct NowPlayingProvider: TimelineProvider {
    func placeholder(in context: Context) -> NowPlayingEntry { .preview(.playing) }

    func getSnapshot(in context: Context, completion: @escaping (NowPlayingEntry) -> Void) {
        completion(context.isPreview ? .preview(.playing) : .load())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NowPlayingEntry>) -> Void) {
        let now = Date.now
        let entry = NowPlayingEntry.load(now: now)
        completion(Timeline(entries: [entry], policy: .after(now.addingTimeInterval(NowPlayingSnapshot.staleAfter))))
    }
}

@main
struct CentipedeWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "NowPlaying", provider: NowPlayingProvider()) { entry in
            NowPlayingWidgetView(entry: entry)
                .widgetURL(URL(string: "centipede://popover"))
        }
        .configurationDisplayName("Now Playing")
        .description("What's playing in Roon.")
        .supportedFamilies([.systemSmall, .systemMedium])
        .contentMarginsDisabled()
    }
}
