import Foundation

/// `POST /transport` command.
public enum TransportCommand: String, Codable, CaseIterable, Sendable {
    case play, pause, playpause, next, previous, stop
}

/// `POST /volume` body: exactly one of `value` (absolute) or `delta`.
public enum VolumeChange: Codable, Equatable, Sendable {
    case absolute(Int)
    case delta(Int)

    private enum CodingKeys: String, CodingKey { case value, delta }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .absolute(let v): try c.encode(v, forKey: .value)
        case .delta(let d): try c.encode(d, forKey: .delta)
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let value = try c.decodeIfPresent(Int.self, forKey: .value)
        let delta = try c.decodeIfPresent(Int.self, forKey: .delta)
        switch (value, delta) {
        case (let v?, nil): self = .absolute(v)
        case (nil, let d?): self = .delta(d)
        default:
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "exactly one of value, delta is required"))
        }
    }
}

/// `POST /repeat` `{mode}`; same words as `centipede repeat`.
public enum RepeatMode: String, Codable, CaseIterable, Sendable {
    case off, one, all
}

/// `GET /image/{key}?format=`.
public enum ImageFormat: String, Codable, CaseIterable, Sendable {
    case jpeg
    case jpegBaseline = "jpeg-baseline"
    case png
}
