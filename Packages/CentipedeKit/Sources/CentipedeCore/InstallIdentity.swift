import Foundation
import Security
import SystemConfiguration

/// This Mac's Centipede install: the id behind its Roon extension. One
/// extension per Mac (`io.github.majorgreys.centipede.<installId>`, shown as
/// `centipede (<Computer Name>)`), so several Macs on one Core don't kick
/// each other off with a shared extension id.
///
/// `installId` is 8 lowercase hex characters from `SecRandomCopyBytes`,
/// minted on first launch and kept in `<configDir>/install.json` (0600).
public struct InstallIdentity: Codable, Equatable, Sendable {
    public let installId: String

    public static let fileName = "install.json"
    public static let extensionIdPrefix = "io.github.majorgreys.centipede."

    public init(installId: String) {
        self.installId = installId
    }

    /// The Roon extension id for this install.
    public var extensionId: String { Self.extensionIdPrefix + installId }

    /// The extension's name in Roon's Settings → Extensions.
    public static func displayName(computerName: String) -> String {
        "centipede (\(computerName))"
    }

    public struct LoadError: Error, CustomStringConvertible {
        public let description: String
    }

    /// Reads `<configDir>/install.json`, minting it on first use. A file
    /// that doesn't hold a valid id is replaced (Roon will then see a new
    /// extension). The directory is created 0700 if missing.
    public static func load(configDir: URL) throws -> InstallIdentity {
        let file = configDir.appendingPathComponent(fileName, isDirectory: false)
        if let data = try readIfPresent(file) {
            if let id = try? JSONDecoder().decode(InstallIdentity.self, from: data), isValid(id.installId) {
                return id
            }
            let fresh = InstallIdentity(installId: try mintId())
            try write(fresh, to: file, replacing: true)
            return fresh
        }
        try ensureDirectory(configDir)
        let fresh = InstallIdentity(installId: try mintId())
        // Created exclusively: if another process minted one meanwhile, its id wins.
        if try write(fresh, to: file, replacing: false) { return fresh }
        guard let data = try readIfPresent(file),
              let id = try? JSONDecoder().decode(InstallIdentity.self, from: data), isValid(id.installId)
        else { throw LoadError(description: "\(file.path) appeared but holds no valid install id") }
        return id
    }

    static func isValid(_ id: String) -> Bool {
        id.count == 8 && id.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    private static func mintId() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 4)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else { throw LoadError(description: "SecRandomCopyBytes failed: \(status)") }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func readIfPresent(_ file: URL) throws -> Data? {
        do {
            return try Data(contentsOf: file)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch let e as NSError where e.domain == NSPOSIXErrorDomain && e.code == Int(ENOENT) {
            return nil
        }
    }

    private static func ensureDirectory(_ dir: URL) throws {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir) { return }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        // createDirectory's attributes are subject to umask; make it exact.
        guard chmod(dir.path, 0o700) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// Writes a sibling temp file 0600 (explicit `fchmod`), then links it into
    /// place (`replacing: false`: fails quietly, returning false, if the file
    /// exists) or renames it over the old one.
    @discardableResult
    private static func write(_ id: InstallIdentity, to url: URL, replacing: Bool) throws -> Bool {
        let data = try JSONEncoder().encode(id)
        let tmp = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { unlink(tmp.path) }
        do {
            guard fchmod(fd, 0o600) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            try data.withUnsafeBytes { buf in
                var off = 0
                while off < buf.count {
                    let n = Darwin.write(fd, buf.baseAddress! + off, buf.count - off)
                    if n < 0 {
                        if errno == EINTR { continue }
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                    off += n
                }
            }
            guard fsync(fd) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            close(fd)
        } catch {
            close(fd)
            throw error
        }
        if replacing {
            guard rename(tmp.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            return true
        }
        if link(tmp.path, url.path) == 0 { return true }
        if errno == EEXIST { return false }
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    // MARK: Computer Name

    /// The Mac's Computer Name (System Settings → General → Sharing), else
    /// the host's localized name, else "Mac".
    public static func computerName() -> String {
        computerName(
            systemConfiguration: { SCDynamicStoreCopyComputerName(nil, nil) as String? },
            host: { Host.current().localizedName }
        )
    }

    static func computerName(systemConfiguration: () -> String?, host: () -> String?) -> String {
        for candidate in [systemConfiguration(), host()] {
            if let name = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                return name
            }
        }
        return "Mac"
    }
}
