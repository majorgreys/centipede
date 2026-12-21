import Foundation

/// Private-file writes for secrets: 0600 files in 0700 directories.
public enum SecureFile {
    /// Writes `data` to a sibling temp file created O_EXCL, `fchmod`ed 0600,
    /// fsynced, then renamed over `url`. The directory is created 0700 if missing.
    public static func write(_ data: Data, to url: URL) throws {
        _ = try write(data, to: url, replacing: true)
    }

    /// Like `write`, but only if `url` doesn't exist yet (the temp file is
    /// hard-linked into place). Returns false, leaving the existing file
    /// untouched, when another writer got there first.
    public static func create(_ data: Data, at url: URL) throws -> Bool {
        try write(data, to: url, replacing: false)
    }

    @discardableResult
    private static func write(_ data: Data, to url: URL, replacing: Bool) throws -> Bool {
        try ensureDirectory(url.deletingLastPathComponent())
        let tmp = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw posixError() }
        defer { unlink(tmp.path) }
        do {
            guard fchmod(fd, 0o600) == 0 else { throw posixError() }
            try data.withUnsafeBytes { buf in
                var off = 0
                while off < buf.count {
                    let n = Darwin.write(fd, buf.baseAddress! + off, buf.count - off)
                    if n < 0 {
                        if errno == EINTR { continue }
                        throw posixError()
                    }
                    off += n
                }
            }
            guard fsync(fd) == 0 else { throw posixError() }
            close(fd)
        } catch {
            close(fd)
            throw error
        }
        if replacing {
            guard rename(tmp.path, url.path) == 0 else { throw posixError() }
            return true
        }
        if link(tmp.path, url.path) == 0 { return true }
        if errno == EEXIST { return false }
        throw posixError()
    }

    /// Creates the directory (and parents) with mode 0700 if it doesn't exist.
    public static func ensureDirectory(_ url: URL) throws {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) { return }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        // createDirectory's attributes are subject to umask; make it exact.
        guard chmod(url.path, 0o700) == 0 else { throw posixError() }
    }

    private static func posixError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
