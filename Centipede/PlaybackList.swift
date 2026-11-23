import Foundation
import RoonKit

// Pure logic for the popover's list section: decides between the album's
// track list, the play queue, or nothing, and keeps the session's play
// history.

/// How a click on a row is carried out.
enum JumpTarget: Equatable {
    /// `play_from_here` with this `queue_item_id`.
    case queueItem(Int)
    /// Re-queue the album ("Play Album"), then start from this 1-based track.
    case albumRequeue(position: Int)
}

struct ListRow: Identifiable, Equatable {
    enum Phase { case played, current, upcoming }

    let id: String
    /// Album track number (album mode only).
    let number: Int?
    let title: String
    /// Artist (queue mode only).
    let subtitle: String?
    let lengthSec: Int?
    let imageKey: ImageKey?
    let phase: Phase
    /// nil: not clickable (the current row, or no way to jump there).
    let jump: JumpTarget?
}

enum PlaybackList: Equatable {
    case none
    /// `current` is the 1-based index of the current row; `total` the album's track count.
    case album(rows: [ListRow], current: Int, total: Int)
    case queue(rows: [ListRow])

    /// The queue subscription's `max_item_count`. A queue this long may be
    /// truncated, so its tail can't be matched against the album's.
    static let queueSubscriptionLimit = 100

    /// - Parameters:
    ///   - queue: the zone's queue; `queue[0]` is the playing item, the rest upcoming.
    ///   - history: items seen playing this session, oldest first (`SessionHistory.items`).
    ///   - album: track list of the current track's album, if the browse lookup found it.
    ///   - knownLengths: `SessionHistory.lengthKey(album:title:)` -> seconds (`SessionHistory.knownLengths`).
    ///   - canJumpToPlayed: whether Roon accepts `play_from_here` for an already-played item.
    static func resolve(
        nowPlaying: NowPlaying?, queue: [QueueItem], history: [QueueItem],
        album: AlbumTrackList?, shuffle: Bool, knownLengths: [String: Int],
        canJumpToPlayed: Bool
    ) -> PlaybackList {
        // Nothing playing, or radio / no queue subscription.
        guard nowPlaying != nil, !queue.isEmpty else { return .none }

        if !shuffle, let album, queue.count < queueSubscriptionLimit,
           let list = albumMode(queue: queue, history: history, album: album,
                                knownLengths: knownLengths, canJumpToPlayed: canJumpToPlayed) {
            return list
        }
        return queueMode(queue: queue, history: history, canJumpToPlayed: canJumpToPlayed)
    }

    // MARK: Album mode

    private static func albumMode(
        queue: [QueueItem], history: [QueueItem], album: AlbumTrackList,
        knownLengths: [String: Int], canJumpToPlayed: Bool
    ) -> PlaybackList? {
        let head = queue[0]
        // Rule 1: one album, judged by album name and artwork of the current track.
        guard let albumName = head.displayAlbum,
              queue.allSatisfy({ $0.displayAlbum == albumName && $0.imageKey == head.imageKey })
        else { return nil }

        // A one-track album is "a single track": no list.
        let tracks = album.tracks
        guard tracks.count >= 2, queue.count <= tracks.count else { return nil }

        // Rule 4: the queue's titles are the album's tail, in order. Aligning
        // by the tail (not the first title match) handles repeated titles.
        let start = tracks.count - queue.count
        for (offset, item) in queue.enumerated()
        where normalize(item.displayTitle) != normalize(tracks[start + offset].title) {
            return nil
        }

        // Earlier tracks: borrow queue ids and lengths from session history
        // where its tail lines up with the album right before the current track.
        var playedIds: [Int: Int] = [:]      // album index -> queue_item_id
        var playedLengths: [Int: Int] = [:]  // album index -> seconds
        var h = history.count - 1, t = start - 1
        while h >= 0, t >= 0,
              history[h].displayAlbum == albumName,
              history[h].imageKey == head.imageKey,
              normalize(history[h].displayTitle) == normalize(tracks[t].title) {
            if let id = history[h].queueItemId { playedIds[t] = id }
            if let length = history[h].length { playedLengths[t] = length }
            h -= 1; t -= 1
        }

        // Fallback lengths are keyed by album + title, which can't tell two
        // same-titled tracks of one album apart; skip it for those (a wrong
        // duration is worse than a blank one).
        var titleCounts: [String: Int] = [:]
        for track in tracks { titleCounts[normalize(track.title), default: 0] += 1 }
        func fallbackLength(_ track: AlbumTrack) -> Int? {
            guard titleCounts[normalize(track.title)] == 1 else { return nil }
            return knownLengths[SessionHistory.lengthKey(album: albumName, title: track.title)]
        }

        let rows = tracks.enumerated().map { index, track -> ListRow in
            let phase: ListRow.Phase
            let length: Int?
            let jump: JumpTarget?
            if index < start {
                phase = .played
                length = playedLengths[index] ?? fallbackLength(track)
                if canJumpToPlayed, let id = playedIds[index] {
                    jump = .queueItem(id)
                } else {
                    jump = .albumRequeue(position: track.position)
                }
            } else {
                let item = queue[index - start]
                phase = index == start ? .current : .upcoming
                length = item.length ?? fallbackLength(track)
                // Rows without a queue_item_id are shown but not clickable;
                // the re-queue fallback is for earlier tracks only.
                jump = index == start ? nil : item.queueItemId.map(JumpTarget.queueItem)
            }
            return ListRow(
                id: "album-\(index)", number: track.position, title: track.title,
                subtitle: nil, lengthSec: length, imageKey: head.imageKey,
                phase: phase, jump: jump
            )
        }
        return .album(rows: rows, current: start + 1, total: tracks.count)
    }

    // MARK: Queue mode

    private static func queueMode(queue: [QueueItem], history: [QueueItem], canJumpToPlayed: Bool) -> PlaybackList {
        // Defensive: history should never contain a queued item, but if the
        // subscription ever does deliver played items, the queue wins.
        let queuedIds = Set(queue.compactMap(\.queueItemId))
        let played = history.filter { $0.queueItemId.map { !queuedIds.contains($0) } ?? true }

        let entries: [(QueueItem, ListRow.Phase)] =
            played.map { ($0, .played) }
            + queue.enumerated().map { ($1, $0 == 0 ? .current : .upcoming) }
        guard entries.count >= 2 else { return .none }

        var seen: Set<String> = []
        let rows = entries.enumerated().map { index, entry -> ListRow in
            let (item, phase) = entry
            let jump: JumpTarget?
            switch phase {
            case .current: jump = nil
            case .upcoming: jump = item.queueItemId.map(JumpTarget.queueItem)
            case .played: jump = canJumpToPlayed ? item.queueItemId.map(JumpTarget.queueItem) : nil
            }
            // Keyed by queue_item_id so a row keeps its id as it moves from
            // upcoming to current to played; position-keyed otherwise.
            var id = item.queueItemId.map { "q-\($0)" } ?? "pos-\(index)"
            if seen.contains(id) { id += "-\(index)" }
            seen.insert(id)
            return ListRow(
                id: id, number: nil, title: item.displayTitle, subtitle: item.displayArtist,
                lengthSec: item.length, imageKey: item.imageKey, phase: phase, jump: jump
            )
        }
        return .queue(rows: rows)
    }

    fileprivate static func normalize(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

// MARK: - Session history

/// Tracks the app has seen play in this session, built from successive queue
/// snapshots: when the head of the queue changes, the old head has played.
struct SessionHistory: Equatable {
    static let capacity = 50

    /// Oldest first, at most `capacity`.
    private(set) var items: [QueueItem] = []
    /// `lengthKey(album:title:)` -> seconds, for album rows whose queue item is gone.
    private(set) var knownLengths: [String: Int] = [:]
    /// Head of the last non-empty queue observed.
    private var lastHead: QueueItem?

    mutating func observe(queue: [QueueItem]) {
        for item in queue {
            if let length = item.length {
                knownLengths[Self.lengthKey(album: item.displayAlbum, title: item.displayTitle)] = length
            }
        }
        // An empty queue (stopped, transient) says nothing about what played.
        guard let head = queue.first else { return }
        defer { lastHead = head }
        guard let previous = lastHead, !Self.same(previous, head) else { return }

        // Jumped back to an item already in history: it and everything after
        // it are "not yet played" again.
        if let id = head.queueItemId,
           let index = items.lastIndex(where: { $0.queueItemId == id }) {
            items.removeSubrange(index...)
            return
        }
        // The old head left the queue, so it played (partly or fully). If it
        // is still queued further down, it didn't.
        if !queue.contains(where: { Self.same($0, previous) }) {
            items.append(previous)
            if items.count > Self.capacity {
                items.removeFirst(items.count - Self.capacity)
            }
        }
    }

    /// Album name + title, normalized like the album alignment, so one
    /// album's "Intro" doesn't lend its length to another's.
    static func lengthKey(album: String?, title: String) -> String {
        PlaybackList.normalize(album ?? "") + "\u{1F}" + PlaybackList.normalize(title)
    }

    mutating func reset() {
        self = SessionHistory()
    }

    private static func same(_ a: QueueItem, _ b: QueueItem) -> Bool {
        if let x = a.queueItemId, let y = b.queueItemId { return x == y }
        return a.displayTitle == b.displayTitle && a.displayAlbum == b.displayAlbum && a.imageKey == b.imageKey
    }
}

// MARK: - QueueItem display fields

extension QueueItem {
    var displayTitle: String { threeLine?.line1 ?? twoLine?.line1 ?? oneLine?.line1 ?? "" }
    var displayArtist: String? { threeLine?.line2 ?? twoLine?.line2 }
    var displayAlbum: String? { threeLine?.line3 }
}
