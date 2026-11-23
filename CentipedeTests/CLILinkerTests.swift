import XCTest
@testable import CentipedeUITestHost  // fixture host (same Centipede/ sources); see project.yml

final class CLILinkerTests: XCTestCase {
    private var dir: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        dir = fm.temporaryDirectory.appendingPathComponent("CLILinkerTests-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: dir)
    }

    private var link: URL { dir.appendingPathComponent("bin/centipede") }
    private var target: URL { dir.appendingPathComponent("A.app/Contents/Helpers/centipede") }

    func testMissingCreates() throws {
        XCTAssertEqual(CLILinker.action(at: link, target: target), .create)
        try CLILinker.apply(target: target, at: link)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: link.path), target.path)
    }

    func testCorrectSymlinkLeaves() throws {
        try CLILinker.apply(target: target, at: link)
        XCTAssertEqual(CLILinker.action(at: link, target: target), .leave)
    }

    func testOtherAppSymlinkReplaces() throws {
        let other = dir.appendingPathComponent("B.app/Contents/Helpers/centipede")
        try CLILinker.apply(target: other, at: link)
        XCTAssertEqual(CLILinker.action(at: link, target: target), .replace)
        try CLILinker.apply(target: target, at: link)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: link.path), target.path)
    }

    func testUnrelatedSymlinkIsLeftAlone() throws {
        let elsewhere = dir.appendingPathComponent("elsewhere/centipede")
        try fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: link, withDestinationURL: elsewhere)
        XCTAssertEqual(CLILinker.action(at: link, target: target), .leave)
        try CLILinker.apply(target: target, at: link)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: link.path), elsewhere.path)
    }

    func testRegularFileIsLeftAlone() throws {
        try fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("binary".utf8).write(to: link)
        XCTAssertEqual(CLILinker.action(at: link, target: target), .leave)
        try CLILinker.apply(target: target, at: link)
        XCTAssertNil(try? fm.destinationOfSymbolicLink(atPath: link.path))
        XCTAssertEqual(try Data(contentsOf: link), Data("binary".utf8))
    }

    func testApplyNeverRemovesRegularFileOnReplacePath() throws {
        // A stale ".replace" decision can't clobber: apply re-checks itself.
        try fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("binary".utf8).write(to: link)
        XCTAssertEqual(try CLILinker.apply(target: target, at: link), .leave)
        XCTAssertEqual(try Data(contentsOf: link), Data("binary".utf8))
    }

    func testReplaceLeavesNoTempFiles() throws {
        let other = dir.appendingPathComponent("B.app/Contents/Helpers/centipede")
        try CLILinker.apply(target: other, at: link)
        try CLILinker.apply(target: target, at: link)
        let names = try fm.contentsOfDirectory(atPath: link.deletingLastPathComponent().path)
        XCTAssertEqual(names, ["centipede"])
    }

    // MARK: - Both helpers (centipede + centipede-mcp)

    private var app: URL { dir.appendingPathComponent("A.app") }
    private var bin: URL { dir.appendingPathComponent("bin") }

    private func makeHelpers(_ names: [String] = CLILinker.helperNames) throws {
        let helpers = app.appendingPathComponent("Contents/Helpers")
        try fm.createDirectory(at: helpers, withIntermediateDirectories: true)
        for name in names {
            let url = helpers.appendingPathComponent(name)
            try Data("#!/bin/sh\n".utf8).write(to: url)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
    }

    private func helper(_ name: String) -> String {
        app.appendingPathComponent("Contents/Helpers/\(name)").path
    }

    func testHelperNames() {
        XCTAssertEqual(CLILinker.helperNames, ["centipede", "centipede-mcp"])
    }

    func testLinkHelpersCreatesBothLinks() throws {
        try makeHelpers()
        let done = CLILinker.linkHelpers(appURL: app, binDir: bin)
        XCTAssertEqual(done, ["centipede": .create, "centipede-mcp": .create])
        for name in CLILinker.helperNames {
            XCTAssertEqual(
                try fm.destinationOfSymbolicLink(atPath: bin.appendingPathComponent(name).path),
                helper(name))
        }
        // Idempotent.
        XCTAssertEqual(
            CLILinker.linkHelpers(appURL: app, binDir: bin),
            ["centipede": .leave, "centipede-mcp": .leave])
    }

    func testLinkHelpersLeavesRegularMCPFileButLinksCLI() throws {
        // `make install-mcp` leaves a regular file at ~/.local/bin/centipede-mcp.
        try makeHelpers()
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        let mcp = bin.appendingPathComponent("centipede-mcp")
        try Data("mcp-binary".utf8).write(to: mcp)
        let done = CLILinker.linkHelpers(appURL: app, binDir: bin)
        XCTAssertEqual(done, ["centipede": .create, "centipede-mcp": .leave])
        XCTAssertNil(try? fm.destinationOfSymbolicLink(atPath: mcp.path))
        XCTAssertEqual(try Data(contentsOf: mcp), Data("mcp-binary".utf8))
        XCTAssertEqual(
            try fm.destinationOfSymbolicLink(atPath: bin.appendingPathComponent("centipede").path),
            helper("centipede"))
    }

    func testLinkHelpersRetargetsOtherAppsMCPLink() throws {
        try makeHelpers()
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        let mcp = bin.appendingPathComponent("centipede-mcp")
        let old = dir.appendingPathComponent("B.app/Contents/Helpers/centipede-mcp")
        try fm.createSymbolicLink(at: mcp, withDestinationURL: old)
        let done = CLILinker.linkHelpers(appURL: app, binDir: bin)
        XCTAssertEqual(done["centipede-mcp"], .replace)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: mcp.path), helper("centipede-mcp"))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: bin.path).sorted(), ["centipede", "centipede-mcp"])
    }

    func testLinkHelpersLeavesUnrelatedMCPSymlink() throws {
        try makeHelpers()
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        let mcp = bin.appendingPathComponent("centipede-mcp")
        let elsewhere = dir.appendingPathComponent("src/.build/release/centipede-mcp")
        try fm.createSymbolicLink(at: mcp, withDestinationURL: elsewhere)
        XCTAssertEqual(CLILinker.linkHelpers(appURL: app, binDir: bin)["centipede-mcp"], .leave)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: mcp.path), elsewhere.path)
    }

    func testLinkHelpersSkipsMissingHelper() throws {
        // An older app bundle without centipede-mcp links only the CLI.
        try makeHelpers(["centipede"])
        XCTAssertEqual(CLILinker.linkHelpers(appURL: app, binDir: bin), ["centipede": .create])
        XCTAssertFalse(fm.fileExists(atPath: bin.appendingPathComponent("centipede-mcp").path))
        XCTAssertNil(try? fm.destinationOfSymbolicLink(atPath: bin.appendingPathComponent("centipede-mcp").path))
    }

    func testEligibleInstallLocation() {
        let home = URL(fileURLWithPath: "/Users/someone")
        func ok(_ p: String) -> Bool {
            CLILinker.isEligibleInstallLocation(URL(fileURLWithPath: p), home: home)
        }
        XCTAssertTrue(ok("/Applications/Centipede.app"))
        XCTAssertTrue(ok("/Users/someone/Applications/Centipede.app"))
        XCTAssertFalse(ok("/private/var/folders/x/AppTranslocation/ABC/d/Centipede.app"))
        XCTAssertFalse(ok("/Users/someone/dev/centipede/build/Build/Products/Release/Centipede.app"))
        XCTAssertFalse(ok("/Users/someone/Library/Developer/Xcode/DerivedData/R-x/Build/Products/Debug/Centipede.app"))
        XCTAssertFalse(ok("/Applications/Sub/Centipede.app"))
        XCTAssertFalse(ok("/Users/someone/Downloads/Centipede.app"))
    }
}
