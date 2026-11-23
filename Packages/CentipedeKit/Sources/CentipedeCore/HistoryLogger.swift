import Foundation
import CryptoKit
import RoonKit

/// One row in the JSONL listening history. Custom Codable below maps `t` to/from
/// an ISO8601 string and the rest of the fields to snake_case.
public struct HistoryEvent: Codable, Sendable, Equatable {
    public let t: Date
    public let event: String
    public let zoneId: String
    public let zone: String
    public let track: String?
    public let artist: String?
    public let album: String?
    public let imageKey: String?
    public let lengthSec: Int?
    public let state: String?

    public init(
        t: Date,
        event: String,
        zoneId: String,
        zone: String,
        track: String? = nil,
        artist: String? = nil,
        album: String? = nil,
        imageKey: String? = nil,
        lengthSec: Int? = nil,
        state: String? = nil
    ) {
        self.t = t
        self.event = event
        self.zoneId = zoneId
        self.zone = zone
        self.track = track
        self.artist = artist
        self.album = album
        self.imageKey = imageKey
        self.lengthSec = lengthSec
        self.state = state
    }

    private enum CodingKeys: String, CodingKey {
        case t
        case event
        case zoneId = "zone_id"
        case zone
        case track
        case artist
        case album
        case imageKey = "image_key"
        case lengthSec = "length_sec"
        case state
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let s = try c.decode(String.self, forKey: .t)
        guard let date = HistoryEvent.isoFractional.date(from: s) ?? HistoryEvent.iso.date(from: s) else {
            throw DecodingError.dataCorruptedError(forKey: .t, in: c, debugDescription: "Invalid ISO8601 date: \(s)")
        }
        self.t = date
        self.event = try c.decode(String.self, forKey: .event)
        self.zoneId = try c.decode(String.self, forKey: .zoneId)
        self.zone = try c.decode(String.self, forKey: .zone)
        self.track = try c.decodeIfPresent(String.self, forKey: .track)
        self.artist = try c.decodeIfPresent(String.self, forKey: .artist)
        self.album = try c.decodeIfPresent(String.self, forKey: .album)
        self.imageKey = try c.decodeIfPresent(String.self, forKey: .imageKey)
        self.lengthSec = try c.decodeIfPresent(Int.self, forKey: .lengthSec)
        self.state = try c.decodeIfPresent(String.self, forKey: .state)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(HistoryEvent.isoFractional.string(from: t), forKey: .t)
        try c.encode(event, forKey: .event)
        try c.encode(zoneId, forKey: .zoneId)
        try c.encode(zone, forKey: .zone)
        try c.encodeIfPresent(track, forKey: .track)
        try c.encodeIfPresent(artist, forKey: .artist)
        try c.encodeIfPresent(album, forKey: .album)
        try c.encodeIfPresent(imageKey, forKey: .imageKey)
        try c.encodeIfPresent(lengthSec, forKey: .lengthSec)
        try c.encodeIfPresent(state, forKey: .state)
    }

    /// Whole-second ISO8601 (matches the schema in the public docs / issue).
    public static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    /// Fractional-second ISO8601 used on disk so multiple events written in
    /// the same wall-clock second still sort in write order on read-back.
    /// Both formats are accepted by `init(from:)`.
    public static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}

public actor HistoryLogger {
    public static var defaultPath: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("centipede", isDirectory: true)
            .appendingPathComponent("history.jsonl", isDirectory: false)
    }

    private struct LastSeen {
        var track: String?
        var album: String?
        var state: String
    }

    private let path: URL
    private var seeded = false
    private var lastSeen: [String: LastSeen] = [:]
    private var handle: FileHandle?
    private let cache: LibraryCache?
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        // Keep field order stable so JSONL diffs are predictable.
        e.outputFormatting = [.sortedKeys]
        return e
    }()

    public init(path: URL = HistoryLogger.defaultPath, cache: LibraryCache? = nil) {
        self.path = path
        self.cache = cache
    }

    /// Diffs `zones` against the last-seen state and appends rows for any
    /// track changes. Logs once per zone whose `(track, album)` pair changed,
    /// and a `stop` row when a zone transitions out of the playing state.
    public func observe(_ zones: [Zone]) async {
        seedFromTailIfNeeded()
        let now = Date()
        for zone in zones {
            let np = zone.nowPlaying
            let track = np?.threeLine?.line1 ?? np?.twoLine?.line1 ?? np?.oneLine?.line1
            let album = np?.threeLine?.line3
            let artist = np?.threeLine?.line2 ?? np?.twoLine?.line2
            let state = zone.state.rawValue
            let zoneIdRaw = zone.id.rawValue

            let prior = lastSeen[zoneIdRaw]
            let trackChanged = prior == nil
                ? (track != nil)
                : (prior!.track != track || prior!.album != album)

            if trackChanged, let track, !track.isEmpty {
                let event = HistoryEvent(
                    t: now,
                    event: "track_change",
                    zoneId: zoneIdRaw,
                    zone: zone.displayName,
                    track: track,
                    artist: artist,
                    album: album,
                    imageKey: np?.imageKey?.rawValue,
                    lengthSec: np?.length,
                    state: state
                )
                append(event)
                // Mirror into the library cache (best-effort — never block
                // playback on cache writes). Synthetic IDs derived from the
                // (artist|album|track) tuple keep rows stable across plays
                // until a real walk supplies a roon_id.
                if let cache {
                    let artistKey = artist ?? ""
                    let albumKey  = album  ?? ""
                    let synthArtist = synthId("artist", parts: [artistKey])
                    let synthAlbum  = synthId("album",  parts: [artistKey, albumKey])
                    let synthTrack  = synthId("track",  parts: [artistKey, albumKey, track])
                    try? await cache.upsertArtist(CachedArtist(
                        roonId: synthArtist,
                        name: artistKey,
                        source: "roon-live",
                        lastSeen: now
                    ))
                    try? await cache.upsertAlbum(CachedAlbum(
                        roonId: synthAlbum,
                        title: albumKey,
                        artistId: synthArtist,
                        source: "roon-live",
                        lastSeen: now
                    ))
                    try? await cache.upsertTrack(CachedTrack(
                        roonId: synthTrack,
                        title: track,
                        albumId: synthAlbum,
                        artistId: synthArtist,
                        lengthSec: np?.length,
                        imageKey: np?.imageKey?.rawValue,
                        lastSeen: now
                    ))
                }
            } else if let prior, prior.state == "playing", state == "stopped" {
                // Stop event carries no track fields — the stop happens AFTER
                // the prior track, so attaching them would mis-attribute it.
                let event = HistoryEvent(
                    t: now,
                    event: "stop",
                    zoneId: zoneIdRaw,
                    zone: zone.displayName,
                    state: state
                )
                append(event)
            }

            lastSeen[zoneIdRaw] = LastSeen(track: track, album: album, state: state)
        }
    }

    /// Seeds `lastSeen` per zone from the newest rows of the history file, so
    /// a relaunch does not re-log the track a zone is still on (possibly
    /// paused). A zone whose newest row is a `stop` is seeded as stopped.
    /// Runs once, before the first `observe`.
    private func seedFromTailIfNeeded() {
        guard !seeded else { return }
        seeded = true
        guard let all = try? readAllSync() else { return }
        var done: Set<String> = []
        var stoppedZones: Set<String> = []
        for ev in all {   // newest first
            guard !done.contains(ev.zoneId) else { continue }
            if ev.event == "stop" { stoppedZones.insert(ev.zoneId); continue }
            guard ev.event == "track_change" else { continue }
            done.insert(ev.zoneId)
            let stopped = stoppedZones.contains(ev.zoneId)
            if lastSeen[ev.zoneId] == nil {
                lastSeen[ev.zoneId] = LastSeen(track: ev.track, album: ev.album,
                                               state: stopped ? "stopped" : (ev.state ?? "playing"))
            }
        }
    }

    /// Reads all events back, newest first. File order breaks timestamp ties,
    /// so two events written in the same millisecond stay in write order.
    public func readAll() async throws -> [HistoryEvent] {
        try readAllSync()
    }

    private func readAllSync() throws -> [HistoryEvent] {
        guard FileManager.default.fileExists(atPath: path.path) else { return [] }
        let data = try Data(contentsOf: path)
        guard !data.isEmpty else { return [] }
        let text = String(decoding: data, as: UTF8.self)
        let decoder = JSONDecoder()
        var indexed: [(idx: Int, ev: HistoryEvent)] = []
        for (i, line) in text.split(separator: "\n", omittingEmptySubsequences: true).enumerated() {
            guard let lineData = line.data(using: .utf8) else { continue }
            if let ev = try? decoder.decode(HistoryEvent.self, from: lineData) {
                indexed.append((i, ev))
            }
        }
        return indexed
            .sorted { lhs, rhs in
                if lhs.ev.t != rhs.ev.t { return lhs.ev.t > rhs.ev.t }
                return lhs.idx > rhs.idx
            }
            .map(\.ev)
    }

    /// Deterministic synthetic id for an (artist|album|track) tuple. Used to
    /// stamp library-cache rows when we don't have a real Roon `roon_id` yet.
    /// A later walk will produce a real id; the synth row coexists peacefully
    /// because `ON CONFLICT(roon_id)` keys on the full id.
    private func synthId(_ kind: String, parts: [String]) -> String {
        let joined = parts.joined(separator: "|")
        let digest = SHA256.hash(data: Data(joined.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "synth:\(kind):\(hex)"
    }

    private func append(_ event: HistoryEvent) {
        do {
            let h = try openHandle()
            var line = try encoder.encode(event)
            line.append(0x0A) // '\n'
            try h.write(contentsOf: line)
        } catch {
            // Logging history must never block playback. Drop on the floor.
        }
    }

    private func openHandle() throws -> FileHandle {
        if let handle { return handle }
        let dir = path.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: path.path) {
            FileManager.default.createFile(atPath: path.path, contents: nil)
        }
        let h = try FileHandle(forWritingTo: path)
        try h.seekToEnd()
        handle = h
        return h
    }
}
