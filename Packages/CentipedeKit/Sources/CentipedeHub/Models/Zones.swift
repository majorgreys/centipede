import Foundation

// Shapes copied from `centipede zone list`, `now-playing` and `queue show`.

public struct VolumeInfo: Codable, Equatable, Sendable {
    public let value: Int
    public let min: Int
    public let max: Int
    public let isMuted: Bool

    public init(value: Int, min: Int, max: Int, isMuted: Bool) {
        self.value = value; self.min = min; self.max = max; self.isMuted = isMuted
    }
    private enum CodingKeys: String, CodingKey { case value, min, max, isMuted = "is_muted" }
}

public struct OutputInfo: Codable, Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let volume: VolumeInfo?

    public init(id: String, displayName: String, volume: VolumeInfo? = nil) {
        self.id = id; self.displayName = displayName; self.volume = volume
    }
    private enum CodingKeys: String, CodingKey { case id, displayName = "display_name", volume }
}

/// The `now_playing` object inside a zone entry (track/artist/album only).
public struct ZoneNowPlaying: Codable, Equatable, Sendable {
    public let track: String
    public let artist: String
    public let album: String

    public init(track: String, artist: String, album: String) {
        self.track = track; self.artist = artist; self.album = album
    }
}

public struct ZoneInfo: Codable, Equatable, Sendable {
    public let id: String
    public let displayName: String
    /// `playing | paused | loading | stopped`.
    public let state: String
    public let outputs: [OutputInfo]
    public let nowPlaying: ZoneNowPlaying?

    public init(id: String, displayName: String, state: String, outputs: [OutputInfo], nowPlaying: ZoneNowPlaying? = nil) {
        self.id = id; self.displayName = displayName; self.state = state
        self.outputs = outputs; self.nowPlaying = nowPlaying
    }
    private enum CodingKeys: String, CodingKey {
        case id, displayName = "display_name", state, outputs, nowPlaying = "now_playing"
    }
}

public struct NowPlaying: Codable, Equatable, Sendable {
    /// Zone display name (not id), as today's CLI prints it.
    public let zone: String
    public let track: String
    public let artist: String
    public let album: String
    public let positionSec: Int
    public let lengthSec: Int
    public let state: String
    public let imageKey: String?

    public init(zone: String, track: String, artist: String, album: String,
                positionSec: Int, lengthSec: Int, state: String, imageKey: String? = nil) {
        self.zone = zone; self.track = track; self.artist = artist; self.album = album
        self.positionSec = positionSec; self.lengthSec = lengthSec; self.state = state
        self.imageKey = imageKey
    }
    private enum CodingKeys: String, CodingKey {
        case zone, track, artist, album, positionSec = "position_sec", lengthSec = "length_sec"
        case state, imageKey = "image_key"
    }
}

public struct QueueEntry: Codable, Equatable, Sendable {
    public let queueItemId: Int?
    public let lengthSec: Int?
    public let imageKey: String?
    public let track: String?
    public let artist: String?
    public let album: String?

    public init(queueItemId: Int? = nil, lengthSec: Int? = nil, imageKey: String? = nil,
                track: String? = nil, artist: String? = nil, album: String? = nil) {
        self.queueItemId = queueItemId; self.lengthSec = lengthSec; self.imageKey = imageKey
        self.track = track; self.artist = artist; self.album = album
    }
    private enum CodingKeys: String, CodingKey {
        case queueItemId = "queue_item_id", lengthSec = "length_sec", imageKey = "image_key"
        case track, artist, album
    }
}

/// Today's `queue show` / `get_queue` envelope: `{"items": [...]}`.
public struct QueueList: Codable, Equatable, Sendable {
    public let items: [QueueEntry]
    public init(items: [QueueEntry]) { self.items = items }
}
