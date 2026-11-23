import Foundation
import Security

/// Startup glue for the embedded hub: mint the local token, then (once the
/// server has a port) publish `{url, token}` to `<configDir>/hub.json` for the
/// CLI and MCP, which re-read it on every invocation.
public enum HubBootstrap {
    /// The port the hub tries first; `HubServer.start` falls back to an
    /// ephemeral port when it is taken.
    public static let defaultPort = 47731

    /// The file `publish` writes inside `configDir` (clients use
    /// `CentipedeCore`'s `hubFile`, the same name under `~/.config/centipede`).
    public static let fileName = "hub.json"

    public struct BootstrapError: Error, CustomStringConvertible {
        public let description: String
    }

    /// Ensures `configDir` exists and is private (0700 when created) and mints a fresh
    /// 32-byte token, hex-encoded, from `SecRandomCopyBytes`. A new token per
    /// launch: clients never cache `hub.json`, so rotation costs nothing.
    public static func prepare(configDir: URL) throws -> (token: String, preferredPort: Int) {
        try ensureDirectory(configDir)
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else { throw BootstrapError(description: "SecRandomCopyBytes failed: \(status)") }
        let token = bytes.map { String(format: "%02x", $0) }.joined()
        return (token, defaultPort)
    }

    /// Writes `<configDir>/hub.json` = `{"url": "http://127.0.0.1:<port>", "token"}`:
    /// a sibling temp file created `O_EXCL` 0600 (explicit `fchmod`, immune to
    /// umask), fsynced, then renamed over the old file.
    public static func publish(port: Int, token: String, configDir: URL) throws {
        try ensureDirectory(configDir)
        struct HubFile: Encodable { let url: String; let token: String }
        let data = try HubJSON.encoder.encode(HubFile(url: "http://127.0.0.1:\(port)", token: token))
        try writeAtomically0600(data, to: configDir.appendingPathComponent(fileName, isDirectory: false))
    }

    /// Removes `<configDir>/hub.json` at quit, but only while it still holds
    /// `token`: a newer instance that already rewrote it keeps its file. A
    /// missing or unreadable file is left as is.
    public static func unpublish(token: String, configDir: URL) throws {
        struct HubFile: Decodable { let token: String }
        let file = configDir.appendingPathComponent(fileName, isDirectory: false)
        guard let data = try? Data(contentsOf: file),
              let current = try? JSONDecoder().decode(HubFile.self, from: data),
              current.token == token
        else { return }
        if unlink(file.path) != 0, errno != ENOENT {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// Creates a missing directory (and parents) 0700. An existing directory
    /// we own loses any group/other bits (`~/.config/centipede` predates the
    /// hub and is usually 0755); one owned by someone else is left alone.
    private static func ensureDirectory(_ dir: URL) throws {
        var st = stat()
        if stat(dir.path, &st) == 0 {
            let mode = st.st_mode & 0o7777
            if st.st_uid == getuid(), mode & 0o077 != 0 {
                guard chmod(dir.path, mode & ~0o077) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            }
            return
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        // createDirectory's attributes are subject to umask; make it exact.
        guard chmod(dir.path, 0o700) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// Same pattern as RoonKit's `FileTokenPersistence.writeAtomically0600`.
    private static func writeAtomically0600(_ data: Data, to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        do {
            guard fchmod(fd, 0o600) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            try data.withUnsafeBytes { buf in
                var off = 0
                while off < buf.count {
                    let n = write(fd, buf.baseAddress! + off, buf.count - off)
                    if n < 0 {
                        if errno == EINTR { continue }
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                    off += n
                }
            }
            guard fsync(fd) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            guard rename(tmp.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            close(fd)
        } catch {
            close(fd)
            unlink(tmp.path)
            throw error
        }
    }
}
