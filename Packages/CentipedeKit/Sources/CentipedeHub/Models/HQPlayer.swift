import Foundation

// Shapes copied from `centipede hqplayer …`.

/// `hqplayer status`. `attributes` is the raw `<Status/>` bag (string values).
public struct HQStatusInfo: Codable, Equatable, Sendable {
    public let attributes: [String: String]
    public let activeFilter: String?
    public let activeShaper: String?
    public let activeMode: String?
    public let activeRate: Int?
    public let activeBits: Int?
    public let activeChannels: Int?
    public let state: Int?
    public let position: Int?
    public let length: Int?
    public let volume: Double?

    public init(attributes: [String: String], activeFilter: String? = nil, activeShaper: String? = nil,
                activeMode: String? = nil, activeRate: Int? = nil, activeBits: Int? = nil,
                activeChannels: Int? = nil, state: Int? = nil, position: Int? = nil,
                length: Int? = nil, volume: Double? = nil) {
        self.attributes = attributes; self.activeFilter = activeFilter; self.activeShaper = activeShaper
        self.activeMode = activeMode; self.activeRate = activeRate; self.activeBits = activeBits
        self.activeChannels = activeChannels; self.state = state; self.position = position
        self.length = length; self.volume = volume
    }
    private enum CodingKeys: String, CodingKey {
        case attributes, activeFilter = "active_filter", activeShaper = "active_shaper"
        case activeMode = "active_mode", activeRate = "active_rate", activeBits = "active_bits"
        case activeChannels = "active_channels", state, position, length, volume
    }
}

public struct HQInfoResult: Codable, Equatable, Sendable {
    public let engine: String
    public let name: String
    public let platform: String
    public let product: String
    public let version: String
    public init(engine: String, name: String, platform: String, product: String, version: String) {
        self.engine = engine; self.name = name; self.platform = platform
        self.product = product; self.version = version
    }
}

public struct HQProfileInfo: Codable, Equatable, Sendable {
    public let name: String
    public let filter: String?
    public let shaping: String?
    public let mode: String?
    public let rate: Int?
    public let volumeLimit: Double?
    public init(name: String, filter: String? = nil, shaping: String? = nil, mode: String? = nil,
                rate: Int? = nil, volumeLimit: Double? = nil) {
        self.name = name; self.filter = filter; self.shaping = shaping; self.mode = mode
        self.rate = rate; self.volumeLimit = volumeLimit
    }
    private enum CodingKeys: String, CodingKey {
        case name, filter, shaping, mode, rate, volumeLimit = "volume_limit"
    }
}

/// `hqplayer list profiles`: `{profiles}`.
public struct HQProfiles: Codable, Equatable, Sendable {
    public let profiles: [HQProfileInfo]
    public init(profiles: [HQProfileInfo]) { self.profiles = profiles }
}

public struct HQListItem: Codable, Equatable, Sendable {
    public let index: String
    public let name: String
    public let value: String
    public init(index: String, name: String, value: String) {
        self.index = index; self.name = name; self.value = value
    }
}

public enum HQListKind: String, Codable, CaseIterable, Sendable {
    case filters, shapers, rates, modes
}

/// `hqplayer list <kind>`: an object with exactly one key named after the
/// kind (`filters`/`shapers` of `{index,name,value}`, `rates` of Hz ints,
/// `modes` of strings); the others are omitted.
public struct HQListResult: Codable, Equatable, Sendable {
    public let filters: [HQListItem]?
    public let shapers: [HQListItem]?
    public let rates: [Int]?
    public let modes: [String]?
    public init(filters: [HQListItem]? = nil, shapers: [HQListItem]? = nil,
                rates: [Int]? = nil, modes: [String]? = nil) {
        self.filters = filters; self.shapers = shapers; self.rates = rates; self.modes = modes
    }
}

/// `POST /hqplayer/{setting}` where setting is one of these.
public enum HQSetting: String, Codable, CaseIterable, Sendable {
    case volume, filter, shaping, rate, mode
}

/// `POST /hqplayer/{command}` (no body).
public enum HQTransportCommand: String, Codable, CaseIterable, Sendable {
    case play, pause, stop, next, previous
}

/// A typed `POST /hqplayer/{setting}` request. The setting lives in the
/// path; the body is `{"value": …}` (a number for volume/rate, else a string).
public enum HQSetRequest: Equatable, Sendable {
    case volume(Double)
    case filter(String)
    case shaping(String)
    case rate(Int)
    case mode(String)

    public var setting: HQSetting {
        switch self {
        case .volume: return .volume
        case .filter: return .filter
        case .shaping: return .shaping
        case .rate: return .rate
        case .mode: return .mode
        }
    }

    private enum CodingKeys: String, CodingKey { case value }

    /// Encode the `{value}` body.
    public func encodeBody(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .volume(let v): try c.encode(v, forKey: .value)
        case .rate(let v): try c.encode(v, forKey: .value)
        case .filter(let v), .shaping(let v), .mode(let v): try c.encode(v, forKey: .value)
        }
    }

    /// Decode the `{value}` body for the setting named in the path.
    public static func decodeBody(setting: HQSetting, from decoder: Decoder) throws -> HQSetRequest {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch setting {
        case .volume: return .volume(try c.decode(Double.self, forKey: .value))
        case .rate: return .rate(try c.decode(Int.self, forKey: .value))
        case .filter: return .filter(try c.decode(String.self, forKey: .value))
        case .shaping: return .shaping(try c.decode(String.self, forKey: .value))
        case .mode: return .mode(try c.decode(String.self, forKey: .value))
        }
    }
}
