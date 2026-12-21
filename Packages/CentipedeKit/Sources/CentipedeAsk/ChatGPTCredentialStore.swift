import CentipedeCore
import Foundation

/// Reads and writes `<configDir>/chatgpt.json` (0600, dir 0700).
public struct ChatGPTCredentialStore: Sendable {
    public let configDir: URL

    public init(configDir: URL) {
        self.configDir = configDir
    }

    public var fileURL: URL {
        configDir.appendingPathComponent(CentipedePaths.chatGPTFileName, isDirectory: false)
    }

    var lockURL: URL { configDir.appendingPathComponent(CentipedePaths.chatGPTFileName + ".lock", isDirectory: false) }

    private static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }

    private static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    /// Loads the credentials. A missing file yields fresh credentials (new
    /// host id) that are saved. A file that doesn't decode is moved aside as
    /// `chatgpt.json.corrupt-<unix seconds>` and replaced the same way.
    public func load() throws -> ChatGPTCredentials {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch let e as CocoaError where e.code == .fileReadNoSuchFile || e.code == .fileNoSuchFile {
            return try fresh()
        } catch let e as NSError where e.domain == NSPOSIXErrorDomain && e.code == Int(ENOENT) {
            return try fresh()
        }
        if let creds = try? Self.decoder().decode(ChatGPTCredentials.self, from: data) {
            return creds
        }
        let aside = configDir.appendingPathComponent(
            "\(CentipedePaths.chatGPTFileName).corrupt-\(Int(Date().timeIntervalSince1970))", isDirectory: false)
        try? FileManager.default.removeItem(at: aside)
        try FileManager.default.moveItem(at: fileURL, to: aside)
        return try fresh()
    }

    public func save(_ credentials: ChatGPTCredentials) throws {
        try SecureFile.write(try Self.encoder().encode(credentials), to: fileURL)
    }

    private func fresh() throws -> ChatGPTCredentials {
        let creds = ChatGPTCredentials(hostId: ChatGPTCredentials.mintHostId())
        try save(creds)
        return creds
    }

    /// Runs `body` holding an exclusive `flock` on `chatgpt.json.lock`, so
    /// processes (app, CLI) don't interleave read-modify-write cycles.
    /// Not re-entrant: each call opens its own descriptor, so nesting
    /// `withLock` in one process deadlocks. Callers must not nest.
    public func withLock<T>(_ body: () throws -> T) throws -> T {
        try SecureFile.ensureDirectory(configDir)
        let fd = open(lockURL.path, O_RDWR | O_CREAT, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        _ = fchmod(fd, 0o600)
        while flock(fd, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }
}
