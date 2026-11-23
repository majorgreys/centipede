import Foundation
import XCTest
import RoonKit
import CentipedeCore
@testable import CentipedeHub

/// A hub wired for the connection lifecycle: a fresh `FakeRoon` per
/// `makeRoon` call (Reset Pairing makes a second), a scripted probe and a
/// path stream the test drives.
final class ConnectionRig: @unchecked Sendable {
    static let core = "192.0.2.10:9330"
    static let timing = Hub.Timing(
        awayReprobe: .seconds(3600),          // only explicit checks / path changes probe
        confirm: .milliseconds(100),
        reconnectingDebounce: .milliseconds(150),
        connectRetry: .milliseconds(20),
        discoveryRetry: .milliseconds(20)
    )

    let dir: URL
    let probe = ScriptedProbe()
    let pairing = MemoryPairing()
    private let lock = NSLock()
    private var madeFakes: [FakeRoon] = []
    private var pathContinuations: [AsyncStream<Bool>.Continuation] = []
    private(set) var hub: Hub!

    init(coreHost: String? = ConnectionRig.core, timing: Hub.Timing = ConnectionRig.timing) throws {
        dir = try HubFixtures.tempDir()
        if let coreHost {
            try CentipedeConfig(coreHost: coreHost).save(to: dir.appendingPathComponent("config.json"))
        }
        hub = Hub(
            configDir: dir,
            extensionInfo: HubFixtures.info,
            persistence: pairing,
            makeRoon: { [unowned self] _, _, _ in
                let f = FakeRoon()
                self.lock.withLock { self.madeFakes.append(f) }
                return f
            },
            probe: probe,
            pathChanges: { [unowned self] in
                let (s, c) = AsyncStream<Bool>.makeStream()
                self.lock.withLock { self.pathContinuations.append(c) }
                return s
            },
            timing: timing
        )
    }

    var fakes: [FakeRoon] { lock.withLock { madeFakes } }
    var fake: FakeRoon { fakes[0] }

    /// A network path change on the current monitor's stream.
    func pathChanged(_ satisfied: Bool = true) {
        lock.withLock { pathContinuations.last }?.yield(satisfied)
    }

    func tearDown() async {
        await hub.stop()
        try? FileManager.default.removeItem(at: dir)
    }

    var config: CentipedeConfig { CentipedeConfig.load(from: dir.appendingPathComponent("config.json")) }

    static let kitchen = HubFixtures.zone(
        id: "z-kitchen", name: "Kitchen", state: "playing",
        track: "So What", artist: "Miles Davis", album: "Kind of Blue", length: 545, seek: 12,
        outputs: [(id: "o-kitchen", name: "Kitchen Speaker")]
    )

    /// start() → probe reachable → connect → client connected with a zone.
    func startConnected() async {
        await hub.start()
        let fake = fake
        await eventually { await fake.connectCount == 1 }
        fake.setConnected()
        fake.sendZones([Self.kitchen])
        let hub = hub!
        await eventually {
            guard case .connected = await hub.state().roon else { return false }
            return (try? await hub.zones().count) == 1
        }
    }
}

final class HubConnectionTests: XCTestCase {
    private var rig: ConnectionRig?

    override func tearDown() async throws {
        await rig?.tearDown()
        rig = nil
    }

    private func makeRig(coreHost: String? = ConnectionRig.core) throws -> ConnectionRig {
        let r = try ConnectionRig(coreHost: coreHost)
        rig = r
        return r
    }

    private func code(_ op: () async throws -> Void) async -> HubError.Code? {
        do {
            try await op()
            return nil
        } catch let e as HubError {
            return e.code
        } catch {
            XCTFail("unexpected error \(error)")
            return nil
        }
    }

    // MARK: away

    func test_awayClearsZonesEmitsAway() async throws {
        let rig = try makeRig()
        await rig.startConnected()
        let events = rig.hub.subscribe()

        // Off the home network: the path changes and the probe fails, so the
        // session goes at once (no second look right after a path change).
        await rig.probe.enqueue(.unreachable)
        rig.pathChanged()

        let away = await firstMatch(events) { $0 == .roon(.away) }
        XCTAssertNotNil(away)
        let zones = await rig.hub.zoneList
        XCTAssertTrue(zones.isEmpty)
        let latest = await firstMatch(rig.hub.subscribeZones()) { _ in true }
        XCTAssertEqual(latest?.isEmpty, true)
        let fake = rig.fake
        await eventually { await fake.calls.contains("disconnect") }
        let state = await rig.hub.state()
        XCTAssertEqual(state.roon, .away)
    }

    func test_slowProbeSecondLook() async throws {
        let rig = try makeRig()
        await rig.startConnected()
        let events = rig.hub.subscribe()

        // One probe over budget while connected, no path change: look again
        // after `confirm`; the Core answers, so the session stays.
        await rig.probe.enqueue(.unreachable)
        let first = await rig.hub.checkNow()
        XCTAssertEqual(first, .away)
        let probe = rig.probe
        await eventually { await probe.count >= 3 }   // start, slow one, second look

        let away = await firstMatch(events, timeout: .milliseconds(300)) { $0 == .roon(.away) }
        XCTAssertNil(away)
        let calls = await rig.fake.calls
        XCTAssertFalse(calls.contains("disconnect"))
        let state = await rig.hub.state()
        XCTAssertEqual(state.roon, .connected(coreName: "Test Core"))
        let zones = try await rig.hub.zones()
        XCTAssertEqual(zones.count, 1)
    }

    func test_rawReachabilityPrecedesConfirmDelay() async throws {
        var timing = ConnectionRig.timing
        timing.confirm = .seconds(30)   // never elapses in this test
        let rig = try ConnectionRig(timing: timing)
        self.rig = rig
        await rig.startConnected()
        let raw = rig.hub.reachabilityUpdates()

        await rig.probe.enqueue(.unreachable)
        _ = await rig.hub.checkNow()

        // Sparkle's gate hears the raw `.away` now; the session waits out the
        // confirm delay.
        let away = await firstMatch(raw, timeout: .seconds(1)) { $0 == .away }
        XCTAssertNotNil(away)
        let state = await rig.hub.state()
        XCTAssertEqual(state.roon, .connected(coreName: "Test Core"))
        let calls = await rig.fake.calls
        XCTAssertFalse(calls.contains("disconnect"))
    }

    func test_pathChangesAreForwarded() async throws {
        let rig = try makeRig()
        await rig.startConnected()
        let changes = rig.hub.pathChanges()
        rig.pathChanged()
        let got: Void? = await firstMatch(changes) { _ in true }
        XCTAssertNotNil(got)
    }

    // MARK: connect / reconnect

    func test_reconnectAfterClientGivesUp() async throws {
        let rig = try makeRig()
        await rig.fake.setConnectFailures(1)
        await rig.hub.start()
        // The connect fails; the Core still answers the probe, so retry after
        // `connectRetry`.
        let fake = rig.fake
        await eventually { await fake.connectCount == 2 }
    }

    func test_failedTriggersRestart() async throws {
        let rig = try makeRig()
        await rig.startConnected()
        let events = rig.hub.subscribe()

        rig.fake.setState(.failed("gave up"))
        let failed = await firstMatch(events) { $0 == .roon(.failed("gave up")) }
        XCTAssertNotNil(failed)
        let fake = rig.fake
        await eventually { await fake.connectCount == 2 }
    }

    func test_connectedRecordsCoreId() async throws {
        let rig = try makeRig()
        await rig.startConnected()
        await eventually { rig.config.coreId == "core-1" }
    }

    func test_cancelHoldsUntilTransition() async throws {
        let rig = try makeRig()
        await rig.hub.start()
        let fake = rig.fake
        await eventually { await fake.connectCount == 1 }
        fake.setState(.awaitingPairing)
        let hub = rig.hub!
        await eventually { await hub.state().roon == .awaitingPairing }

        await hub.cancelPairing()
        let calls = await fake.calls
        XCTAssertTrue(calls.contains("disconnect"))

        // Neither the client giving up nor a reachable probe reconnects.
        fake.setState(.failed("cancelled"))
        await eventually { await hub.state().roon == .failed("cancelled") }
        _ = await hub.checkNow()
        try await Task.sleep(for: .milliseconds(100))
        var count = await fake.connectCount
        XCTAssertEqual(count, 1)

        // The Core goes away and comes back: pairing may try again.
        await rig.probe.enqueue(.unreachable)
        rig.pathChanged()
        await eventually { await hub.state().roon == .away }
        _ = await hub.checkNow()
        await eventually { await fake.connectCount == 2 }
        count = await fake.connectCount
        XCTAssertEqual(count, 2)
    }

    func test_reconnectingDebounced2s() async throws {
        let rig = try makeRig()
        await rig.startConnected()
        let events = rig.hub.subscribe()

        rig.fake.setState(.reconnecting(attempt: 1))
        try await Task.sleep(for: .milliseconds(50))
        let early = await rig.hub.state()
        XCTAssertEqual(early.roon, .connected(coreName: "Test Core"))

        let reconnecting = await firstMatch(events) { $0 == .roon(.reconnecting) }
        XCTAssertNotNil(reconnecting)
        let state = await rig.hub.state()
        XCTAssertEqual(state.roon, .reconnecting)
    }

    func test_fastReconnectReemitsConnected() async throws {
        let rig = try makeRig()
        await rig.startConnected()
        let fake = rig.fake
        await eventually { await fake.calls.filter { $0.hasPrefix("subscribeQueue") }.count == 1 }
        let connected = rig.hub.subscribe()
        let reconnecting = rig.hub.subscribe()

        fake.setState(.reconnecting(attempt: 1))
        fake.setConnected()

        // Same state as before, still re-sent: the app resubscribes its queue.
        let again = await firstMatch(connected) { $0 == .roon(.connected(coreName: "Test Core")) }
        XCTAssertNotNil(again)
        let banner = await firstMatch(reconnecting, timeout: .milliseconds(400)) { $0 == .roon(.reconnecting) }
        XCTAssertNil(banner)
        // The hub's own queue follow restarted too.
        await eventually { await fake.calls.filter { $0.hasPrefix("subscribeQueue") }.count == 2 }
    }

    // MARK: fail fast

    func test_opsFailFastWhenAway() async throws {
        let rig = try makeRig()
        await rig.startConnected()
        await rig.probe.enqueue(.unreachable)
        rig.pathChanged()
        let hub = rig.hub!
        await eventually { await hub.state().roon == .away }

        let transport = await code { try await hub.transport(.play, zone: nil) }
        XCTAssertEqual(transport, .roonAway)
        let explicit = await code { try await hub.transport(.play, zone: "z-kitchen") }
        XCTAssertEqual(explicit, .roonAway)
        let control = await code { try await hub.control(.play, in: ZoneID(rawValue: "z-kitchen")) }
        XCTAssertEqual(control, .roonAway)
        let search = await code { _ = try await hub.search("miles", limit: 5) }
        XCTAssertEqual(search, .roonAway)
        let nowPlaying = await code { _ = try await hub.nowPlaying(zone: nil) }
        XCTAssertEqual(nowPlaying, .roonAway)
        let nowPlayingExplicit = await code { _ = try await hub.nowPlaying(zone: "z-kitchen") }
        XCTAssertEqual(nowPlayingExplicit, .roonAway)
        let zones = await code { _ = try await hub.zones() }
        XCTAssertEqual(zones, .roonAway)
        let calls = await rig.fake.calls
        XCTAssertFalse(calls.contains { $0.hasPrefix("control") || $0.hasPrefix("search") })
    }

    func test_opsFailWhenAwaitingPairing() async throws {
        let rig = try makeRig()
        await rig.hub.start()
        let fake = rig.fake
        await eventually { await fake.connectCount == 1 }
        fake.setState(.awaitingPairing)
        let hub = rig.hub!
        await eventually { await hub.state().roon == .awaitingPairing }

        let transport = await code { try await hub.transport(.pause, zone: nil) }
        XCTAssertEqual(transport, .roonAwaitingPairing)
        let volume = await code { try await hub.setVolume(10, outputId: "o-kitchen") }
        XCTAssertEqual(volume, .roonAwaitingPairing)
        let zones = await code { _ = try await hub.zones() }
        XCTAssertEqual(zones, .roonAwaitingPairing)
        let nowPlaying = await code { _ = try await hub.nowPlaying(zone: nil) }
        XCTAssertEqual(nowPlaying, .roonAwaitingPairing)

        fake.setState(.disconnected)
        await eventually { await hub.state().roon == .disconnected }
        let mute = await code { try await hub.setMute(true, outputId: "o-kitchen") }
        XCTAssertEqual(mute, .roonDisconnected)
        let calls = await fake.calls
        XCTAssertFalse(calls.contains { $0.hasPrefix("control") || $0.hasPrefix("setVolume") || $0.hasPrefix("setMute") })
    }

    // MARK: discovery

    func test_startWithoutAutoDiscoverDoesNoSOOD() async throws {
        let rig = try makeRig(coreHost: nil)
        let found = DiscoveredCore(host: "192.0.2.20", port: 9330, displayName: "Den", coreId: "core-den")
        await rig.fake.setDiscoverResult([found])
        await rig.hub.start(autoDiscover: false)
        try await Task.sleep(for: .milliseconds(100))
        var calls = await rig.fake.calls
        XCTAssertFalse(calls.contains("discover"))
        let probes = await rig.probe.count
        XCTAssertEqual(probes, 0)

        // Onboarding: discover on request, then connect to the chosen Core.
        let cores = await rig.hub.discoverCores()
        XCTAssertEqual(cores, [found])
        try await rig.hub.connect(to: found)
        XCTAssertEqual(rig.config.coreHost, "192.0.2.20:9330")
        let fake = rig.fake
        await eventually { await fake.calls.contains("connect 192.0.2.20:9330") }
        calls = await fake.calls
        XCTAssertEqual(calls.filter { $0 == "discover" }.count, 1)
    }

    func test_startWithAutoDiscoverSavesFoundCore() async throws {
        let rig = try makeRig(coreHost: nil)
        let found = DiscoveredCore(host: "192.0.2.30", port: 9330, displayName: "Loft", coreId: "core-loft")
        await rig.hub.start()
        let fake = rig.fake
        // Nothing found at first: SOOD again after `discoveryRetry`.
        await eventually { await fake.calls.filter { $0 == "discover" }.count >= 2 }
        await fake.setDiscoverResult([found])
        await eventually { await fake.calls.contains("connect 192.0.2.30:9330") }
        XCTAssertEqual(rig.config.coreHost, "192.0.2.30:9330")
    }

    // MARK: reset pairing

    func test_resetPairingDuringConnectLeavesOneClient() async throws {
        let rig = try makeRig()
        await rig.pairing.storeCoreId("old-core")
        let old = rig.fake
        await old.setHoldConnect(true)   // pairing approval pending
        await rig.hub.start()
        await eventually { await old.connectCount == 1 }
        old.setState(.awaitingPairing)

        await rig.hub.resetPairing()

        await eventually { rig.fakes.count == 2 }
        XCTAssertEqual(rig.fakes.count, 2)
        let fresh = rig.fakes[1]
        await eventually { await fresh.connectCount == 1 }
        let oldCalls = await old.calls
        XCTAssertTrue(oldCalls.contains("disconnect"))
        let token = await rig.pairing.loadCoreId()
        XCTAssertNil(token)

        // The old connect attempt ends; nothing retries it, and its late
        // events no longer drive the hub.
        await old.setHoldConnect(false)
        old.setConnected()
        try await Task.sleep(for: .milliseconds(100))
        let oldConnects = await old.connectCount
        XCTAssertEqual(oldConnects, 1)
        let state = await rig.hub.state()
        XCTAssertNotEqual(state.roon, .connected(coreName: "Test Core"))
        XCTAssertEqual(rig.fakes.count, 2)

        // The fresh client drives it.
        fresh.setConnected()
        let hub = rig.hub!
        await eventually { await hub.state().roon == .connected(coreName: "Test Core") }
    }

    func test_opInFlightOnReplacedClientMapsToDisconnected() async throws {
        let rig = try makeRig()
        await rig.startConnected()
        let old = rig.fake
        await old.setHoldControl(true)
        await old.setControlError(URLError(.networkConnectionLost))
        let hub = rig.hub!
        let op = Task { () -> HubError.Code? in
            do {
                try await hub.control(.play, in: ZoneID(rawValue: "z-kitchen"))
                return nil
            } catch let e as HubError {
                return e.code
            } catch {
                return nil
            }
        }
        await eventually { await old.calls.contains("control play z-kitchen") }

        await hub.resetPairing()
        await old.setHoldControl(false)
        let code = await op.value
        XCTAssertEqual(code, .roonDisconnected)
    }

    func test_resetPairingClearsZones() async throws {
        let rig = try makeRig()
        await rig.startConnected()
        await rig.hub.resetPairing()
        let zones = await rig.hub.zoneList
        XCTAssertTrue(zones.isEmpty)
        let state = await rig.hub.state()
        XCTAssertEqual(state.roon, .searching)
    }

    func test_connectToNewCoreWhileConnectedSwitches() async throws {
        let rig = try makeRig()
        await rig.startConnected()
        let fake = rig.fake
        let other = DiscoveredCore(host: "192.0.2.20", port: 9330, displayName: "Den", coreId: "core-den")

        try await rig.hub.connect(to: other)

        let calls = await fake.calls
        XCTAssertTrue(calls.contains("disconnect"))
        XCTAssertEqual(rig.config.coreHost, "192.0.2.20:9330")
        let zones = await rig.hub.zoneList
        XCTAssertTrue(zones.isEmpty)
        await eventually { await fake.calls.contains("connect 192.0.2.20:9330") }
        fake.setConnected(core: PairedCore(coreId: "core-den", displayName: "Den"))
        let hub = rig.hub!
        await eventually { await hub.state().roon == .connected(coreName: "Den") }
    }

    func test_connectDuringResetUsesClearedPersistence() async throws {
        let rig = try makeRig()
        await rig.pairing.storeCoreId("old-core")
        await rig.startConnected()
        await rig.pairing.setHoldClear(true)
        let hub = rig.hub!
        let reset = Task { await hub.resetPairing() }
        await eventually { rig.fakes.count == 2 }   // the client is replaced at once
        let fresh = rig.fakes[1]
        let other = DiscoveredCore(host: "192.0.2.20", port: 9330, displayName: "Den", coreId: "core-den")
        let connect = Task { try await hub.connect(to: other) }

        // The token is still being cleared: nothing connects yet.
        try await Task.sleep(for: .milliseconds(100))
        var connects = await fresh.connectCount
        XCTAssertEqual(connects, 0)

        await rig.pairing.setHoldClear(false)
        await reset.value
        try await connect.value
        await eventually { await fresh.calls.contains("connect 192.0.2.20:9330") }
        let token = await rig.pairing.loadCoreId()
        XCTAssertNil(token)
        connects = await fresh.connectCount
        XCTAssertEqual(connects, 1)
        XCTAssertEqual(rig.fakes.count, 2)
    }

    func test_stopClearsZonesAndReachability() async throws {
        let rig = try makeRig()
        await rig.startConnected()
        await rig.hub.stop()
        let zones = await rig.hub.zoneList
        XCTAssertTrue(zones.isEmpty)
        let latest = await firstMatch(rig.hub.reachabilityUpdates()) { _ in true }
        XCTAssertEqual(latest, .unknown)
        let state = await rig.hub.state()
        XCTAssertEqual(state.roon, .disconnected)
    }

    // MARK: surface

    func test_hubIsAnEmbeddedHub() throws {
        let rig = try makeRig()
        let embedded: any EmbeddedHub = rig.hub
        XCTAssertNotNil(embedded)
    }

    /// The hub derives every file from `configDir`.
    func test_noHomePathsInHubSources() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()      // CentipedeHubTests
            .deletingLastPathComponent()      // Tests
            .deletingLastPathComponent()      // CentipedeKit
            .appendingPathComponent("Sources/CentipedeHub")
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" } ?? []
        XCTAssertFalse(files.isEmpty)
        let banned = ["homeDirectoryForCurrentUser", "NSHomeDirectory", "CentipedePaths", "defaultPath", "\"~/"]
        for f in files {
            let text = try String(contentsOf: f, encoding: .utf8)
            for b in banned {
                XCTAssertFalse(text.contains(b), "\(f.lastPathComponent) mentions \(b)")
            }
        }
    }
}
