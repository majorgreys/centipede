import Foundation
import CentipedeCore
import RoonKit

// Continuous listening history: every zone's track changes are appended to
// `configDir/history.jsonl` from the hub's own zone handling, with no client
// asking. Queries read the file back.

extension Hub {
    /// Queues `zs` for the logger. Chained so updates are logged in order;
    /// the logger seeds its per-zone last-seen track from the file's tail on
    /// the first update, so a relaunch doesn't re-log the current track.
    func recordHistory(_ zs: [Zone]) {
        let previous = historyTail
        let history = history
        historyTail = Task {
            await previous?.value
            await history.observe(zs)
        }
    }

    /// All events, newest first, after pending writes have landed.
    private func historyEvents() async throws -> [HistoryEvent] {
        await historyTail?.value
        do {
            return try await history.readAll()
        } catch {
            throw HubError(.upstreamError, "Failed to read history: \(error.localizedDescription)")
        }
    }

    static func historyWindow(_ s: String) throws -> TimeInterval {
        switch s {
        case "1h": return 3_600
        case "1d": return 86_400
        case "7d": return 7 * 86_400
        case "30d": return 30 * 86_400
        default: throw HubError(.badRequest, "Invalid window '\(s)'. Allowed: 1h, 1d, 7d, 30d.")
        }
    }

    public func historyRecent(window: String, zone: String?, limit: Int) async throws -> HistoryEvents {
        let interval = try Self.historyWindow(window)
        let cutoff = Date().addingTimeInterval(-interval)
        let events = try await historyEvents()
            .filter { $0.t >= cutoff }
            .filter { zone == nil || $0.zoneId == zone }
            .prefix(max(0, limit))
        return Self.historyResult(events)
    }

    public func historyToday() async throws -> HistoryEvents {
        let cutoff = Date().addingTimeInterval(-86_400)
        return Self.historyResult(try await historyEvents().filter { $0.t >= cutoff })
    }

    public func historyArtist(_ artist: String, limit: Int) async throws -> HistoryEvents {
        let needle = artist.lowercased()
        let events = try await historyEvents()
            .filter { $0.artist?.lowercased().contains(needle) ?? false }
            .prefix(max(0, limit))
        return Self.historyResult(events)
    }

    public func historyAlbum(_ album: String, limit: Int) async throws -> HistoryEvents {
        let needle = album.lowercased()
        let events = try await historyEvents()
            .filter { $0.album?.lowercased().contains(needle) ?? false }
            .prefix(max(0, limit))
        return Self.historyResult(events)
    }

    /// Newest event whose track or album contains the given text.
    public func historyLast(track: String?, album: String?) async throws -> HistoryLastResult {
        if (track?.isEmpty ?? true) && (album?.isEmpty ?? true) {
            throw HubError(.badRequest, "At least one of track or album is required.")
        }
        let match = try await historyEvents().first { ev in
            if let t = track, !t.isEmpty, let evTrack = ev.track, evTrack.lowercased().contains(t.lowercased()) {
                return true
            }
            if let a = album, !a.isEmpty, let evAlbum = ev.album, evAlbum.lowercased().contains(a.lowercased()) {
                return true
            }
            return false
        }
        return HistoryLastResult(event: match.map(Self.historyInfo))
    }

    private static func historyResult(_ events: some Sequence<HistoryEvent>) -> HistoryEvents {
        HistoryEvents(events: events.map(historyInfo))
    }

    static func historyInfo(_ e: HistoryEvent) -> HistoryEventInfo {
        HistoryEventInfo(
            t: HistoryEvent.isoFractional.string(from: e.t), event: e.event,
            zoneId: e.zoneId, zone: e.zone, track: e.track, artist: e.artist, album: e.album,
            imageKey: e.imageKey, lengthSec: e.lengthSec, state: e.state
        )
    }
}
