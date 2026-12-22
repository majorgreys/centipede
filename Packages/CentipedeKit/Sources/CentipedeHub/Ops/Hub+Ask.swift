import Foundation
import RoonKit

// Asks: handed to the injected `AskHandling` with the zone resolved.

extension Hub {
    /// Installs (or, with nil, removes) what carries out asks. Held weakly:
    /// the app owns it.
    public func setAskHandler(_ handler: (any AskHandling)?) {
        askHandler = handler
    }

    /// The text is checked first, as the router does (trimmed; empty or over
    /// 1000 characters is `400`). No handler → `failed/not_signed_in`. The
    /// zone is resolved next (the request's zone or output id, else the
    /// now-playing default); an unknown zone or no zones at all is the hub's
    /// usual `404`.
    public func ask(_ request: AskRequest) async throws -> AskResult {
        let text = try Self.askText(request.text)
        guard let handler = askHandler else { return .failed(.notSignedIn) }
        let zone: Zone
        if let id = request.zone {
            zone = try knownZone(id)
        } else {
            guard let z = defaultNowPlayingZone() else { throw lookupError(Self.noZones) }
            zone = z
        }
        return await handler.ask(AskRequest(text: text, zone: zone.id.rawValue))
    }

    /// No handler means no plan to confirm: `404`, like an expired plan.
    public func askConfirm(_ request: AskConfirmRequest) async throws -> AskResult {
        guard let handler = askHandler else { throw HubError.planGone }
        return try await handler.confirm(request)
    }

    static let maxAskTextLength = 1000

    /// The ask text rule (Decision 7), shared by the router and `ask`:
    /// trimmed; empty or over `maxAskTextLength` characters is `400`.
    static func askText(_ raw: String) throws -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw HubError(.badRequest, "text must not be empty") }
        guard text.count <= maxAskTextLength else {
            throw HubError(.badRequest, "text must be at most \(maxAskTextLength) characters")
        }
        return text
    }
}
