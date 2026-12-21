import Foundation
import os
import RoonKit

private let log = Logger(subsystem: CentipedeLog.subsystem, category: "config")

public struct CentipedeConfig: Codable, Sendable, Equatable {
    public var coreHost: String?         // "192.0.2.10:9330"
    public var selectedZoneId: String?

    /// Roon Core id (from `registry:1/register`) recorded after a successful
    /// pairing. Used to tell "my Core" from some other Core at the same address.
    /// Not the pairing token — see `PairingPersistence.loadCoreId()`.
    public var coreId: String?

    /// TCP port for the HTTP+SSE MCP transport (e.g. 8443).
    /// When `nil` (the default), `centipede-mcp` uses stdio transport.
    public var mcpHttpPort: Int?

    /// Bearer token that HTTP clients must present in the `Authorization` header.
    /// Required when `mcpHttpPort` is set.
    public var mcpAuthToken: String?

    public init(
        coreHost: String? = nil,
        selectedZoneId: String? = nil,
        coreId: String? = nil,
        mcpHttpPort: Int? = nil,
        mcpAuthToken: String? = nil
    ) {
        self.coreHost = coreHost
        self.selectedZoneId = selectedZoneId
        self.coreId = coreId
        self.mcpHttpPort = mcpHttpPort
        self.mcpAuthToken = mcpAuthToken
    }

    /// `~/.config/centipede/config.json` (XDG-style location).
    public static let defaultPath: URL = CentipedePaths.configFile

    /// Reads the config file, returning an empty config if it doesn't exist or is malformed.
    /// A genuinely missing file is silent (empty defaults are the intended state),
    /// but malformed JSON or read errors are logged so a hand-edit mistake isn't silent.
    public static func load(from path: URL = defaultPath) -> CentipedeConfig {
        let data: Data
        do {
            data = try Data(contentsOf: path)
        } catch let err as CocoaError where err.code == .fileReadNoSuchFile {
            return CentipedeConfig()
        } catch let err as NSError where err.domain == NSCocoaErrorDomain && err.code == NSFileReadNoSuchFileError {
            return CentipedeConfig()
        } catch {
            log.error("config read failed at \(path.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return CentipedeConfig()
        }
        do {
            return try JSONDecoder().decode(CentipedeConfig.self, from: data)
        } catch {
            log.error("config JSON decode failed at \(path.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return CentipedeConfig()
        }
    }

    public func save(to path: URL = defaultPath) throws {
        let dir = path.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        try data.write(to: path, options: .atomic)
    }

    /// Read-modify-write the config atomically across processes. The Centipede
    /// app and centipede-mcp can both touch this file (e.g. the app sets
    /// selectedZoneId from the menubar while MCP sets it via select_zone),
    /// and each operation is load + mutate + save — without coordination,
    /// concurrent updates lose changes ('last writer wins' on the whole file).
    ///
    /// Uses an advisory exclusive flock on a sentinel file (`config.json.lock`)
    /// rather than the config file itself, so a holding process can't be
    /// disrupted by another process atomically replacing the underlying inode
    /// during the locked window. Cooperative — only callers that go through
    /// `update(...)` participate, but that's the only RMW entry point in this
    /// codebase.
    public static func update(at path: URL = defaultPath, mutate: (inout CentipedeConfig) throws -> Void) throws {
        let dir = path.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let lockPath = path.appendingPathExtension("lock")
        let fd = open(lockPath.path, O_RDWR | O_CREAT, 0o644)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { _ = flock(fd, LOCK_UN) }

        var config = CentipedeConfig.load(from: path)
        try mutate(&config)
        try config.save(to: path)
    }

    /// `coreHost` as a Core, nil if it doesn't parse (see `CoreAddress`).
    /// Without a port it means port 9330.
    public var discoveredCore: DiscoveredCore? {
        guard let coreHost else { return nil }
        guard let core = CoreAddress.parse(coreHost) else {
            log.error("ignoring coreHost \(coreHost, privacy: .public): \(CoreAddress.hint, privacy: .public)")
            return nil
        }
        return core
    }
}
