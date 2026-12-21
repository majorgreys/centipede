import Foundation
import XCTest
@testable import ListenBrainz

final class ListenBrainzConfigTests: XCTestCase {
    private var dir: URL!
    private var file: URL { dir.appendingPathComponent("listenbrainz.json") }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("lb-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func write(_ s: String, mode: Int = 0o644) throws {
        try s.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path)
    }

    private func mode() throws -> Int {
        try XCTUnwrap(FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int)
    }

    func test_loadValid() throws {
        try write(#"{"username":"u","token":"t"}"#)
        XCTAssertEqual(ListenBrainzConfig.load(from: file), ListenBrainzConfig(username: "u", token: "t"))
    }

    func test_tokenOptional() throws {
        try write(#"{"username":"u"}"#)
        let cfg = try XCTUnwrap(ListenBrainzConfig.load(from: file))
        XCTAssertEqual(cfg.username, "u")
        XCTAssertNil(cfg.token)
    }

    func test_missingFileIsNil() {
        XCTAssertNil(ListenBrainzConfig.load(from: file))
    }

    func test_malformedIsNil() throws {
        try write(#"{"token":"t"}"#)
        XCTAssertNil(ListenBrainzConfig.load(from: file))
        try write("not json")
        XCTAssertNil(ListenBrainzConfig.load(from: file))
        try write(#"{"username":""}"#)
        XCTAssertNil(ListenBrainzConfig.load(from: file), "an empty username is not configured")
    }

    func test_descriptionRedactsToken() {
        let cfg = ListenBrainzConfig(username: "u", token: "t0ps3cret")
        XCTAssertFalse(String(describing: cfg).contains("t0ps3cret"))
        XCTAssertFalse(String(reflecting: cfg).contains("t0ps3cret"))
        XCTAssertTrue(String(describing: cfg).contains("u"))
    }

    func test_tightensLoosePermissionsWhenTokenPresent() throws {
        try write(#"{"username":"u","token":"t"}"#, mode: 0o644)
        XCTAssertNotNil(ListenBrainzConfig.load(from: file))
        XCTAssertEqual(try mode(), 0o600)
    }

    func test_leavesPermissionsWithoutToken() throws {
        try write(#"{"username":"u"}"#, mode: 0o644)
        XCTAssertNotNil(ListenBrainzConfig.load(from: file))
        XCTAssertEqual(try mode(), 0o644)
    }
}
