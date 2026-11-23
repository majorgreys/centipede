import XCTest
@testable import CentipedeUITestHost  // fixture host (same Centipede/ sources); see project.yml
import RoonKit
// Just the protocol: all of CentipedeHub would make RoonKit's `NowPlaying`
// ambiguous here.
import protocol CentipedeHub.HubPlayback

/// In-memory stand-in for the hub's playback surface. Never touches the network.
private actor FakeService: HubPlayback {
    struct Subscription {
        let zone: ZoneID
        let continuation: AsyncThrowingStream<[QueueItem], Error>.Continuation
        var terminated = false
    }

    private(set) var subscriptions: [Subscription] = []
    private(set) var albumLookups: [String] = []
    private(set) var playAlbumCalls: [String] = []
    private(set) var playFromQueueCalls: [Int] = []
    private(set) var imageCalls: [(ImageKey, ImageScale)] = []

    var albumResult: AlbumTrackList?
    var playFromQueueError: Error?
    /// Runs when playAlbum is called (e.g. to simulate the new queue arriving).
    var onPlayAlbum: (@Sendable () async -> Void)?

    func setAlbumResult(_ r: AlbumTrackList?) { albumResult = r }
    func setPlayFromQueueError(_ e: Error?) { playFromQueueError = e }
    func setOnPlayAlbum(_ f: (@Sendable () async -> Void)?) { onPlayAlbum = f }

    func queue(for zone: ZoneID, maxItemCount: Int) async throws -> AsyncThrowingStream<[QueueItem], Error> {
        let (stream, cont) = AsyncThrowingStream<[QueueItem], Error>.makeStream()
        let index = subscriptions.count
        subscriptions.append(Subscription(zone: zone, continuation: cont))
        cont.onTermination = { _ in Task { await self.markTerminated(index) } }
        return stream
    }

    private func markTerminated(_ index: Int) { subscriptions[index].terminated = true }

    func send(_ items: [QueueItem], subscription index: Int) {
        subscriptions[index].continuation.yield(items)
    }

    func finish(subscription index: Int) {
        subscriptions[index].continuation.finish()
    }

    func albumTracks(title: String, artist: String?, imageKey: ImageKey?) async throws -> AlbumTrackList? {
        albumLookups.append(title)
        return albumResult
    }

    func playAlbum(title: String, artist: String?, imageKey: ImageKey?, zone: ZoneID) async throws {
        playAlbumCalls.append(title)
        await onPlayAlbum?()
    }

    func playFromQueue(queueItemId: Int, in zone: ZoneID) async throws {
        playFromQueueCalls.append(queueItemId)
        if let playFromQueueError { throw playFromQueueError }
    }

    func image(_ key: ImageKey, scale: ImageScale) async throws -> Data {
        imageCalls.append((key, scale))
        return Data(key.rawValue.utf8)
    }
}

private struct Boom: Error {}

@MainActor
final class PlaybackCoordinatorTests: XCTestCase {
    private let fast = PlaybackCoordinator.Timing(
        requeueTimeout: .milliseconds(400), confirmTimeout: .milliseconds(400),
        failedFlagDuration: .milliseconds(200), pollInterval: .milliseconds(10)
    )

    // MARK: Builders

    private func item(_ id: Int?, _ title: String, album: String = "LP", key: String = "art") -> QueueItem {
        QueueItem(
            queueItemId: id, length: 100, imageKey: ImageKey(rawValue: key),
            threeLine: try! RoonJSON.decoder.decode(
                NowPlaying.ThreeLine.self,
                from: JSONSerialization.data(withJSONObject: ["line1": title, "line2": "Artist", "line3": album])
            )
        )
    }

    private func zone(_ id: String, playing title: String = "One", album: String = "LP", key: String = "art") -> Zone {
        let obj: [String: Any] = [
            "zone_id": id, "display_name": id, "state": "playing",
            "now_playing": [
                "three_line": ["line1": title, "line2": "Artist", "line3": album],
                "image_key": key, "length": 100, "seek_position": 1,
            ],
            "is_seek_allowed": true, "is_pause_allowed": true, "is_play_allowed": true,
            "is_previous_allowed": true, "is_next_allowed": true, "outputs": [],
        ]
        return try! RoonJSON.decoder.decode(Zone.self, from: JSONSerialization.data(withJSONObject: obj))
    }

    private let lp = AlbumTrackList(title: "LP", tracks: [
        .init(position: 1, title: "One"), .init(position: 2, title: "Two"), .init(position: 3, title: "Three"),
    ])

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

    private func make() -> (Player, PlaybackCoordinator, FakeService) {
        let player = Player()
        let coordinator = PlaybackCoordinator(player: player, timing: fast)
        return (player, coordinator, FakeService())
    }

    // MARK: Subscription

    func test_connected_subscribesSelectedZone_andAppliesSnapshots() async {
        let (player, c, fake) = make()
        c.selectZone(ZoneID(rawValue: "b"))
        c.zonesChanged([zone("a"), zone("b")])
        c.connected(service: fake)
        await waitUntil("subscription") { await fake.subscriptions.count == 1 }
        let subscribed = await fake.subscriptions.first?.zone
        XCTAssertEqual(subscribed, ZoneID(rawValue: "b"))

        await fake.send([item(1, "One"), item(2, "Two")], subscription: 0)
        await waitUntil("queue applied") { player.queue.count == 2 }
        XCTAssertTrue(player.queueLoaded)
        XCTAssertEqual(player.queueZone, ZoneID(rawValue: "b"))
    }

    func test_zonesChanged_sameZone_doesNotResubscribe() async {
        let (_, c, fake) = make()
        c.connected(service: fake)
        c.zonesChanged([zone("a")])
        await waitUntil("subscription") { await fake.subscriptions.count == 1 }
        c.zonesChanged([zone("a")])
        c.zonesChanged([zone("a")])
        try? await Task.sleep(for: .milliseconds(50))
        let count = await fake.subscriptions.count
        XCTAssertEqual(count, 1)
    }

    func test_zoneChange_cancelsOldSubscription_andDropsOldZoneData() async {
        let (player, c, fake) = make()
        c.connected(service: fake)
        c.zonesChanged([zone("a"), zone("b")])
        await waitUntil("subscription a") { await fake.subscriptions.count == 1 }
        await fake.send([item(1, "One"), item(2, "Two")], subscription: 0)
        await fake.send([item(2, "Two")], subscription: 0)
        await waitUntil("history") { player.history.items.count == 1 }

        c.selectZone(ZoneID(rawValue: "b"))
        XCTAssertTrue(player.queue.isEmpty, "old zone's queue dropped at once")
        XCTAssertTrue(player.history.items.isEmpty, "old zone's history dropped at once")
        XCTAssertNil(player.album)
        await waitUntil("subscription b") { await fake.subscriptions.count == 2 }
        await waitUntil("old subscription cancelled") { await fake.subscriptions[0].terminated }
        let second = await fake.subscriptions[1].zone
        XCTAssertEqual(second, ZoneID(rawValue: "b"))

        // A late snapshot on the cancelled stream must not land in the new zone.
        await fake.send([item(7, "Late")], subscription: 0)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(player.queue.isEmpty)
    }

    func test_reconnect_resubscribes_andDoesNotPresentStaleQueue() async {
        let (player, c, fake) = make()
        c.connected(service: fake)
        c.zonesChanged([zone("a")])
        await waitUntil("subscription") { await fake.subscriptions.count == 1 }
        await fake.send([item(1, "One"), item(2, "Two")], subscription: 0)
        await fake.send([item(2, "Two")], subscription: 0)
        await waitUntil("history") { player.history.items.count == 1 }

        await fake.finish(subscription: 0)      // socket dropped
        c.connected(service: fake)              // reconnect
        XCTAssertTrue(player.queue.isEmpty, "stale queue must not be shown as live")
        XCTAssertFalse(player.queueLoaded)
        XCTAssertEqual(player.history.items.count, 1, "same zone keeps its session history")
        await waitUntil("resubscribed") { await fake.subscriptions.count == 2 }
        await fake.send([item(2, "Two")], subscription: 1)
        await waitUntil("fresh queue") { player.queueLoaded }
    }

    func test_disabled_doesNotSubscribe() async {
        let (_, c, fake) = make()
        c.queueEnabled = false
        c.connected(service: fake)
        c.zonesChanged([zone("a")])
        try? await Task.sleep(for: .milliseconds(50))
        let count = await fake.subscriptions.count
        XCTAssertEqual(count, 0)
    }

    func test_togglingGating_cancelsThenResubscribes() async {
        let (player, c, fake) = make()
        c.connected(service: fake)
        c.zonesChanged([zone("a")])
        await waitUntil("subscription") { await fake.subscriptions.count == 1 }
        c.queueEnabled = false
        await waitUntil("cancelled") { await fake.subscriptions[0].terminated }
        XCTAssertFalse(player.queueLoaded)
        c.queueEnabled = true
        await waitUntil("resubscribed") { await fake.subscriptions.count == 2 }
    }

    // MARK: Album lookup and art

    func test_albumLookup_oncePerKey_andSetsAlbum() async {
        let (player, c, fake) = make()
        await fake.setAlbumResult(lp)
        c.connected(service: fake)
        c.zonesChanged([zone("a")])
        await waitUntil("subscription") { await fake.subscriptions.count == 1 }
        await fake.send([item(1, "One"), item(2, "Two"), item(3, "Three")], subscription: 0)
        await waitUntil("album set") { player.album == self.lp }
        await fake.send([item(2, "Two"), item(3, "Three")], subscription: 0)
        await fake.send([item(3, "Three")], subscription: 0)
        await waitUntil("queue advanced") { player.queue.count == 1 }
        try? await Task.sleep(for: .milliseconds(30))
        let lookups = await fake.albumLookups
        XCTAssertEqual(lookups, ["LP"], "one lookup per album key")
        XCTAssertEqual(player.album, lp)
    }

    func test_art_fetchesLargeHeaderAndSmallThumbnails() async {
        let (player, c, fake) = make()
        c.connected(service: fake)
        c.zonesChanged([zone("a", playing: "One", album: "X", key: "x")])
        await waitUntil("header art") { player.artworkCache[ImageKey(rawValue: "x")] != nil }
        await waitUntil("subscription") { await fake.subscriptions.count == 1 }
        // Mixed albums: queue mode, so rows get thumbnails.
        await fake.send([item(1, "One", album: "X", key: "x"), item(2, "Other", album: "Y", key: "y")], subscription: 0)
        await waitUntil("thumbnail") { player.thumbnailCache[ImageKey(rawValue: "y")] != nil }
        let calls = await fake.imageCalls.map { "\($0.0.rawValue)/\($0.1.rawValue)" }
        XCTAssertTrue(calls.contains("x/large"))
        XCTAssertTrue(calls.contains("y/small"))
    }

    // MARK: Jumps

    private func connectedWithQueue(
        _ items: [QueueItem], album: AlbumTrackList? = nil
    ) async -> (Player, PlaybackCoordinator, FakeService) {
        let (player, c, fake) = make()
        await fake.setAlbumResult(album)
        c.connected(service: fake)
        c.zonesChanged([zone("a")])
        await waitUntil("subscription") { await fake.subscriptions.count == 1 }
        await fake.send(items, subscription: 0)
        await waitUntil("queue") { player.queue == items }
        return (player, c, fake)
    }

    private func row(_ id: String, _ title: String, _ jump: JumpTarget) -> ListRow {
        ListRow(id: id, number: nil, title: title, subtitle: nil, lengthSec: nil,
                imageKey: nil, phase: .upcoming, jump: jump)
    }

    func test_jump_queueItem_playsFromQueue_andIgnoresSecondWhilePending() async {
        let (player, c, fake) = await connectedWithQueue([item(1, "One"), item(2, "Two"), item(3, "Three")])
        let z = zone("a")
        c.jump(row("q-2", "Two", .queueItem(2)), in: z)
        XCTAssertEqual(player.pendingJumpRowID, "q-2")
        c.jump(row("q-3", "Three", .queueItem(3)), in: z)
        XCTAssertEqual(player.pendingJumpRowID, "q-2")
        await waitUntil("play_from_here sent") { await fake.playFromQueueCalls == [2] }
        c.zonesChanged([zone("a", playing: "Two")])
        await waitUntil("pending cleared on confirm") { player.pendingJumpRowID == nil }
        let calls = await fake.playFromQueueCalls
        XCTAssertEqual(calls, [2], "the second click was ignored, not queued")
        XCTAssertFalse(player.jumpFailed)
    }

    func test_jump_clearsPendingWhenNowPlayingMatches() async {
        let (player, c, _) = await connectedWithQueue([item(1, "One"), item(2, "Two")])
        c.jump(row("q-2", "Two", .queueItem(2)), in: zone("a"))
        c.zonesChanged([zone("a", playing: "Two")])
        // Well inside confirmTimeout (400 ms): confirmation comes from the zone, not a timer.
        await waitUntil("pending cleared on match", timeout: .milliseconds(150)) { player.pendingJumpRowID == nil }
        XCTAssertFalse(player.jumpFailed)
    }

    /// Roon 2.75 never replies to play_from_here, so the service returning is
    /// not proof: a zone that never reports the clicked track is a failed jump.
    func test_jump_zoneNeverSwitches_failsAfterConfirmTimeout() async {
        let (player, c, fake) = await connectedWithQueue([item(1, "One"), item(2, "Two")])
        let start = ContinuousClock.now
        c.jump(row("q-2", "Two", .queueItem(2)), in: zone("a"))
        await waitUntil("failed") { player.jumpFailed }
        XCTAssertGreaterThanOrEqual(ContinuousClock.now - start, .milliseconds(380), "not before confirmTimeout")
        XCTAssertNil(player.pendingJumpRowID)
        let calls = await fake.playFromQueueCalls
        XCTAssertEqual(calls, [2])
        await waitUntil("flag cleared") { !player.jumpFailed }
    }

    func test_jump_secondClickAfterConfirmedJump_isAccepted() async {
        let (player, c, fake) = await connectedWithQueue([item(1, "One"), item(2, "Two"), item(3, "Three")])
        c.jump(row("q-2", "Two", .queueItem(2)), in: zone("a"))
        c.zonesChanged([zone("a", playing: "Two")])
        await waitUntil("first confirmed") { player.pendingJumpRowID == nil }
        XCTAssertFalse(player.jumpFailed)

        c.jump(row("q-3", "Three", .queueItem(3)), in: zone("a", playing: "Two"))
        XCTAssertEqual(player.pendingJumpRowID, "q-3")
        c.zonesChanged([zone("a", playing: "Three")])
        await waitUntil("second confirmed") { player.pendingJumpRowID == nil }
        XCTAssertFalse(player.jumpFailed)
        let calls = await fake.playFromQueueCalls
        XCTAssertEqual(calls, [2, 3])
    }

    func test_jump_error_setsFailed_thenClears() async {
        let (player, c, fake) = await connectedWithQueue([item(1, "One"), item(2, "Two")])
        await fake.setPlayFromQueueError(Boom())
        c.jump(row("q-2", "Two", .queueItem(2)), in: zone("a"))
        await waitUntil("failed") { player.jumpFailed }
        XCTAssertNil(player.pendingJumpRowID)
        await waitUntil("flag cleared") { !player.jumpFailed }
    }

    func test_jump_albumRequeue_waitsForAlbumQueue_thenPlaysPosition() async {
        let (player, c, fake) = await connectedWithQueue([item(12, "Three")], album: lp)
        // Album lookup for "LP" runs on the first snapshot; make sure it landed.
        await waitUntil("album") { player.album == self.lp }

        // Roon replaces the queue with the album from track 1.
        let requeued = [item(21, "One"), item(22, "Two"), item(23, "Three")]
        await fake.setOnPlayAlbum { [fake] in
            Task { await fake.send(requeued, subscription: 0) }
        }
        c.jump(row("album-1", "Two", .albumRequeue(position: 2)), in: zone("a", playing: "Three"))
        await waitUntil("playFromQueue on track 2") { await fake.playFromQueueCalls == [22] }
        let albums = await fake.playAlbumCalls
        XCTAssertEqual(albums, ["LP"])
        XCTAssertEqual(player.pendingJumpRowID, "album-1", "pending until the zone reports track 2")
        c.zonesChanged([zone("a", playing: "Two")])
        await waitUntil("confirmed") { player.pendingJumpRowID == nil }
        XCTAssertFalse(player.jumpFailed)
    }

    func test_jump_albumRequeue_zoneNeverSwitches_fails() async {
        let (player, c, fake) = await connectedWithQueue([item(12, "Three")], album: lp)
        await waitUntil("album") { player.album == self.lp }
        let requeued = [item(21, "One"), item(22, "Two"), item(23, "Three")]
        await fake.setOnPlayAlbum { [fake] in
            Task { await fake.send(requeued, subscription: 0) }
        }
        c.jump(row("album-1", "Two", .albumRequeue(position: 2)), in: zone("a", playing: "Three"))
        await waitUntil("playFromQueue on track 2") { await fake.playFromQueueCalls == [22] }
        await waitUntil("failed after confirm timeout") { player.jumpFailed }
        XCTAssertNil(player.pendingJumpRowID)
    }

    func test_jump_albumRequeue_timeout_fails() async {
        let (player, c, fake) = await connectedWithQueue([item(12, "Three")], album: lp)
        await waitUntil("album") { player.album == self.lp }
        c.jump(row("album-0", "One", .albumRequeue(position: 1)), in: zone("a", playing: "Three"))
        await waitUntil("failed after requeue timeout") { player.jumpFailed }
        let calls = await fake.playFromQueueCalls
        XCTAssertEqual(calls, [], "no play_from_here without a matching queue")
    }

    // MARK: Fix round 1

    func test_streamEndsWhileConnected_marksQueueNotLive_andRefusesJumps() async {
        let (player, c, fake) = await connectedWithQueue([item(1, "One"), item(2, "Two")])
        XCTAssertTrue(player.queueLive)
        await fake.finish(subscription: 0)          // Roon ended it; socket still up
        await waitUntil("queue not live") { !player.queueLive }
        XCTAssertEqual(player.queue.count, 2, "last rows may stay visible")
        c.jump(row("q-2", "Two", .queueItem(2)), in: zone("a"))
        XCTAssertNil(player.pendingJumpRowID, "no jump on a queue that isn't live")
        try? await Task.sleep(for: .milliseconds(30))
        let calls = await fake.playFromQueueCalls
        XCTAssertEqual(calls, [])

        c.connected(service: fake)                  // resubscribe
        await waitUntil("resubscribed") { await fake.subscriptions.count == 2 }
        await fake.send([item(2, "Two")], subscription: 1)
        await waitUntil("live again") { player.queueLive }
    }

    func test_cancelledStream_doesNotMarkNewQueueNotLive() async {
        let (player, c, fake) = await connectedWithQueue([item(1, "One"), item(2, "Two")])
        c.connected(service: fake)                  // cancels subscription 0
        await waitUntil("resubscribed") { await fake.subscriptions.count == 2 }
        await fake.send([item(2, "Two")], subscription: 1)
        await waitUntil("live") { player.queueLive }
        await fake.finish(subscription: 0)          // the old stream ending is not news
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(player.queueLive)
    }

    func test_selectedZoneMissing_cancelsJump_andDropsQueue() async {
        let (player, c, fake) = await connectedWithQueue([item(1, "One"), item(2, "Two")])
        c.jump(row("q-2", "Two", .queueItem(2)), in: zone("a"))
        XCTAssertEqual(player.pendingJumpRowID, "q-2")
        c.selectZone(ZoneID(rawValue: "gone"))      // not in the zone list
        XCTAssertNil(player.pendingJumpRowID, "the old zone's jump is cancelled")
        XCTAssertTrue(player.queue.isEmpty)
        XCTAssertTrue(player.history.items.isEmpty)
        XCTAssertFalse(player.queueLive)
        await waitUntil("old subscription cancelled") { await fake.subscriptions[0].terminated }
        try? await Task.sleep(for: .milliseconds(450))   // past confirmTimeout
        XCTAssertFalse(player.jumpFailed, "the cancelled jump must not report back")
    }

    func test_jump_rowFromAnotherZone_isIgnored() async {
        let (player, c, fake) = await connectedWithQueue([item(1, "One"), item(2, "Two")])
        c.jump(row("q-2", "Two", .queueItem(2)), in: zone("b"))
        XCTAssertNil(player.pendingJumpRowID)
        try? await Task.sleep(for: .milliseconds(30))
        let calls = await fake.playFromQueueCalls
        XCTAssertEqual(calls, [])
    }

    func test_requeuedItemId_emptyAlbum_matchesNothing() {
        let queue = [item(21, "One"), item(22, "Two")]
        XCTAssertNil(PlaybackCoordinator.requeuedItemId(
            queue: queue, album: AlbumTrackList(title: "LP", tracks: []), position: 1, oldIds: []
        ))
        XCTAssertEqual(PlaybackCoordinator.requeuedItemId(
            queue: queue, album: lp, position: 2, oldIds: [12]
        ), 22)
    }

    // MARK: the selection reaches Player

    func test_selectZone_beforeZones_reachesPlayer_forDisplayZone() {
        let (player, c, _) = make()
        c.selectZone(ZoneID(rawValue: "b"))
        XCTAssertEqual(player.selectedZone, ZoneID(rawValue: "b"))
        c.zonesChanged([zone("a"), zone("b")])
        XCTAssertEqual(player.displayZone?.id, ZoneID(rawValue: "b"))
    }

    // MARK: a replaced client

    func test_clientReplaced_usesNewClient_andDropsOld() async {
        let (player, c, old) = await connectedWithQueue([item(1, "One"), item(2, "Two")])
        c.disconnected()                            // Reset Pairing
        XCTAssertFalse(player.queueLive, "the old client's queue isn't live")
        await waitUntil("old subscription cancelled") { await old.subscriptions[0].terminated }
        c.jump(row("q-2", "Two", .queueItem(2)), in: zone("a"))
        XCTAssertNil(player.pendingJumpRowID, "no jump without a client")

        let new = FakeService()
        await new.setAlbumResult(lp)
        c.connected(service: new)
        await waitUntil("new client subscribed") { await new.subscriptions.count == 1 }
        let newZone = await new.subscriptions.first?.zone
        XCTAssertEqual(newZone, ZoneID(rawValue: "a"))
        await new.send([item(11, "One"), item(12, "Two"), item(13, "Three")], subscription: 0)
        await waitUntil("live on the new client") { player.queueLive }
        await waitUntil("album via the new client") { await new.albumLookups == ["LP"] }

        c.jump(row("q-12", "Two", .queueItem(12)), in: zone("a"))
        await waitUntil("jump via the new client") { await new.playFromQueueCalls == [12] }
        let oldCalls = await old.playFromQueueCalls
        XCTAssertEqual(oldCalls, [], "the old client is never used again")
        let oldSubs = await old.subscriptions.count
        XCTAssertEqual(oldSubs, 1)
    }

    // MARK: a jump in flight across a reconnect

    func test_jumpInFlight_acrossReconnect_neverFiresOnNewConnection_andClearsPending() async {
        let (player, c, fake) = await connectedWithQueue([item(12, "Three")], album: lp)
        await waitUntil("album") { player.album == self.lp }
        // The album re-queue is sent, then the socket drops before the new
        // queue shows up: the jump is waiting for it.
        c.jump(row("album-2", "Two", .albumRequeue(position: 2)), in: zone("a", playing: "Three"))
        await waitUntil("play album sent") { await fake.playAlbumCalls == ["LP"] }
        XCTAssertEqual(player.pendingJumpRowID, "album-2")
        await fake.finish(subscription: 0)          // socket dropped
        c.connected(service: fake)                  // reconnected
        XCTAssertNil(player.pendingJumpRowID, "no stuck pending row")

        // The new connection's queue is the re-queued album; the old jump
        // must not pick an id out of it.
        await waitUntil("resubscribed") { await fake.subscriptions.count == 2 }
        await fake.send([item(21, "One"), item(22, "Two"), item(23, "Three")], subscription: 1)
        await waitUntil("fresh queue") { player.queueLive }
        try? await Task.sleep(for: .milliseconds(450))   // past requeue and confirm timeouts
        let calls = await fake.playFromQueueCalls
        XCTAssertEqual(calls, [], "the old jump never fires on the new connection")
        XCTAssertNil(player.pendingJumpRowID)
        XCTAssertFalse(player.jumpFailed, "an abandoned jump isn't reported as failed")

        // And the list takes clicks again.
        c.jump(row("q-23", "Three", .queueItem(23)), in: zone("a", playing: "Three"))
        XCTAssertEqual(player.pendingJumpRowID, "q-23")
    }
}
