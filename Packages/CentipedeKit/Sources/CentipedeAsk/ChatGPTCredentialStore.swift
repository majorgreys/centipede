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
    /// host id) that are created only if the file is still absent, so two
    /// processes loading for the first time end with the same host id (the
    /// loser re-reads the winner's file). A file that doesn't decode is moved
    /// aside as `chatgpt.json.corrupt-<unix seconds>` (`-1`, `-2`... if that
    /// name is taken) and replaced the same way.
    ///
    /// `load()` never takes the lock, so it is safe inside `withLock`;
    /// callers doing read-modify-write wrap load+save in `withLock`.
    public func load() throws -> ChatGPTCredentials {
        for _ in 0..<5 {
            switch try read() {
            case .decoded(let creds):
                return creds
            case .missing:
                break
            case .corrupt:
                // Re-check right before moving: another process may have just recovered.
                if case .decoded(let creds) = try read() { return creds }
                try moveAside()
            }
            let creds = ChatGPTCredentials(hostId: ChatGPTCredentials.mintHostId())
            if try SecureFile.create(try Self.encoder().encode(creds), at: fileURL) { return creds }
        }
        throw POSIXError(.EAGAIN)
    }

    /// The saved credentials, or nil when the file is missing or doesn't
    /// decode. Never creates, mints or moves anything: for reads that must
    /// not touch the disk (status at launch).
    public func loadIfPresent() throws -> ChatGPTCredentials? {
        if case .decoded(let creds) = try read() { return creds }
        return nil
    }

    private enum ReadResult { case decoded(ChatGPTCredentials), missing, corrupt }

    private func read() throws -> ReadResult {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch let e as CocoaError where e.code == .fileReadNoSuchFile || e.code == .fileNoSuchFile {
            return .missing
        } catch let e as NSError where e.domain == NSPOSIXErrorDomain && e.code == Int(ENOENT) {
            return .missing
        }
        if let creds = try? Self.decoder().decode(ChatGPTCredentials.self, from: data) { return .decoded(creds) }
        return .corrupt
    }

    private func moveAside() throws {
        let base = "\(CentipedePaths.chatGPTFileName).corrupt-\(Int(Date().timeIntervalSince1970))"
        var n = 0
        while true {
            let name = n == 0 ? base : "\(base)-\(n)"
            let aside = configDir.appendingPathComponent(name, isDirectory: false)
            if !FileManager.default.fileExists(atPath: aside.path) {
                do { try FileManager.default.moveItem(at: fileURL, to: aside); return }
                catch CocoaError.fileNoSuchFile { return }  // someone else moved it
            }
            n += 1
        }
    }

    public func save(_ credentials: ChatGPTCredentials) throws {
        try SecureFile.write(try Self.encoder().encode(credentials), to: fileURL)
    }

    /// Runs `body` holding an exclusive `flock` on `chatgpt.json.lock`, so
    /// processes (app, CLI) don't interleave read-modify-write cycles.
    /// Not re-entrant: each call opens its own descriptor, so nesting
    /// `withLock` in one process deadlocks. Callers must not nest.
    func withLock<T>(_ body: () throws -> T) throws -> T {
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

    /// Like `withLock`, but `body` may suspend while the lock is held. The
    /// lock is taken with `LOCK_NB` and retried after short sleeps, so a
    /// waiter never blocks a cooperative thread (a blocking `flock` held by
    /// a task that is itself waiting for a thread would deadlock two
    /// instances in one process). Not re-entrant, like `withLock`.
    /// The wait is unbounded: the holder may be mid-request (up to one 30 s
    /// HTTP timeout). Code running on an actor must use this, never `withLock`.
    func withAsyncLock<T>(ignoringCancellation: Bool = false, _ body: () async throws -> T) async throws -> T {
        try SecureFile.ensureDirectory(configDir)
        let fd = open(lockURL.path, O_RDWR | O_CREAT, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        _ = fchmod(fd, 0o600)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            if errno == EINTR { continue }
            guard errno == EWOULDBLOCK else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            if ignoringCancellation {
                // An unstructured task isn't cancelled with us, so the sleep really sleeps.
                await Task { try? await Task.sleep(for: .milliseconds(10)) }.value
            } else {
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        defer { flock(fd, LOCK_UN) }
        return try await body()
    }
}
