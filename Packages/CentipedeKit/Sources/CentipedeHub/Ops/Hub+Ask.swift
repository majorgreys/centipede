import Foundation
import RoonKit

// Asks: handed to the injected `AskHandling` with the zone resolved.

extension Hub {
    /// Installs (or, with nil, removes) what carries out asks. Held weakly:
    /// the app owns it.
    public func setAskHandler(_ handler: (any AskHandling)?) {
        askHandler = handler
    }

    /// No handler → `failed/not_signed_in`. The zone is resolved first (the
    /// request's zone or output id, else the now-playing default); an unknown
    /// zone or no zones at all is the hub's usual `404`.
    public func ask(_ request: AskRequest) async throws -> AskResult {
        guard let handler = askHandler else { return .failed(.notSignedIn) }
        let zone: Zone
        if let id = request.zone {
            zone = try knownZone(id)
        } else {
            guard let z = defaultNowPlayingZone() else { throw lookupError(Self.noZones) }
            zone = z
        }
        let text = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return await handler.ask(AskRequest(text: text, zone: zone.id.rawValue))
    }

    /// No handler means no plan to confirm: `404`, like an expired plan.
    public func askConfirm(_ request: AskConfirmRequest) async throws -> AskResult {
        guard let handler = askHandler else { throw Self.planGone }
        return try await handler.confirm(request)
    }

    static var planGone: HubError { HubError(.notFound, "That plan expired or was replaced.") }
}
