import Foundation
import XCTest
@testable import CentipedeHub
import CentipedeCore

final class HubBootstrapTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("hubboot-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    private func mode(_ url: URL) throws -> Int {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    func test_hubJsonMode0600Dir0700() throws {
        let dir = root.appendingPathComponent("centipede")
        let prepared = try HubBootstrap.prepare(configDir: dir)
        XCTAssertEqual(try mode(dir), 0o700)
        XCTAssertEqual(prepared.preferredPort, HubBootstrap.defaultPort)
        XCTAssertEqual(HubBootstrap.defaultPort, 47731)
        XCTAssertEqual(prepared.token.count, 64)
        XCTAssertTrue(prepared.token.allSatisfy { "0123456789abcdef".contains($0) })

        let old = umask(0)
        defer { umask(old) }
        try HubBootstrap.publish(port: 50123, token: prepared.token, configDir: dir)
        let file = dir.appendingPathComponent(HubBootstrap.fileName)
        XCTAssertEqual(file.lastPathComponent, "hub.json")
        XCTAssertEqual(try mode(file), 0o600)
        let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: String]
        XCTAssertEqual(obj, ["url": "http://127.0.0.1:50123", "token": prepared.token])

        // Rewriting replaces it (still 0600) and leaves no temp files behind.
        chmod(file.path, 0o644)
        try HubBootstrap.publish(port: 50124, token: "t2", configDir: dir)
        XCTAssertEqual(try mode(file), 0o600)
        let again = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: String]
        XCTAssertEqual(again?["url"], "http://127.0.0.1:50124")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["hub.json"])
    }

    func test_prepareMintsAFreshRandomToken() throws {
        let a = try HubBootstrap.prepare(configDir: root).token
        let b = try HubBootstrap.prepare(configDir: root).token
        XCTAssertNotEqual(a, b)
    }

    func test_publishCreatesMissingDir0700() throws {
        let dir = root.appendingPathComponent("a/b")
        try HubBootstrap.publish(port: 1, token: "t", configDir: dir)
        XCTAssertEqual(try mode(dir), 0o700)
    }

    func test_existingLooseDirIsTightenedTo0700() throws {
        // ~/.config/centipede already exists 0755 on upgraded installs.
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        chmod(root.path, 0o755)
        try HubBootstrap.publish(port: 1, token: "t", configDir: root)
        XCTAssertEqual(try mode(root), 0o700)
        chmod(root.path, 0o750)
        _ = try HubBootstrap.prepare(configDir: root)
        XCTAssertEqual(try mode(root), 0o700)
        // Already private: unchanged.
        chmod(root.path, 0o700)
        try HubBootstrap.publish(port: 1, token: "t", configDir: root)
        XCTAssertEqual(try mode(root), 0o700)
    }

    func test_hubFilePath() {
        XCTAssertEqual(CentipedePaths.hubFile, CentipedePaths.configDir.appendingPathComponent("hub.json"))
        XCTAssertEqual(CentipedePaths.hubFile.lastPathComponent, HubBootstrap.fileName)
    }

    // MARK: Fix round 1: quit cleanup

    func test_unpublishRemovesOnlyOurHubJson() throws {
        let dir = root.appendingPathComponent("centipede")
        let file = dir.appendingPathComponent(HubBootstrap.fileName)
        try HubBootstrap.publish(port: 50123, token: "ours", configDir: dir)

        // Another instance rewrote it meanwhile: leave theirs alone.
        try HubBootstrap.unpublish(token: "someone-else", configDir: dir)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        try HubBootstrap.unpublish(token: "ours", configDir: dir)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))

        // Already gone: not an error.
        XCTAssertNoThrow(try HubBootstrap.unpublish(token: "ours", configDir: dir))
    }
}
