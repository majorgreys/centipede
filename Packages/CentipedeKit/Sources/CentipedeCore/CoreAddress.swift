import Foundation
import RoonKit

/// A Roon Core address as a person types it: a host name or IP address,
/// with an optional port. Used for the address field in Settings and for
/// `coreHost` in `config.json`.
public enum CoreAddress {
    /// The port a Core listens on for extensions, on every platform.
    public static let defaultPort = 9330

    /// What `parse` accepts, for the person typing.
    public static let hint = "An IP address or host name, like 192.168.1.20. Port 9330 unless you add one, like 192.168.1.20:9330."

    /// `host` or `host:port`, with surrounding spaces, a scheme (`http://`)
    /// and a trailing `/…` tolerated. nil for anything else, including an
    /// IPv6 address, which RoonKit can't put in a URL.
    public static func parse(_ text: String) -> DiscoveredCore? {
        var rest = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        if let scheme = rest.range(of: "://") { rest = rest[scheme.upperBound...] }
        if let slash = rest.firstIndex(of: "/") { rest = rest[..<slash] }
        let parts = rest.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2 else { return nil }
        let host = String(parts[0])
        guard isHost(host) else { return nil }
        var port = defaultPort
        if parts.count == 2 {
            guard let given = Int(parts[1]), (1...65535).contains(given) else { return nil }
            port = given
        }
        return DiscoveredCore(host: host, port: port, displayName: "Configured", coreId: "configured")
    }

    /// How `parse`'s result is saved as `coreHost`: always with its port.
    public static func string(for core: DiscoveredCore) -> String {
        "\(core.host):\(core.port)"
    }

    /// How a saved `coreHost` is shown in the address field: without the
    /// port when it is the default.
    public static func display(_ coreHost: String?) -> String {
        guard let coreHost, let core = parse(coreHost) else { return coreHost ?? "" }
        return core.port == defaultPort ? core.host : string(for: core)
    }

    private static func isHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.count <= 253, host.first != "-", host.first != "." else { return false }
        return host.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "-" || $0 == "."
        }
    }
}
