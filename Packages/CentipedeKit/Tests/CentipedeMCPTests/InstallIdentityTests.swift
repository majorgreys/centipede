import XCTest
@testable import CentipedeCore

/// `install.json`: the per-Mac id behind the Roon extension id. Every test
/// uses a temp directory, never ~/.config.
final class InstallIdentityTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("install-identity-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private var file: URL { dir.appendingPathComponent("install.json") }

    func test_mintsEightLowercaseHexChars() throws {
        let id = try InstallIdentity.load(configDir: dir)
        XCTAssertEqual(id.installId.count, 8)
        XCTAssertTrue(id.installId.allSatisfy { "0123456789abcdef".contains($0) }, id.installId)
    }

    func test_stableAcrossLaunches() throws {
        let first = try InstallIdentity.load(configDir: dir)
        let second = try InstallIdentity.load(configDir: dir)
        XCTAssertEqual(first, second)
    }

    func test_fileIsMode0600AndDirIs0700() throws {
        _ = try InstallIdentity.load(configDir: dir)
        let fileMode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int)
        XCTAssertEqual(fileMode & 0o777, 0o600)
        let dirMode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int)
        XCTAssertEqual(dirMode & 0o777, 0o700)
    }

    func test_readsExistingFile() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(#"{"installId":"0a1b2c3d"}"#.utf8).write(to: file)
        XCTAssertEqual(try InstallIdentity.load(configDir: dir).installId, "0a1b2c3d")
    }

    func test_invalidFileIsReplaced() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(#"{"installId":"NOT-HEX!"}"#.utf8).write(to: file)
        let id = try InstallIdentity.load(configDir: dir)
        XCTAssertNotEqual(id.installId, "NOT-HEX!")
        XCTAssertEqual(try InstallIdentity.load(configDir: dir), id)
        let fileMode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int)
        XCTAssertEqual(fileMode & 0o777, 0o600)
    }

    func test_extensionIdAndDisplayName() {
        let id = InstallIdentity(installId: "0a1b2c3d")
        XCTAssertEqual(id.extensionId, "io.github.majorgreys.centipede.0a1b2c3d")
        XCTAssertEqual(InstallIdentity.displayName(computerName: "Studio Mac"), "centipede (Studio Mac)")
    }

    func test_computerNameFallbacks() {
        XCTAssertEqual(InstallIdentity.computerName(systemConfiguration: { "SC" }, host: { "Host" }), "SC")
        XCTAssertEqual(InstallIdentity.computerName(systemConfiguration: { nil }, host: { "Host" }), "Host")
        XCTAssertEqual(InstallIdentity.computerName(systemConfiguration: { "" }, host: { nil }), "Mac")
        XCTAssertEqual(InstallIdentity.computerName(systemConfiguration: { nil }, host: { "  " }), "Mac")
    }
}
