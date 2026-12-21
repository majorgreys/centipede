import Foundation

/// The `range` values ListenBrainz's stats endpoints accept (all checked
/// against the live API on 2026-12-21).
public enum ListenBrainzRange: String, CaseIterable, Sendable {
    case thisWeek = "this_week", thisMonth = "this_month", thisYear = "this_year"
    case week, month, quarter, year
    case halfYearly = "half_yearly"
    case allTime = "all_time"
}

/// Which `/1/stats/user/{user}/…` list to read.
public enum LBStatKind: String, Sendable {
    case artists, releases, recordings
}

/// One row of a stats list. `name` is the artist, release or track name;
/// `artist` is set for releases and recordings, `release` for recordings.
public struct LBStatEntry: Sendable, Equatable {
    public let name: String
    public let artist: String?
    public let release: String?
    public let listenCount: Int
    public let mbid: String?

    public init(name: String, artist: String? = nil, release: String? = nil, listenCount: Int, mbid: String? = nil) {
        self.name = name
        self.artist = artist
        self.release = release
        self.listenCount = listenCount
        self.mbid = mbid
    }
}

/// A stats list. `pending` is true when ListenBrainz answered 204: it hasn't
/// calculated this range for the user yet.
public struct LBStats: Sendable, Equatable {
    public let entries: [LBStatEntry]
    public let pending: Bool

    public init(entries: [LBStatEntry], pending: Bool = false) {
        self.entries = entries
        self.pending = pending
    }
}

/// A listen, a loved recording or the playing-now entry. `listenedAt` is nil
/// for the latter two.
public struct LBListen: Sendable, Equatable {
    public let track: String
    public let artist: String
    public let release: String?
    public let listenedAt: Date?
    public let recordingMBID: String?

    public init(track: String, artist: String, release: String? = nil, listenedAt: Date? = nil, recordingMBID: String? = nil) {
        self.track = track
        self.artist = artist
        self.release = release
        self.listenedAt = listenedAt
        self.recordingMBID = recordingMBID
    }
}

/// Errors carry the HTTP status and the API's own `error` text only: never
/// the request headers, so never the token.
public enum ListenBrainzError: Error, Equatable, CustomStringConvertible, LocalizedError {
    case http(status: Int, message: String)
    case rateLimited(retryIn: Int?)
    case invalidResponse

    public var description: String {
        switch self {
        case .http(let status, let message): return "ListenBrainz API error \(status): \(message)"
        case .rateLimited(let s): return "ListenBrainz rate limit hit; retry in \(s.map(String.init) ?? "a few") s"
        case .invalidResponse: return "ListenBrainz sent a response Centipede couldn't read"
        }
    }

    public var errorDescription: String? { description }
}

// MARK: - Wire-format decoders

/// Empty strings (ListenBrainz sends `""` for unknown MBIDs) become nil.
func nonEmpty(_ v: Any?) -> String? {
    guard let s = v as? String, !s.isEmpty else { return nil }
    return s
}

extension LBStatEntry {
    static func decode(_ raw: [String: Any], kind: LBStatKind) -> LBStatEntry? {
        let count = raw["listen_count"] as? Int ?? 0
        switch kind {
        case .artists:
            guard let name = nonEmpty(raw["artist_name"]) else { return nil }
            return LBStatEntry(name: name, listenCount: count, mbid: nonEmpty(raw["artist_mbid"]))
        case .releases:
            guard let name = nonEmpty(raw["release_name"]) else { return nil }
            return LBStatEntry(name: name, artist: nonEmpty(raw["artist_name"]), listenCount: count,
                               mbid: nonEmpty(raw["release_mbid"]))
        case .recordings:
            guard let name = nonEmpty(raw["track_name"]) else { return nil }
            return LBStatEntry(name: name, artist: nonEmpty(raw["artist_name"]), release: nonEmpty(raw["release_name"]),
                               listenCount: count, mbid: nonEmpty(raw["recording_mbid"]))
        }
    }
}

extension LBListen {
    /// From an object holding `track_metadata` (a listen, a playing-now entry
    /// or a feedback row). `mbid` overrides the metadata's own MBID.
    static func decode(_ raw: [String: Any], mbid: String? = nil) -> LBListen? {
        guard let meta = raw["track_metadata"] as? [String: Any],
              let track = nonEmpty(meta["track_name"]),
              let artist = nonEmpty(meta["artist_name"]) else { return nil }
        let mapping = meta["mbid_mapping"] as? [String: Any]
        let info = meta["additional_info"] as? [String: Any]
        return LBListen(
            track: track,
            artist: artist,
            release: nonEmpty(meta["release_name"]),
            listenedAt: (raw["listened_at"] as? Int).map { Date(timeIntervalSince1970: TimeInterval($0)) },
            recordingMBID: mbid ?? nonEmpty(mapping?["recording_mbid"]) ?? nonEmpty(info?["recording_mbid"])
        )
    }
}
