import Foundation
import os

private let log = Logger(subsystem: "io.github.majorgreys.centipede", category: "listenbrainz-config")

/// ListenBrainz account settings from `~/.config/centipede/listenbrainz.json`:
/// `{"username": "...", "token": "..."}`.
///
/// Every endpoint Centipede reads is public, so `token` is optional: it only
/// buys a higher rate limit. It is a secret all the same, so it never appears
/// in a description, a log line or an error, and a file that holds one is
/// kept at 0600.
public struct ListenBrainzConfig: Codable, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    /// The ListenBrainz (MusicBrainz) username whose listens are read.
    public var username: String
    /// User token from https://listenbrainz.org/settings/. Optional.
    public var token: String?

    public init(username: String, token: String? = nil) {
        self.username = username
        self.token = token
    }

    public var description: String {
        "ListenBrainzConfig(username: \(username), token: \(token == nil ? "nil" : "<redacted>"))"
    }

    public var debugDescription: String { description }

    /// Reads the config; nil when the file is missing, malformed or has an
    /// empty username. Failures log the path and the error, never the
    /// contents. A file holding a token that others can read is tightened to
    /// 0600.
    public static func load(from path: URL) -> ListenBrainzConfig? {
        let data: Data
        do {
            data = try Data(contentsOf: path)
        } catch let err as NSError where err.domain == NSCocoaErrorDomain && err.code == NSFileReadNoSuchFileError {
            return nil
        } catch {
            log.error("listenbrainz config read failed at \(path.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
        let cfg: ListenBrainzConfig
        do {
            cfg = try JSONDecoder().decode(ListenBrainzConfig.self, from: data)
        } catch {
            // DecodingError descriptions name keys and types, not values.
            log.error("listenbrainz config JSON decode failed at \(path.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
        guard !cfg.username.trimmingCharacters(in: .whitespaces).isEmpty else {
            log.error("listenbrainz config at \(path.path, privacy: .public) has an empty username")
            return nil
        }
        if let token = cfg.token, !token.isEmpty { tightenPermissions(path) }
        return cfg
    }

    private static func tightenPermissions(_ path: URL) {
        let fm = FileManager.default
        guard let mode = (try? fm.attributesOfItem(atPath: path.path))?[.posixPermissions] as? Int,
              mode & 0o077 != 0 else { return }
        do {
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
            log.notice("tightened \(path.path, privacy: .public) to 0600 (it holds a ListenBrainz token)")
        } catch {
            log.error("could not chmod \(path.path, privacy: .public) to 0600: \(error.localizedDescription, privacy: .public)")
        }
    }
}
