import XCTest
import RoonKit
@testable import CentipedeCore

final class CentipedePathsTests: XCTestCase {
    private let home = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/centipede", isDirectory: true).path

    func testLayout() {
        XCTAssertEqual(CentipedePaths.configDir.path, home)
        XCTAssertEqual(CentipedePaths.configFile.path, home + "/config.json")
        XCTAssertEqual(CentipedePaths.hqplayerConfig.path, home + "/hqplayer.json")
        XCTAssertEqual(CentipedePaths.moodsDir.path, home + "/moods")
        XCTAssertEqual(CentipedePaths.appToken.path, home + "/token")
        XCTAssertEqual(CentipedeConfig.defaultPath, CentipedePaths.configFile)
    }

    func testConsumerPathsAreDistinct() {
        let app = CentipedePaths.forApp().path
        let cli = CentipedePaths.forCLI().path
        let mcp = CentipedePaths.forMCP().path
        XCTAssertEqual(app.lastPathComponent, "token")
        XCTAssertEqual(cli.lastPathComponent, "token.cli")
        XCTAssertEqual(mcp.lastPathComponent, "token.mcp")
        XCTAssertEqual(app.deletingLastPathComponent().path, home)
        XCTAssertEqual(cli.deletingLastPathComponent().path, home)
        XCTAssertEqual(mcp.deletingLastPathComponent().path, home)
        XCTAssertEqual(Set([app.path, cli.path, mcp.path]).count, 3)
    }

    func testMCPTokenIsTokenMcpFile() {
        let expected = home + "/token.mcp"
        XCTAssertEqual(CentipedePaths.forMCP().path.path, expected)
        XCTAssertEqual(CentipedePaths.pathForToken(named: "token.mcp").path, expected)
    }
}

final class CentipedeConfigTests: XCTestCase {
    func testConfigCoreIdRoundTrips() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("config.json")
        try CentipedeConfig(coreHost: "h:9330", coreId: "abc").save(to: path)
        XCTAssertEqual(CentipedeConfig.load(from: path).coreId, "abc")

        try Data(#"{"coreHost":"h:9330"}"#.utf8).write(to: path)
        XCTAssertNil(CentipedeConfig.load(from: path).coreId)
        XCTAssertEqual(CentipedeConfig.load(from: path).coreHost, "h:9330")
    }

    func testCoreAddressParsesWhatPeopleType() {
        let cases: [(String, String?, Int?)] = [
            ("192.168.1.20", "192.168.1.20", 9330),
            (" 192.168.1.20:9330 \n", "192.168.1.20", 9330),
            ("rock.local:9100", "rock.local", 9100),
            ("http://192.168.1.20/", "192.168.1.20", 9330),
            ("ROCK-1", "ROCK-1", 9330),
            ("", nil, nil), ("   ", nil, nil), (":9330", nil, nil), ("host:", nil, nil),
            ("host:0", nil, nil), ("host:70000", nil, nil), ("host:abc", nil, nil),
            ("my rock", nil, nil), ("fe80::1", nil, nil), ("-host", nil, nil),
        ]
        for (text, host, port) in cases {
            let core = CoreAddress.parse(text)
            XCTAssertEqual(core?.host, host, "host of \(text.debugDescription)")
            XCTAssertEqual(core?.port, port, "port of \(text.debugDescription)")
        }
    }

    func testCoreAddressDisplayHidesTheDefaultPort() {
        XCTAssertEqual(CoreAddress.display("192.168.1.20:9330"), "192.168.1.20")
        XCTAssertEqual(CoreAddress.display("rock.local:9100"), "rock.local:9100")
        XCTAssertEqual(CoreAddress.display(nil), "")
        XCTAssertEqual(CoreAddress.string(for: CoreAddress.parse("rock.local")!), "rock.local:9330")
    }

    func testCoreHostWithoutAPortMeansThe9330() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("config.json")
        try CentipedeConfig(coreHost: "192.0.2.10").save(to: path)
        let core = CentipedeConfig.load(from: path).discoveredCore
        XCTAssertEqual(core?.host, "192.0.2.10")
        XCTAssertEqual(core?.port, 9330)
        try CentipedeConfig(coreHost: "not a host").save(to: path)
        XCTAssertNil(CentipedeConfig.load(from: path).discoveredCore)
    }
}

final class MoodReaderTests: XCTestCase {
    func testReadsFromInjectedDirectory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "calm".write(to: dir.appendingPathComponent("rainy.md"), atomically: true, encoding: .utf8)
        try "x".write(to: dir.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        let reader = MoodReader(directory: dir)
        XCTAssertEqual(reader.read(name: "rainy"), "calm")
        XCTAssertNil(reader.read(name: "missing"))
        XCTAssertEqual(reader.availableNames(), ["rainy"])
    }
}
