import XCTest
@testable import CentipedeUITestHost  // fixture host (same Centipede/ sources); see project.yml
import RoonKit
// Found in the build products like RoonKit: the host links it, the test
// bundle loads into the host (no second copy; see project.yml).
import CentipedeHub
import CentipedeCore

/// In-memory stand-in for the embedded `Hub`: no port, no ~/.config, no Roon.
/// Tests push hub events by hand and read back what the binding called.
private final class FakeEmbeddedHub: EmbeddedHub, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [String] = []
    private var _queueSubscriptions: [ZoneID] = []
    private var _state = HubState(roon: .disconnected, selectedZoneId: nil)
    private var queueContinuations: [AsyncThrowingStream<[QueueItem], Error>.Continuation] = []

    // The hub's own buses, so buffering (64 newest) and replay match it.
    private let events = EventBus<HubEvent>()
    private let states = EventBus<RoonState>(replayLatest: true)
    private let zones = EventBus<[Zone]>(replayLatest: true)
    private let reachability: AsyncStream<Reachability>
    private let reachabilityCont: AsyncStream<Reachability>.Continuation
    private let paths: AsyncStream<Void>
    private let pathsCont: AsyncStream<Void>.Continuation

    init(state: HubState = HubState(roon: .disconnected)) {
        (reachability, reachabilityCont) = AsyncStream.makeStream()
        (paths, pathsCont) = AsyncStream.makeStream()
        _state = state
        states.publish(state.roon)
    }

    var calls: [String] { lock.withLock { _calls } }
    var queueSubscriptions: [ZoneID] { lock.withLock { _queueSubscriptions } }
    private func record(_ s: String) { lock.withLock { _calls.append(s) } }

    // Scripting. A `.roon` / `.hub` event also updates `state()`, as the hub does.
    func send(_ e: HubEvent) {
        lock.withLock {
            switch e {
            case .roon(let r): _state = HubState(roon: r, selectedZoneId: _state.selectedZoneId)
            case .hub(let s): _state = s
            default: break
            }
        }
        events.publish(e)
    }
    /// A connection-state change: on its own stream and as an event, as the hub sends it.
    func roon(_ r: RoonState) {
        // Like the hub, going away / denied drops its zones first.
        if r == .away || r == .localNetworkDenied { zones.publish([]) }
        lock.withLock { _state = HubState(roon: r, selectedZoneId: _state.selectedZoneId) }
        states.publish(r)
        events.publish(.roon(r))
    }
    func sendZones(_ zs: [Zone]) { zones.publish(zs) }
    func sendReachability(_ r: Reachability) { reachabilityCont.yield(r) }
    func sendPathChange() { pathsCont.yield(()) }
    func sendQueue(_ items: [QueueItem], subscription index: Int) {
        let c = lock.withLock { queueContinuations[index] }
        c.yield(items)
    }

    // EmbeddedHub
    func subscribe() -> AsyncStream<HubEvent> { events.subscribe() }
    func subscribeZones() -> AsyncStream<[Zone]> { zones.subscribe() }
    func roonStates() -> AsyncStream<RoonState> { states.subscribe() }
    func state() async -> HubState { lock.withLock { _state } }
    func reachabilityUpdates() -> AsyncStream<Reachability> { reachability }
    func pathChanges() -> AsyncStream<Void> { paths }
    func checkNow() async -> Reachability { record("checkNow"); return .reachable }
    func start(autoDiscover: Bool) async { record("start \(autoDiscover)") }
    func stop() async { record("stop") }
    func resetPairing() async { record("resetPairing") }
    func cancelPairing() async { record("cancelPairing") }
    func discoverCores() async -> [DiscoveredCore] { [] }
    func connect(to core: DiscoveredCore) async throws { record("connect \(core.host)") }
    func selectZone(_ zone: String) async throws { record("selectZone \(zone)") }
    func clearSelectedZone() async throws { record("clearSelectedZone") }
    func control(_ action: TransportAction, in zone: ZoneID) async throws {
        record("control \(action.rawValue) \(zone.rawValue)")
    }
    func setVolume(_ value: Int, outputId: String) async throws { record("setVolume \(value) \(outputId)") }
    func setMute(_ muted: Bool, outputId: String) async throws { record("setMute \(muted) \(outputId)") }

    // HubPlayback
    func queue(for zone: ZoneID, maxItemCount: Int) async throws -> AsyncThrowingStream<[QueueItem], Error> {
        let (stream, cont) = AsyncThrowingStream<[QueueItem], Error>.makeStream()
        lock.withLock {
            _queueSubscriptions.append(zone)
            queueContinuations.append(cont)
        }
        return stream
    }
    func albumTracks(title: String, artist: String?, imageKey: ImageKey?) async throws -> AlbumTrackList? { nil }
    func playAlbum(title: String, artist: String?, imageKey: ImageKey?, zone: ZoneID) async throws {
        record("playAlbum \(title)")
    }
    func playFromQueue(queueItemId: Int, in zone: ZoneID) async throws {
        record("playFromQueue \(queueItemId) \(zone.rawValue)")
    }
    func image(_ key: ImageKey, scale: ImageScale) async throws -> Data { Data() }
}

@MainActor
final class HubWiringTests: XCTestCase {
    private var hub: FakeEmbeddedHub!
    private var player: Player!
    private var coordinator: PlaybackCoordinator!
    private var binding: HubBinding!
    private var reachability: [Reachability] = []
    private var pathChanges = 0

    override func setUp() async throws {
        hub = FakeEmbeddedHub()
        player = Player()
        coordinator = PlaybackCoordinator(player: player)
        reachability = []
        pathChanges = 0
    }

    override func tearDown() async throws {
        binding?.stop()
        binding = nil
    }

    private func bind() {
        binding = HubBinding(
            hub: hub, player: player, coordinator: coordinator,
            onReachability: { [unowned self] in self.reachability.append($0) },
            onPathChange: { [unowned self] in self.pathChanges += 1 }
        )
    }

    // MARK: builders

    private func zone(_ id: String, playing title: String? = "One") -> Zone {
        var obj: [String: Any] = [
            "zone_id": id, "display_name": id, "state": title == nil ? "stopped" : "playing",
            "is_seek_allowed": true, "is_pause_allowed": true, "is_play_allowed": true,
            "is_previous_allowed": true, "is_next_allowed": true,
            "outputs": [["output_id": "out-\(id)", "zone_id": id, "display_name": id]],
        ]
        if let title {
            obj["now_playing"] = [
                "three_line": ["line1": title, "line2": "Artist", "line3": "LP"],
                "length": 100, "seek_position": 1,
            ]
        }
        return try! RoonJSON.decoder.decode(Zone.self, from: JSONSerialization.data(withJSONObject: obj))
    }

    private func item(_ id: Int, _ title: String) -> QueueItem {
        let obj: [String: Any] = ["queue_item_id": id, "length": 100,
                                  "three_line": ["line1": title, "line2": "Artist", "line3": "LP"]]
        return try! RoonJSON.decoder.decode(QueueItem.self, from: JSONSerialization.data(withJSONObject: obj))
    }

    private func waitUntil(
        _ what: String, timeout: Duration = .seconds(2),
        _ condition: () async -> Bool, file: StaticString = #filePath, line: UInt = #line
    ) async {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("timed out waiting for \(what)", file: file, line: line)
    }

    /// Lets the binding's stream tasks drain what was sent so far.
    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(30))
    }

    /// Connected with zone "a" playing "One".
    private func connected() async {
        bind()
        hub.roon(.connected(coreName: "Core"))
        hub.sendZones([zone("a")])
        await waitUntil("playing") { player.state == .playing(zone("a")) }
    }

    // MARK: state mapping

    func test_roonStateDrivesPlayerState() async {
        bind()
        XCTAssertEqual(player.state, .searching)

        hub.roon(.awaitingPairing)
        await waitUntil("awaiting pairing") { player.state == .awaitingPairing }

        hub.roon(.connected(coreName: "Core"))
        hub.sendZones([zone("a")])
        await waitUntil("playing") { player.state == .playing(zone("a")) }

        // The hub reports a dropped socket as .disconnected even with zones:
        // the now-playing card stays through the blip.
        hub.roon(.disconnected)
        await settle()
        XCTAssertEqual(player.state, .playing(zone("a")))

        // The hub only sends .reconnecting once it has lasted (debounced
        // there): the banner shows over the last card.
        hub.roon(.reconnecting)
        await waitUntil("reconnecting banner") { player.state == .reconnecting }
        XCTAssertEqual(player.displayZone, zone("a"))

        hub.roon(.connected(coreName: "Core"))
        hub.sendZones([zone("a", playing: "Two")])
        await waitUntil("playing again") { player.state == .playing(zone("a", playing: "Two")) }

        hub.roon(.failed("Roon said no"))
        await waitUntil("failed") { player.state == .failed("Roon said no") }

        // .connected clears .failed (zones then take over).
        hub.roon(.connected(coreName: "Core"))
        await waitUntil("failed cleared") { player.state == .searching }

        hub.roon(.localNetworkDenied)
        await waitUntil("blocked") { player.state == .localNetworkBlocked }
        // Back in reach: the hub says .searching first.
        hub.roon(.searching)
        await waitUntil("searching") { player.state == .searching }
        hub.roon(.connected(coreName: "Core"))
        hub.sendZones([zone("a")])
        await waitUntil("playing after blocked") { player.state == .playing(zone("a")) }

        hub.roon(.away)
        await waitUntil("away") { player.state == .away }
        XCTAssertTrue(player.allZones.isEmpty, "away drops the stale card")
    }

    func test_disconnectedWithoutZonesShowsSearching() async {
        bind()
        hub.roon(.awaitingPairing)
        await waitUntil("awaiting") { player.state == .awaitingPairing }
        // Cancel pairing: the client disconnects with no zones.
        hub.roon(.disconnected)
        await waitUntil("searching") { player.state == .searching }
    }

    func test_reconnectingWithoutZonesIsIgnored() async {
        bind()
        hub.roon(.awaitingPairing)
        hub.roon(.reconnecting)
        await settle()
        XCTAssertEqual(player.state, .awaitingPairing)
    }

    func test_disconnectedDoesNotDowngradeBlockedOrFailed() async {
        bind()
        hub.roon(.failed("nope"))
        await waitUntil("failed") { player.state == .failed("nope") }
        hub.roon(.disconnected)
        await settle()
        XCTAssertEqual(player.state, .failed("nope"))

        hub.roon(.localNetworkDenied)
        await waitUntil("blocked") { player.state == .localNetworkBlocked }
        hub.roon(.disconnected)
        await settle()
        XCTAssertEqual(player.state, .localNetworkBlocked)
    }

    func test_eventsIgnoredWhileAway() async {
        await connected()
        hub.roon(.away)
        await waitUntil("away") { player.state == .away }

        // Late client events from before the hub went away.
        hub.sendZones([zone("a")])
        hub.roon(.disconnected)
        hub.roon(.reconnecting)
        await settle()
        XCTAssertEqual(player.state, .away)
        XCTAssertTrue(player.allZones.isEmpty)
        // (The real hub never keeps such a list; its latest is still empty.)
        hub.sendZones([])

        // Back in reach: .searching, then the connection and zones apply again.
        hub.roon(.searching)
        await waitUntil("searching") { player.state == .searching }
        hub.roon(.connected(coreName: "Core"))
        hub.sendZones([zone("a")])
        await waitUntil("playing") { player.state == .playing(zone("a")) }
    }

    func test_emptyZonesFromAHubThatDroppedThemDoNotShowZoneUnavailable() async {
        hub = FakeEmbeddedHub(state: HubState(roon: .disconnected, selectedZoneId: "a"))
        bind()
        await waitUntil("selection") { coordinator.selectedZone == ZoneID(rawValue: "a") }
        hub.roon(.connected(coreName: "Core"))
        hub.sendZones([zone("a")])
        await waitUntil("playing") { player.state == .playing(zone("a")) }

        // Away: the hub clears its zones, then reports away (one actor turn,
        // two streams). The popover never says "zone unavailable".
        hub.sendZones([])
        hub.roon(.away)
        await waitUntil("away") { player.state == .away }
        await settle()
        XCTAssertEqual(player.state, .away)
    }

    func test_emptyZonesWhileConnectedStillApply() async {
        hub = FakeEmbeddedHub(state: HubState(roon: .disconnected, selectedZoneId: "a"))
        bind()
        hub.roon(.connected(coreName: "Core"))
        hub.sendZones([zone("a")])
        await waitUntil("playing") { player.state == .playing(zone("a")) }
        // The Core itself lost every zone.
        hub.sendZones([])
        await waitUntil("zone unavailable") {
            player.state == .zoneUnavailable(zoneName: "a", available: [])
        }
    }

    // MARK: queue

    func test_reconnectResubscribesQueue() async {
        await connected()
        await waitUntil("first subscription") { hub.queueSubscriptions.count == 1 }
        hub.roon(.reconnecting)
        hub.roon(.connected(coreName: "Core"))
        await waitUntil("resubscribed") { hub.queueSubscriptions.count == 2 }
        XCTAssertEqual(hub.queueSubscriptions, [ZoneID(rawValue: "a"), ZoneID(rawValue: "a")])
    }

    func test_jumpGoesThroughHubPlaybackService() async {
        await connected()
        await waitUntil("subscription") { hub.queueSubscriptions.count == 1 }
        hub.sendQueue([item(1, "One"), item(2, "Two")], subscription: 0)
        await waitUntil("queue") { player.queueLive && player.queue.count == 2 }
        let row = ListRow(id: "q-2", number: nil, title: "Two", subtitle: nil, lengthSec: nil,
                          imageKey: nil, phase: .upcoming, jump: .queueItem(2))
        // Clicks go to the coordinator, which plays through the hub it was
        // handed on `.connected`.
        coordinator.jump(row, in: zone("a"))
        await waitUntil("play_from_here") { hub.calls.contains("playFromQueue 2 a") }
    }

    // MARK: controls

    func test_transportVolumeMuteGoThroughHub() async {
        await connected()
        binding.transport(.playPause, zone: zone("a"))
        binding.setVolume(42, zone: zone("a"))
        binding.setMute(true, zone: zone("a"))
        await waitUntil("calls") {
            let calls = hub.calls
            return calls.contains("control playpause a")
                && calls.contains("setVolume 42 out-a")
                && calls.contains("setMute true out-a")
        }
    }

    func test_cancelAndResetGoThroughHub() async {
        bind()
        binding.cancelPairing()
        binding.resetPairing()
        await waitUntil("calls") { hub.calls.contains("cancelPairing") && hub.calls.contains("resetPairing") }
        XCTAssertEqual(player.state, .searching)
    }

    // MARK: zone selection

    func test_hubSelectedZoneEventReselectsCoordinator() async {
        bind()
        hub.roon(.connected(coreName: "Core"))
        hub.sendZones([zone("a"), zone("b", playing: "Bee")])
        await waitUntil("first zone") { player.state == .playing(zone("a")) }

        // Another client (CLI, MCP) selected "b".
        hub.send(.hub(HubState(roon: .connected(coreName: "Core"), selectedZoneId: "b")))
        await waitUntil("reselected") { coordinator.selectedZone == ZoneID(rawValue: "b") }
        XCTAssertEqual(player.state, .playing(zone("b", playing: "Bee")))
    }

    func test_initialSelectionComesFromHubState() async {
        hub = FakeEmbeddedHub(state: HubState(roon: .disconnected, selectedZoneId: "b"))
        bind()
        await waitUntil("selection") { coordinator.selectedZone == ZoneID(rawValue: "b") }
    }

    func test_settingsSelectionGoesThroughHub() async {
        await connected()
        binding.selectDefaultZone("a")
        binding.selectDefaultZone(nil)
        await waitUntil("calls") { hub.calls.contains("selectZone a") && hub.calls.contains("clearSelectedZone") }
    }

    func test_settingsCoreAddressGoesThroughHub() async {
        bind()
        binding.connect(to: DiscoveredCore(host: "192.0.2.10", port: 9330, displayName: "Configured", coreId: "configured"))
        await waitUntil("connect") { hub.calls.contains("connect 192.0.2.10") }
    }

    func test_settingsRejectsAnAddressItCantUse() {
        let model = AppModel()
        XCTAssertEqual(model.connectToCore("my rock"), CoreAddress.hint)
        XCTAssertEqual(model.connectToCore(""), CoreAddress.hint)
        // A fixture build takes a good address without touching a hub or ~/.config.
        XCTAssertNil(model.connectToCore("192.0.2.10"))
        XCTAssertEqual(model.savedCoreAddress(), "")
    }

    // MARK: update gate

    func test_updateGateUsesRawReachabilityBeforeConfirm() async {
        bind()
        // Raw probe answers, as the hub publishes them before its confirm
        // delay: the gate follows each one at once.
        hub.sendReachability(.reachable)
        hub.sendReachability(.away)
        hub.sendReachability(.reachable)
        await waitUntil("three answers") { reachability.count == 3 }
        XCTAssertEqual(reachability, [.reachable, .away, .reachable])
        // The popover is not driven by raw answers.
        XCTAssertEqual(player.state, .searching)
    }

    func test_pathChangeInvalidatesGate() async {
        bind()
        hub.sendPathChange()
        hub.sendPathChange()
        await waitUntil("two path changes") { pathChanges == 2 }
    }

    // MARK: Fix round 1

    func test_roonStateNotLostUnderEventFlood() async {
        bind()
        // Past the start-up read: from here on states arrive only as they change.
        await settle()
        hub.sendZones([zone("a")])
        let np = CentipedeHub.NowPlaying(zone: "a", track: "One", artist: "Artist", album: "LP",
                                         positionSec: 1, lengthSec: 100, state: "playing")
        // The first event goes straight to the binding's waiting reader; the
        // rest queue up while this test holds the main actor.
        hub.send(.nowPlaying(np))
        hub.roon(.connected(coreName: "Core"))
        // More than the 64-event buffer of other events behind it: the
        // `.connected` must still land.
        for _ in 0..<100 { hub.send(.nowPlaying(np)) }
        await waitUntil("coordinator connected: queue subscribed") { hub.queueSubscriptions.count == 1 }
        XCTAssertEqual(player.state, .playing(zone("a")))
    }

    func test_zonesJustBeforeBackInReachAreNotLost() async {
        await connected()
        hub.roon(.away)
        await waitUntil("away") { player.state == .away }
        // The hub is back and publishes zones; they reach the binding before
        // the hub's `.searching` does, so they are dropped as "away".
        hub.sendZones([zone("a", playing: "Two")])
        await settle()
        XCTAssertEqual(player.state, .away)
        hub.roon(.searching)
        await waitUntil("zones re-read") { player.state == .playing(zone("a", playing: "Two")) }
    }
}
