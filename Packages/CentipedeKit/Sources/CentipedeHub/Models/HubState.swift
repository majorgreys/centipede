import Foundation

/// The hub's view of its Roon connection. (RoonKit's `Reachability` is a
/// separate, lower-level signal and is not redefined here.)
public enum RoonState: Codable, Equatable, Sendable {
    case searching
    case awaitingPairing
    case connected(coreName: String)
    case reconnecting
    case failed(String)
    case away
    case localNetworkDenied
    case disconnected

    private enum CodingKeys: String, CodingKey {
        case state, coreName = "core_name", message
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .searching: try c.encode("searching", forKey: .state)
        case .awaitingPairing: try c.encode("awaiting_pairing", forKey: .state)
        case .connected(let name):
            try c.encode("connected", forKey: .state)
            try c.encode(name, forKey: .coreName)
        case .reconnecting: try c.encode("reconnecting", forKey: .state)
        case .failed(let m):
            try c.encode("failed", forKey: .state)
            try c.encode(m, forKey: .message)
        case .away: try c.encode("away", forKey: .state)
        case .localNetworkDenied: try c.encode("local_network_denied", forKey: .state)
        case .disconnected: try c.encode("disconnected", forKey: .state)
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let state = try c.decode(String.self, forKey: .state)
        switch state {
        case "searching": self = .searching
        case "awaiting_pairing": self = .awaitingPairing
        case "connected": self = .connected(coreName: try c.decode(String.self, forKey: .coreName))
        case "reconnecting": self = .reconnecting
        case "failed": self = .failed(try c.decode(String.self, forKey: .message))
        case "away": self = .away
        case "local_network_denied": self = .localNetworkDenied
        case "disconnected": self = .disconnected
        default:
            throw DecodingError.dataCorruptedError(forKey: .state, in: c, debugDescription: "unknown roon state \(state)")
        }
    }
}

public struct HubState: Codable, Equatable, Sendable {
    public let roon: RoonState
    public let selectedZoneId: String?

    public init(roon: RoonState, selectedZoneId: String? = nil) {
        self.roon = roon
        self.selectedZoneId = selectedZoneId
    }

    private enum CodingKeys: String, CodingKey { case roon, selectedZoneId = "selected_zone_id" }
}

/// `GET /v1/health` (the only unauthenticated endpoint).
public struct HubHealth: Codable, Equatable, Sendable {
    public let hubVersion: String
    public let roon: RoonState
    public let coreName: String?
    /// The ask feature's sign-in state; absent from older hubs (and when no
    /// ask handler is installed).
    public let ask: AskHealth?

    public init(hubVersion: String, roon: RoonState, coreName: String? = nil, ask: AskHealth? = nil) {
        self.hubVersion = hubVersion
        self.roon = roon
        self.coreName = coreName
        self.ask = ask
    }

    private enum CodingKeys: String, CodingKey {
        case hubVersion = "hub_version", roon, coreName = "core_name", ask
    }
}
