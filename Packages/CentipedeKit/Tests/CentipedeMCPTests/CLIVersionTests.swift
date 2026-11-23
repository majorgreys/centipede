import XCTest
@testable import CentipedeCore

final class CLIVersionTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("CLIVersionTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeApp(version: String?) throws -> URL {
        let contents = dir.appendingPathComponent("X.app/Contents")
        try FileManager.default.createDirectory(
            at: contents.appendingPathComponent("Helpers"), withIntermediateDirectories: true)
        if let version {
            let plist = ["CFBundleShortVersionString": version] as NSDictionary
            try plist.write(to: contents.appendingPathComponent("Info.plist"))
        }
        return contents.appendingPathComponent("Helpers/centipede")
    }

    func testHelperInsideAppReportsAppVersion() throws {
        let exe = try makeApp(version: "1.2.3")
        XCTAssertEqual(CLIVersion.version(forExecutableAt: exe.path), "1.2.3")
    }

    func testOutsideAppIsDev() {
        XCTAssertEqual(CLIVersion.version(forExecutableAt: "/Users/x/.local/bin/centipede"), "dev")
        XCTAssertEqual(CLIVersion.version(forExecutableAt: "/x/.build/release/centipede"), "dev")
    }

    func testMissingPlistIsDev() throws {
        let exe = try makeApp(version: nil)
        XCTAssertEqual(CLIVersion.version(forExecutableAt: exe.path), "dev")
    }

    func testSymlinkIsResolved() throws {
        let exe = try makeApp(version: "4.5.6")
        FileManager.default.createFile(atPath: exe.path, contents: Data())
        let link = dir.appendingPathComponent("centipede")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: exe)
        let resolved = link.resolvingSymlinksInPath().path
        XCTAssertEqual(CLIVersion.version(forExecutableAt: resolved), "4.5.6")
    }
}
