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

/// `unsure` (centipede-62j): the pick's call was sent but hadn't answered
/// when the ask was stopped or ran out of time, so it may still happen;
/// its detail says which (`AskWording.stoppedInFlight`, `noAnswerInTime`).
public enum AskActionState: String, Codable, Equatable, Sendable {
    case ran, pending, failed, dropped, unsure

    /// A state this build doesn't know (from a newer hub) reads as `failed`,
    /// so the rest of the result still decodes.
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = AskActionState(rawValue: raw) ?? .failed
    }
}

public struct AskAction: Codable, Equatable, Sendable {
    public let state: AskActionState
    /// The whole line ("Add “X” by Y to the end of the queue"): what the CLI
    /// prints, and what the popover shows when there is no `lead`/`subject`.
    public let line: String
    public let detail: String?
    /// A pick's action phrase on its own ("Added to the end of the queue",
    /// "Not found" for a miss), so the popover can say it once for a run of
    /// picks. Nil for older data and non-pick steps. Absent on the wire = nil.
    public let lead: String?
    /// What the pick names ("“X” by Y"). Nil alongside `lead`.
    public let subject: String?
    /// The pick's title and artist apart ("X", "Y"), so the popover can set
    /// them in two tones; `subject` is both in one phrase. Nil for older
    /// data (the popover then shows `subject`) and non-pick steps; `artist`
    /// also for a pick with none (a playlist). Absent on the wire = nil.
    public let title: String?
    public let artist: String?

    public init(state: AskActionState, line: String, detail: String? = nil,
                lead: String? = nil, subject: String? = nil, title: String? = nil, artist: String? = nil) {
        self.state = state
        self.line = line
        self.detail = detail
        self.lead = lead
        self.subject = subject
        self.title = title
        self.artist = artist
    }
}

extension Array where Element == AskAction {
    /// Nothing ran and that's a failure (centipede-62j): no action ran, and
    /// one definitely failed or none may still land (`unsure`). Only picks
    /// that may still land, with nothing failed (a stop or timeout mid-call),
    /// aren't a failure. Empty: false. The CLI exits 1 for it. The confirm
    /// path says "None of the steps ran." for it unless a pick may still
    /// land beside the failure: then "Done 0 of N." (centipede-2yy).
    public var noneRan: Bool {
        guard !isEmpty, !contains(where: { $0.state == .ran }) else { return false }
        return contains { $0.state == .failed } || !contains { $0.state == .unsure }
    }
}

/// A held plan line split like `AskAction.lead` / `subject` / `title` / `artist`.
public struct AskLineParts: Codable, Equatable, Sendable {
    public let lead: String
    public let subject: String
    /// As `AskAction.title` / `artist`: nil from older builds.
    public let title: String?
    public let artist: String?

    public init(lead: String, subject: String, title: String? = nil, artist: String? = nil) {
        self.lead = lead
        self.subject = subject
        self.title = title
        self.artist = artist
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
    /// `lines` split into lead and subject, one per line, for the popover.
    /// Nil from older builds (the popover then shows `lines`).
    public let parts: [AskLineParts]?

    public init(id: String, lines: [String], canQueue: Bool, expiresInSec: Int, hasPlay: Bool = false,
                parts: [AskLineParts]? = nil) {
        self.id = id
        self.lines = lines
        self.canQueue = canQueue
        self.expiresInSec = expiresInSec
        self.hasPlay = hasPlay
        self.parts = parts
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        lines = try c.decode([String].self, forKey: .lines)
        canQueue = try c.decode(Bool.self, forKey: .canQueue)
        expiresInSec = try c.decode(Int.self, forKey: .expiresInSec)
        hasPlay = try c.decodeIfPresent(Bool.self, forKey: .hasPlay) ?? false
        parts = try c.decodeIfPresent([AskLineParts].self, forKey: .parts)
    }

    private enum CodingKeys: String, CodingKey {
        case id, lines, canQueue = "can_queue", expiresInSec = "expires_in_sec", hasPlay = "has_play", parts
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
