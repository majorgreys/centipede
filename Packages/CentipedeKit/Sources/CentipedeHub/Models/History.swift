import Foundation

// Shapes copied from `centipede history …`, `mood` (MCP `apply_mood`) and `lastfm`.

public struct HistoryEventInfo: Codable, Equatable, Sendable {
    /// ISO-8601 with fractional seconds (`HistoryEvent.isoFractional`).
    public let t: String
    public let event: String
    public let zoneId: String
    public let zone: String
    public let track: String?
    public let artist: String?
    public let album: String?
    public let imageKey: String?
    public let lengthSec: Int?
    public let state: String?

    public init(t: String, event: String, zoneId: String, zone: String, track: String? = nil,
                artist: String? = nil, album: String? = nil, imageKey: String? = nil,
                lengthSec: Int? = nil, state: String? = nil) {
        self.t = t; self.event = event; self.zoneId = zoneId; self.zone = zone
        self.track = track; self.artist = artist; self.album = album
        self.imageKey = imageKey; self.lengthSec = lengthSec; self.state = state
    }
    private enum CodingKeys: String, CodingKey {
        case t, event, zoneId = "zone_id", zone, track, artist, album
        case imageKey = "image_key", lengthSec = "length_sec", state
    }
}

/// `history recent / today / artist / album`: `{events}`.
public struct HistoryEvents: Codable, Equatable, Sendable {
    public let events: [HistoryEventInfo]
    public init(events: [HistoryEventInfo]) { self.events = events }
}

/// `history last`: `{event}` with an explicit `null` when nothing matched.
public struct HistoryLastResult: Codable, Equatable, Sendable {
    public let event: HistoryEventInfo?
    public init(event: HistoryEventInfo?) { self.event = event }

    private enum CodingKeys: String, CodingKey { case event }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeExplicitNull(event, forKey: .event)
    }
}

/// `GET /moods/{name}`. The CLI prints the raw text; the MCP tool returns
/// `{"prompt": …}`; the hub returns the latter shape.
public struct MoodText: Codable, Equatable, Sendable {
    public let prompt: String
    public init(prompt: String) { self.prompt = prompt }
}
