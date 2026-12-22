import Foundation
import CentipedeHub

/// The ask's first input: today's date, the zone, what is playing, what is up
/// next and the user's moods, then the ask. Everything "this" or "the rest of
/// this album" needs, so those asks need no lookup. No zone id: the model
/// never passes one.
public enum AskFirstMessage {
    public static let upNextLimit = 5

    public static func build(
        zones: [ZoneInfo]?, queue: QueueList?, zone: String, today: Date, moods: [String], ask: String
    ) -> String {
        let info = zones?.first { $0.id == zone }
        var lines = ["Today: \(day(today))"]
        lines.append(info.map { "Zone: \($0.displayName), \($0.state)" } ?? "Zone: unknown")
        let playing = info?.nowPlaying
        if let playing, !playing.track.isEmpty {
            let parts = [playing.track, playing.artist, playing.album].filter { !$0.isEmpty }
            lines.append("Now playing: \(parts.joined(separator: " — "))")
        } else {
            lines.append("Now playing: nothing")
        }

        var items = queue?.items ?? []
        // Roon's queue starts with the track that is playing.
        if let playing, items.first?.track == playing.track { items.removeFirst() }
        let next = items.prefix(upNextLimit).filter { !($0.track ?? "").isEmpty }
        if next.isEmpty {
            lines.append("Up next: nothing")
        } else {
            let sameAlbum = playing.map { p in !p.album.isEmpty && next.allSatisfy { $0.album == p.album } } ?? false
            let titles = next.map { e in
                [e.track, e.artist].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
            }
            lines.append("Up next\(sameAlbum ? " (same album)" : ""): \(titles.joined(separator: "; "))")
        }
        if !moods.isEmpty { lines.append("Moods: \(moods.joined(separator: ", "))") }
        return lines.joined(separator: "\n") + "\n\nAsk: \(ask)"
    }

    /// Local `yyyy-MM-dd`.
    static func day(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
