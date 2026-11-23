import Foundation
import os

private let log = Logger(subsystem: "io.github.majorgreys.centipede", category: "lastfm-config")

/// Last.fm API credentials. Stored at `~/.config/centipede/lastfm.json` rather
/// than the Keychain because (a) the API key is not a session secret — it's
/// per-application and read-only, (b) portable mood-source flows want a
/// file-based fallback that doesn't require macOS, and (c) the user can
/// hand-edit / version-control / sync this file across machines.
public struct LastFMConfig: Codable, Sendable, Equatable {
    /// Last.fm API key issued at https://www.last.fm/api/account/create.
    public var apiKey: String
    /// Last.fm username whose listening data will be queried.
    public var username: String
    /// Optional shared secret. Only required for write methods (scrobbling,
    /// loved-track toggling) which v1 doesn't use.
    public var sharedSecret: String?

    public init(apiKey: String, username: String, sharedSecret: String? = nil) {
        self.apiKey = apiKey
        self.username = username
        self.sharedSecret = sharedSecret
    }

    /// `~/.config/centipede/lastfm.json`.
    public static let defaultPath: URL = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("centipede", isDirectory: true)
            .appendingPathComponent("lastfm.json", isDirectory: false)
    }()

    /// Reads the config; returns nil if the file is missing or malformed
    /// (the latter logs an error so a typo doesn't silently disable the
    /// integration).
    public static func load(from path: URL = defaultPath) -> LastFMConfig? {
        let data: Data
        do {
            data = try Data(contentsOf: path)
        } catch let err as CocoaError where err.code == .fileReadNoSuchFile {
            return nil
        } catch let err as NSError where err.domain == NSCocoaErrorDomain && err.code == NSFileReadNoSuchFileError {
            return nil
        } catch {
            log.error("lastfm config read failed at \(path.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
        do {
            return try JSONDecoder().decode(LastFMConfig.self, from: data)
        } catch {
            log.error("lastfm config JSON decode failed at \(path.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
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
}
