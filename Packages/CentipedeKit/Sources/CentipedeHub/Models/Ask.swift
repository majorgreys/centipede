import Foundation

// Wire types for `POST /v1/ask` and `POST /v1/ask/confirm`. The ask text is
// never echoed back in an `AskResult`.

public struct AskRequest: Codable, Equatable, Sendable {
    public let text: String
    public let zone: String?

    public init(text: String, zone: String? = nil) {
        self.text = text
        self.zone = zone
    }
}

public enum AskChoice: String, Codable, Equatable, Sendable, CaseIterable {
    case run, queue, cancel
}

public struct AskConfirmRequest: Codable, Equatable, Sendable {
    public let id: String
    public let choice: AskChoice

    public init(id: String, choice: AskChoice) {
        self.id = id
        self.choice = choice
    }
}

public enum AskStatus: String, Codable, Equatable, Sendable {
    case done
    case needsConfirmation = "needs_confirmation"
    case failed
    case busy
}

public enum AskErrorCode: String, Codable, Equatable, Sendable {
    case notSignedIn = "not_signed_in"
    case planUnavailable = "plan_unavailable"
    case planLimit = "plan_limit"
    case notEligible = "not_eligible"
    case unsupported
    case network
    case timeout
    case model
}

public enum AskActionState: String, Codable, Equatable, Sendable {
    case ran, pending, failed, dropped
}

public struct AskAction: Codable, Equatable, Sendable {
    public let state: AskActionState
    public let line: String
    public let detail: String?

    public init(state: AskActionState, line: String, detail: String? = nil) {
        self.state = state
        self.line = line
        self.detail = detail
    }
}

public struct AskPending: Codable, Equatable, Sendable {
    public let id: String
    public let lines: [String]
    public let canQueue: Bool
    public let expiresInSec: Int
    /// The plan holds a play call (`play`, `play_browse_item`,
    /// `play_from_queue`): the primary button reads Play, else Continue
    /// (Decision 20). Absent on the wire decodes as false.
    public let hasPlay: Bool

    public init(id: String, lines: [String], canQueue: Bool, expiresInSec: Int, hasPlay: Bool = false) {
        self.id = id
        self.lines = lines
        self.canQueue = canQueue
        self.expiresInSec = expiresInSec
        self.hasPlay = hasPlay
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        lines = try c.decode([String].self, forKey: .lines)
        canQueue = try c.decode(Bool.self, forKey: .canQueue)
        expiresInSec = try c.decode(Int.self, forKey: .expiresInSec)
        hasPlay = try c.decodeIfPresent(Bool.self, forKey: .hasPlay) ?? false
    }

    private enum CodingKeys: String, CodingKey {
        case id, lines, canQueue = "can_queue", expiresInSec = "expires_in_sec", hasPlay = "has_play"
    }
}

public struct AskResult: Codable, Equatable, Sendable {
    public let status: AskStatus
    public let message: String?
    public let actions: [AskAction]
    public let pending: AskPending?
    public let error: AskErrorCode?

    public init(status: AskStatus, message: String? = nil, actions: [AskAction] = [],
                pending: AskPending? = nil, error: AskErrorCode? = nil) {
        self.status = status
        self.message = message
        self.actions = actions
        self.pending = pending
        self.error = error
    }

    public static func failed(_ code: AskErrorCode) -> AskResult {
        AskResult(status: .failed, error: code)
    }

    public static let busy = AskResult(status: .busy)
}

public struct AskHealth: Codable, Equatable, Sendable {
    public let signedIn: Bool
    public let model: String?

    public init(signedIn: Bool, model: String? = nil) {
        self.signedIn = signedIn
        self.model = model
    }

    private enum CodingKeys: String, CodingKey { case signedIn = "signed_in", model }
}

/// What carries out asks (the app's `AskService`). The hub holds it weakly
/// and resolves the zone before handing an ask over, so `ask` always gets a
/// concrete zone id.
public protocol AskHandling: AnyObject, Sendable {
    func ask(_ request: AskRequest) async -> AskResult
    /// Throws `HubError(.notFound)` for an unknown or expired plan id and
    /// `HubError(.badRequest)` for a choice the plan doesn't offer.
    func confirm(_ request: AskConfirmRequest) async throws -> AskResult
    /// Sign-in state and chosen model only; never credentials or the email.
    func askHealth() async -> AskHealth
}
