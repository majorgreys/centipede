import XCTest
import RoonKit
@testable import CentipedeCore

private final class FakeProbe: CoreProbing, @unchecked Sendable {
    private let lock = NSLock()
    private let result: ProbeResult
    private var _calls = 0
    private var _expected: [String?] = []

    init(_ result: ProbeResult) { self.result = result }

    var calls: Int { lock.withLock { _calls } }
    var expected: [String?] { lock.withLock { _expected } }

    func probe(_ core: DiscoveredCore, expectedCoreId: String?) async -> ProbeResult {
        lock.withLock {
            _calls += 1
            _expected.append(expectedCoreId)
        }
        return result
    }
}

final class CoreGateTests: XCTestCase {
    private let core = DiscoveredCore(hostPort: "192.0.2.10:9330")!

    func testReachablePasses() async throws {
        let probe = FakeProbe(.reachable(coreId: "abc"))
        try await CoreGate.check(core, expectedCoreId: "abc", probe: probe)
    }

    func testUnreachableThrowsWithHost() async {
        let probe = FakeProbe(.unreachable)
        do {
            try await CoreGate.check(core, expectedCoreId: nil, probe: probe)
            XCTFail("expected CoreUnreachable")
        } catch {
            XCTAssertEqual(error as? CoreUnreachable, CoreUnreachable(coreHost: "192.0.2.10:9330"))
        }
    }

    func testDeniedThrows() async {
        let probe = FakeProbe(.localNetworkDenied)
        do {
            try await CoreGate.check(core, expectedCoreId: "mine", probe: probe)
            XCTFail("expected CoreUnreachable")
        } catch {
            XCTAssertEqual(error as? CoreUnreachable, CoreUnreachable(coreHost: "192.0.2.10:9330"))
        }
    }

    func testWrongCoreThrowsWithFoundId() async {
        let probe = FakeProbe(.wrongCore(coreId: "other"))
        do {
            try await CoreGate.check(core, expectedCoreId: "mine", probe: probe)
            XCTFail("expected CoreUnreachable")
        } catch {
            XCTAssertEqual(error as? CoreUnreachable,
                           CoreUnreachable(coreHost: "192.0.2.10:9330", foundCoreId: "other"))
        }
    }

    // MARK: CLI message

    private let configPath = URL(fileURLWithPath: NSHomeDirectory() + "/.config/centipede/config.json")
    private let tokenPath = URL(fileURLWithPath: NSHomeDirectory() + "/.config/centipede/token.cli")

    /// "Away" (and a foreign network reusing the address) keeps the exact
    /// one-line message.
    func testCLIMessage_unreachable_isTheExactSingleLine() {
        let msg = CoreUnreachable(coreHost: "192.0.2.10:9330")
            .cliMessage(configPath: configPath, tokenPath: tokenPath)
        XCTAssertEqual(msg, "centipede: Roon Core not reachable (192.0.2.10:9330)")
    }

    func testCLIMessage_wrongCore_keepsFirstLine_andAddsRepairSteps() throws {
        let msg = CoreUnreachable(coreHost: "192.0.2.10:9330", foundCoreId: "other")
            .cliMessage(configPath: configPath, tokenPath: tokenPath)
        let lines = msg.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0], "centipede: Roon Core not reachable (192.0.2.10:9330)")
        let hint = lines[1]
        XCTAssertTrue(hint.hasPrefix("centipede: A different Roon Core answered at 192.0.2.10:9330"), hint)
        XCTAssertTrue(hint.contains("remove \"coreId\" from ~/.config/centipede/config.json"), hint)
        XCTAssertTrue(hint.contains("delete ~/.config/centipede/token.cli"), hint)
        XCTAssertTrue(hint.contains("click Enable in Roon"), hint)
    }

    /// The defaults are the CLI's real files.
    func testWrongCoreHint_defaultPaths_areConfigAndCLIToken() throws {
        let hint = try XCTUnwrap(CoreUnreachable(coreHost: "h:1", foundCoreId: "x").wrongCoreHint())
        XCTAssertTrue(hint.contains("~/.config/centipede/config.json"), hint)
        XCTAssertTrue(hint.contains("~/.config/centipede/token.cli"), hint)
        XCTAssertNil(CoreUnreachable(coreHost: "h:1").wrongCoreHint())
    }

    /// The gate must only probe: no connect/register, so a later pairing wait
    /// in `RoonClient.connect` can't be cut off by it.
    func testGateDoesNotTimeOutPairing() async throws {
        let probe = FakeProbe(.reachable(coreId: "new"))
        try await CoreGate.check(core, expectedCoreId: nil, probe: probe)
        XCTAssertEqual(probe.calls, 1)
        XCTAssertEqual(probe.expected.count, 1)
        XCTAssertNil(probe.expected[0])
    }
}
