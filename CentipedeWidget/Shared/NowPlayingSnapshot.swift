// What the app tells the Now Playing widget. Compiled into the app, the
// fixture host and the CentipedeWidget extension (Foundation only: the
// extension links nothing of Centipede's).
//
// The app writes `now-playing.json` and `cover.jpg` to
// `~/.config/centipede/widget/`; the sandboxed widget reads them through a
// read-only home-relative exception. There is no App Group: Centipede is
// self-signed and has no Team ID.
import Foundation

struct NowPlayingSnapshot: Codable, Equatable {
    enum Status: String, Codable {
        case playing, paused, stopped, away, notRunning
    }

    var version: Int = 1
    var status: Status
    var zone: String?
    var title: String?
    var artist: String?
    var album: String?
    /// The Roon image key of `cover.jpg`. nil: no cover for this snapshot.
    var coverKey: String?
    /// Refreshed by the app's heartbeat while it runs.
    var updatedAt: Date

    /// A snapshot not refreshed for this long means the app stopped without
    /// saying so (crash, force quit, shutdown).
    static let staleAfter: TimeInterval = 15 * 60

    /// `status`, or `.notRunning` once the snapshot is stale. A timestamp in
    /// the future (clock moved back) counts as fresh.
    func effectiveStatus(now: Date) -> Status {
        now.timeIntervalSince(updatedAt) > Self.staleAfter ? .notRunning : status
    }

    /// Equal apart from `updatedAt`.
    func sameContent(as other: NowPlayingSnapshot) -> Bool {
        var other = other
        other.updatedAt = updatedAt
        return self == other
    }
}

enum WidgetFiles {
    /// Relative to the user's real home (not a sandbox container's).
    static let relativeDir = ".config/centipede/widget"
    static let snapshotName = "now-playing.json"
    static let coverName = "cover.jpg"

    /// The user's home from the password database: inside the widget's
    /// sandbox `NSHomeDirectory()` is the container.
    static func realHomeDir() -> URL {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: dir), isDirectory: true)
        }
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    }

    static func defaultDir() -> URL {
        realHomeDir().appendingPathComponent(relativeDir, isDirectory: true)
    }

    /// The snapshot and, when `cover.jpg` exists, its bytes. nil when the
    /// snapshot is missing or unreadable.
    static func read(in dir: URL) -> (snapshot: NowPlayingSnapshot, cover: Data?)? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(snapshotName)),
              let snapshot = try? decoder.decode(NowPlayingSnapshot.self, from: data)
        else { return nil }
        return (snapshot, try? Data(contentsOf: dir.appendingPathComponent(coverName)))
    }

    /// Writes (or with nil removes) `cover.jpg`. Write the cover before the
    /// snapshot that names it.
    static func writeCover(_ data: Data?, in dir: URL) throws {
        let url = dir.appendingPathComponent(coverName)
        guard let data else {
            do { try FileManager.default.removeItem(at: url) } catch CocoaError.fileNoSuchFile {}
            return
        }
        try writeAtomically(data, to: url)
    }

    static func writeSnapshot(_ snapshot: NowPlayingSnapshot, in dir: URL) throws {
        try writeAtomically(try encoder.encode(snapshot), to: dir.appendingPathComponent(snapshotName))
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = .sortedKeys
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    /// A sibling temp file created `O_EXCL` 0600 (explicit `fchmod`, immune
    /// to umask), then renamed over the target. The directory is 0700.
    private static func writeAtomically(_ data: Data, to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        guard chmod(dir.path, 0o700) == 0 else { throw posixError() }
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw posixError() }
        var closed = false
        defer {
            if !closed { close(fd) }
            unlink(tmp.path)
        }
        guard fchmod(fd, 0o600) == 0 else { throw posixError() }
        try data.withUnsafeBytes { buf in
            var offset = 0
            while offset < buf.count {
                let n = write(fd, buf.baseAddress! + offset, buf.count - offset)
                guard n > 0 else { throw posixError() }
                offset += n
            }
        }
        closed = true
        guard close(fd) == 0 else { throw posixError() }
        guard rename(tmp.path, url.path) == 0 else { throw posixError() }
    }

    private static func posixError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
