import Foundation

/// Events pushed over `GET /v1/events`, encoded `{"type": …, "data": …}`.
public enum HubEvent: Codable, Equatable, Sendable {
    case zones([ZoneInfo])
    case nowPlaying(NowPlaying)
    case queue(zone: String, items: [QueueEntry])
    case roon(RoonState)
    case hub(HubState)

    private enum CodingKeys: String, CodingKey { case type, data }

    /// `data` payload of the `queue` event.
    private struct QueueData: Codable { let zone: String; let items: [QueueEntry] }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .zones(let v): try c.encode("zones", forKey: .type); try c.encode(v, forKey: .data)
        case .nowPlaying(let v): try c.encode("now_playing", forKey: .type); try c.encode(v, forKey: .data)
        case .queue(let zone, let items):
            try c.encode("queue", forKey: .type)
            try c.encode(QueueData(zone: zone, items: items), forKey: .data)
        case .roon(let v): try c.encode("roon", forKey: .type); try c.encode(v, forKey: .data)
        case .hub(let v): try c.encode("hub", forKey: .type); try c.encode(v, forKey: .data)
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "zones": self = .zones(try c.decode([ZoneInfo].self, forKey: .data))
        case "now_playing": self = .nowPlaying(try c.decode(NowPlaying.self, forKey: .data))
        case "queue":
            let d = try c.decode(QueueData.self, forKey: .data)
            self = .queue(zone: d.zone, items: d.items)
        case "roon": self = .roon(try c.decode(RoonState.self, forKey: .data))
        case "hub": self = .hub(try c.decode(HubState.self, forKey: .data))
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "unknown event type \(type)")
        }
    }
}
