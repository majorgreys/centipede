import Foundation

/// Wire error: `{ "error": { "code", "message" } }` with the HTTP status
/// implied by the code.
public struct HubError: Error, Codable, Equatable, Sendable {
    public enum Code: String, Codable, CaseIterable, Sendable {
        case unauthorized
        /// Bad `Host` or any `Origin` header (local API hardening).
        case forbidden
        /// The path exists under another verb, or the verb is not served (`OPTIONS`).
        case methodNotAllowed = "method_not_allowed"
        case roonAway = "roon_away"
        case roonAwaitingPairing = "roon_awaiting_pairing"
        case roonDisconnected = "roon_disconnected"
        case notFound = "not_found"
        case badRequest = "bad_request"
        case upstreamError = "upstream_error"

        public var httpStatus: Int {
            switch self {
            case .unauthorized: return 401
            case .forbidden: return 403
            case .methodNotAllowed: return 405
            case .roonAway, .roonAwaitingPairing, .roonDisconnected: return 503
            case .notFound: return 404
            case .badRequest: return 400
            case .upstreamError: return 502
            }
        }
    }

    public let code: Code
    public let message: String

    public init(_ code: Code, _ message: String) {
        self.code = code
        self.message = message
    }

    public var httpStatus: Int { code.httpStatus }

    /// Confirming a plan that expired, was replaced or never existed (Decision 6).
    public static let planGone = HubError(.notFound, "That plan expired or was replaced.")

    /// An HQPlayer call that ran past `Hub.Timing.hqplayerDeadline`. There is
    /// no 504 code; the upstream (HQPlayer) is what failed, so it is a 502.
    public static let hqplayerTimedOut = HubError(.upstreamError, "HQPlayer didn't answer in time.")
}

/// The envelope actually put on the wire.
public struct HubErrorBody: Codable, Equatable, Sendable {
    public let error: HubError
    public init(_ error: HubError) { self.error = error }
}
