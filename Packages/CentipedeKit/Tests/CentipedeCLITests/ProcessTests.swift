import Foundation
import XCTest

/// Runs the built `centipede` binary. `CENTIPEDE_CONFIG_DIR` points it at an
/// empty temp dir so it never reads `~/.config`.
final class ProcessTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("cli-proc-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    /// `centipede` sits next to the test bundle in the products directory.
    private func binary() throws -> URL {
        let url = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("centipede")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: url.path), "centipede not built at \(url.path)")
        return url
    }

    private func run(_ args: [String]) throws -> (code: Int32, out: String, err: String, seconds: Double) {
        let p = Process()
        p.executableURL = try binary()
        p.arguments = args
        p.environment = ["CENTIPEDE_CONFIG_DIR": dir.path, "HOME": dir.path, "PATH": "/usr/bin:/bin"]
        let o = Pipe(), e = Pipe()
        p.standardOutput = o; p.standardError = e
        let start = Date()
        try p.run()
        p.waitUntilExit()
        let seconds = Date().timeIntervalSince(start)
        return (p.terminationStatus,
                String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
                String(decoding: e.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
                seconds)
    }

    func test_notRunningExits69ExactMessageUnder2s() throws {
        let r = try run(["zone", "list"])
        XCTAssertEqual(r.code, 69)
        XCTAssertEqual(r.err, "centipede: Centipede isn't running (start the app)\n")
        XCTAssertEqual(r.out, "")
        XCTAssertLessThan(r.seconds, 2)
    }

    func test_staleHubJsonExits69Under2s() throws {
        // hub.json pointing at a port nothing listens on.
        let json = "{\"url\":\"http://127.0.0.1:1\",\"token\":\"x\"}"
        try json.write(to: dir.appendingPathComponent("hub.json"), atomically: true, encoding: .utf8)
        let r = try run(["now-playing"])
        XCTAssertEqual(r.code, 69)
        XCTAssertEqual(r.err, "centipede: Centipede isn't running (start the app)\n")
        XCTAssertLessThan(r.seconds, 2)
    }

    func test_versionCompletionsSkillWithoutHub() throws {
        let v = try run(["--version"])
        XCTAssertEqual(v.code, 0, v.err)
        XCTAssertFalse(v.out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        for shell in ["bash", "zsh", "fish"] {
            let c = try run(["completions", shell])
            XCTAssertEqual(c.code, 0, "\(shell): \(c.err)")
            XCTAssertTrue(c.out.contains("centipede"), shell)
            // ask's flags (fish spells them `-l 'yes'`).
            let flags = shell == "fish" ? ["-l 'yes'", "-l 'queue'"] : ["--yes", "--queue"]
            XCTAssertTrue(flags.allSatisfy(c.out.contains), "\(shell): ask's flags")
        }

        let s = try run(["skill", "show"])
        XCTAssertEqual(s.code, 0, s.err)
        XCTAssertFalse(s.out.isEmpty)

        // The removed commands are gone.
        for gone in [["watch"], ["discover"], ["setup"], ["queue", "probe"]] {
            XCTAssertNotEqual(try run(gone).code, 0, "\(gone)")
        }
    }
}
