import Foundation
import RoonKit

/// Thrown by `CoreGate.check` when the configured Core can't be confirmed at
/// its address (down, off-network, a different Core, or Local Network denied).
public struct CoreUnreachable: Error, Equatable {
    public let coreHost: String
    /// Set when a Core answered at `coreHost` but its id isn't the saved
    /// `coreId` (e.g. Roon was reinstalled at the same address). Callers still
    /// treat this as "not reachable": a foreign network that reuses the
    /// address must read the same as being away.
    public let foundCoreId: String?

    public init(coreHost: String, foundCoreId: String? = nil) {
        self.coreHost = coreHost
        self.foundCoreId = foundCoreId
    }

    /// The CLI's stderr text. The first line is the same for every cause (the
    /// "away" message); the wrong-Core case adds a
    /// second line with `wrongCoreHint`.
    public func cliMessage(
        configPath: URL = CentipedeConfig.defaultPath,
        tokenPath: URL = CentipedePaths.pathForToken(named: "token.cli")
    ) -> String {
        var message = "centipede: Roon Core not reachable (\(coreHost))"
        if let hint = wrongCoreHint(configPath: configPath, tokenPath: tokenPath) {
            message += "\ncentipede: " + hint
        }
        return message
    }

    /// One extra line for the wrong-Core case: what answered and how to
    /// re-pair if it's a reinstall. nil for every other cause.
    public func wrongCoreHint(
        configPath: URL = CentipedeConfig.defaultPath,
        tokenPath: URL = CentipedePaths.pathForToken(named: "token.cli")
    ) -> String? {
        guard foundCoreId != nil else { return nil }
        let config = (configPath.path as NSString).abbreviatingWithTildeInPath
        let token = (tokenPath.path as NSString).abbreviatingWithTildeInPath
        return "A different Roon Core answered at \(coreHost) than the one this CLI paired with. "
            + "If Roon was reinstalled there, re-pair: remove \"coreId\" from \(config), "
            + "delete \(token), then rerun and click Enable in Roon (Settings → Extensions)."
    }
}

/// Fail-fast reachability gate for short-lived callers (the CLI). Runs one
/// bounded probe and never connects or registers, so it cannot cut short a
/// pairing wait that happens later in `RoonClient.connect`.
public enum CoreGate {
    public static func check(
        _ core: DiscoveredCore,
        expectedCoreId: String?,
        probe: any CoreProbing
    ) async throws {
        switch await probe.probe(core, expectedCoreId: expectedCoreId) {
        case .reachable:
            return
        case .wrongCore(let found):
            throw CoreUnreachable(coreHost: "\(core.host):\(core.port)", foundCoreId: found)
        case .unreachable, .localNetworkDenied:
            throw CoreUnreachable(coreHost: "\(core.host):\(core.port)")
        }
    }
}
