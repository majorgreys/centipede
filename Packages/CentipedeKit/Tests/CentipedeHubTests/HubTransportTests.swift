import Foundation
import os
import XCTest
import RoonKit
import CentipedeCore
@testable import CentipedeHub

final class HubTransportTests: XCTestCase {
    private var dir: URL!
    private var fake: FakeRoon!
    private var hub: Hub!

    private let kitchen = HubFixtures.zone(
        id: "z-kitchen", name: "Kitchen", state: "playing",
        track: "So What", artist: "Miles Davis", album: "Kind of Blue",
        imageKey: "img-kob", length: 545, seek: 12,
        outputs: [(id: "o-kitchen", name: "Kitchen Speaker")]
    )
    private let study = HubFixtures.zone(
        id: "z-study", name: "Study", state: "paused",
        track: "Roygbiv", artist: "Boards of Canada", album: "Music Has the Right to Children",
        length: 151, seek: 40,
        outputs: [(id: "o-study", name: "Study DAC")]
    )

    override func setUp() async throws {
        dir = try HubFixtures.tempDir()
        fake = FakeRoon()
        hub = HubFixtures.makeHub(fake, configDir: dir)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    /// Connected with both zones known to the hub.
    private func connect() async {
        fake.setConnected()
        fake.sendZones([kitchen, study])
        let hub = hub!
        await eventually {
            guard case .connected = await hub.state().roon else { return false }
            return (try? await hub.zones().count) == 2
        }
    }

    func test_nowPlayingUsesSelectedZone() async throws {
        try CentipedeConfig(selectedZoneId: "z-study").save(to: dir.appendingPathComponent("config.json"))
        // A fresh fake: the setUp hub already consumes the first one's streams.
        fake = FakeRoon()
        hub = HubFixtures.makeHub(fake, configDir: dir)
        await connect()

        let np = try await hub.nowPlaying(zone: nil)
        XCTAssertEqual(np, NowPlaying(
            zone: "Study", track: "Roygbiv", artist: "Boards of Canada",
            album: "Music Has the Right to Children", positionSec: 40, lengthSec: 151, state: "paused"
        ))

        // An explicit zone wins over the selection.
        let other = try await hub.nowPlaying(zone: "z-kitchen")
        XCTAssertEqual(other.track, "So What")
        XCTAssertEqual(other.imageKey, "img-kob")
    }

    func test_nowPlayingWithoutSelectionPrefersPlayingZone() async throws {
        fake.setConnected()
        fake.sendZones([study, kitchen])
        let hub = hub!
        await eventually { (try? await hub.zones().count) == 2 }
        let np = try await hub.nowPlaying(zone: nil)
        XCTAssertEqual(np.zone, "Kitchen")
    }

    func test_selectZonePersistsAndEmitsHubEvent() async throws {
        await connect()
        let events = hub.subscribe()
        try await hub.selectZone("z-study")

        let config = CentipedeConfig.load(from: dir.appendingPathComponent("config.json"))
        XCTAssertEqual(config.selectedZoneId, "z-study")
        let state = await hub.state()
        XCTAssertEqual(state.selectedZoneId, "z-study")

        let event = await firstMatch(events) { if case .hub = $0 { return true } else { return false } }
        XCTAssertEqual(event, .hub(HubState(roon: .connected(coreName: "Test Core"), selectedZoneId: "z-study")))

        // A fresh hub on the same config dir starts with the selection.
        let reopened = HubFixtures.makeHub(FakeRoon(), configDir: dir)
        let reopenedState = await reopened.state()
        XCTAssertEqual(reopenedState.selectedZoneId, "z-study")
    }

    func test_transportCallsControl() async throws {
        await connect()
        try await hub.selectZone("z-study")

        try await hub.transport(.playpause, zone: nil)
        try await hub.transport(.next, zone: "z-kitchen")
        try await hub.seek(seconds: 90, zone: nil)
        try await hub.setVolume(.absolute(40), zone: nil, output: nil)
        try await hub.setVolume(.delta(-5), zone: "z-kitchen", output: nil)
        try await hub.setVolume(.delta(3), zone: nil, output: "o-explicit")
        try await hub.setMute(true, zone: nil, output: nil)
        try await hub.setRepeat(.one, zone: nil)
        try await hub.setShuffle(true, zone: nil)
        try await hub.setAutoRadio(false, zone: nil)
        try await hub.playFromQueue(id: 7, zone: nil)
        try await hub.group(outputs: ["o-kitchen", "o-study"])
        try await hub.ungroup(outputs: ["o-kitchen"])
        try await hub.transfer(from: "z-kitchen", to: "z-study")

        // The hub's own queue follow (subscribeQueue) is not part of this test.
        let calls = await fake.calls.filter { !$0.hasPrefix("subscribeQueue") }
        XCTAssertEqual(calls, [
            "control playpause z-study",
            "control next z-kitchen",
            "seek 90 z-study",
            "setVolume 40 o-study",
            "adjustVolume -5 o-kitchen",
            "adjustVolume 3 o-explicit",
            "setMute true o-study",
            "changeSettings z-study shuffle=- loop=loop_one autoRadio=-",
            "changeSettings z-study shuffle=true loop=- autoRadio=-",
            "changeSettings z-study shuffle=- loop=- autoRadio=false",
            "playFromQueue 7 z-study",
            "group o-kitchen,o-study",
            "ungroup o-kitchen",
            "transfer z-kitchen z-study",
        ])
    }

    func test_unknownZoneNotFound() async throws {
        await connect()
        await assertNotFound { try await self.hub.nowPlaying(zone: "nope") }
        await assertNotFound { try await self.hub.transport(.play, zone: "nope") }
        await assertNotFound { try await self.hub.queue(zone: "nope", limit: 10) }
        await assertNotFound { try await self.hub.selectZone("nope") }
        await assertNotFound { try await self.hub.transfer(from: "z-kitchen", to: "nope") }
        let calls = await fake.calls
        XCTAssertFalse(calls.contains { $0.hasPrefix("control") || $0.hasPrefix("getQueue") || $0.hasPrefix("transfer") })
        XCTAssertNil(CentipedeConfig.load(from: dir.appendingPathComponent("config.json")).selectedZoneId)
    }

    func test_queueEntries() async throws {
        await connect()
        await fake.setQueue([
            HubFixtures.queueItem(id: 11, length: 200, imageKey: "q1", track: "Track A", artist: "Artist A", album: "Album A"),
            HubFixtures.queueItem(id: 12, track: "Track B"),
            HubFixtures.queueItem(id: 13),
        ])

        let list = try await hub.queue(zone: "z-kitchen", limit: 2)
        XCTAssertEqual(list, QueueList(items: [
            QueueEntry(queueItemId: 11, lengthSec: 200, imageKey: "q1", track: "Track A", artist: "Artist A", album: "Album A"),
            QueueEntry(queueItemId: 12, track: "Track B"),
        ]))
        let calls = await fake.calls
        XCTAssertTrue(calls.contains("getQueue z-kitchen 2"))

        await assertBadRequest { try await self.hub.queue(zone: nil, limit: 0) }
    }

    func test_zonesMapToZoneInfo() async throws {
        await connect()
        let zones = try await hub.zones()
        XCTAssertEqual(zones.first, ZoneInfo(
            id: "z-kitchen", displayName: "Kitchen", state: "playing",
            outputs: [OutputInfo(id: "o-kitchen", displayName: "Kitchen Speaker",
                                 volume: VolumeInfo(value: 30, min: 0, max: 100, isMuted: false))],
            nowPlaying: ZoneNowPlaying(track: "So What", artist: "Miles Davis", album: "Kind of Blue")
        ))
    }

    func test_subscribeZonesReplaysLatestToNewSubscriber() async throws {
        await connect()
        var it = hub.subscribeZones().makeAsyncIterator()
        let first = await it.next()
        XCTAssertEqual(first?.map(\.id.rawValue), ["z-kitchen", "z-study"])
    }

    func test_queueEventForSelectedZone() async throws {
        await fake.setQueue([HubFixtures.queueItem(id: 1, track: "Q")])
        let events = hub.subscribe()
        await connect()
        try await hub.selectZone("z-study")
        let event = await firstMatch(events) {
            if case .queue(let zone, _) = $0 { return zone == "z-study" } else { return false }
        }
        XCTAssertEqual(event, .queue(zone: "z-study", items: [QueueEntry(queueItemId: 1, track: "Q")]))
    }

    // MARK: helpers

    private func assertNotFound<T>(_ op: @escaping () async throws -> T, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await op()
            XCTFail("expected not_found", file: file, line: line)
        } catch let e as HubError {
            XCTAssertEqual(e.code, .notFound, file: file, line: line)
        } catch {
            XCTFail("unexpected error \(error)", file: file, line: line)
        }
    }

    private func assertBadRequest<T>(_ op: @escaping () async throws -> T, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await op()
            XCTFail("expected bad_request", file: file, line: line)
        } catch let e as HubError {
            XCTAssertEqual(e.code, .badRequest, file: file, line: line)
        } catch {
            XCTFail("unexpected error \(error)", file: file, line: line)
        }
    }
}

// MARK: - Fix round 1

final class HubEventThrottleTests: XCTestCase {
    private var dir: URL!

    override func setUp() async throws { dir = try HubFixtures.tempDir() }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    private func zone(seek: Int, track: String = "So What", state: String = "playing") -> Zone {
        HubFixtures.zone(id: "z1", name: "Kitchen", state: state, track: track, artist: "Miles Davis",
                         album: "Kind of Blue", length: 545, seek: seek, outputs: [(id: "o1", name: "Speaker")])
    }

    /// Events up to and including the first that satisfies `isEnd`.
    private func collect(_ stream: AsyncStream<HubEvent>, until isEnd: @escaping @Sendable (HubEvent) -> Bool) async -> [HubEvent] {
        let box = OSAllocatedUnfairLock(initialState: [HubEvent]())
        _ = await firstMatch(stream) { e in
            box.withLock { $0.append(e) }
            return isEnd(e)
        }
        return box.withLock { $0 }
    }

    func test_seekTicksDoNotRepublishZones() async throws {
        let fake = FakeRoon()
        let hub = HubFixtures.makeHub(fake, configDir: dir)
        let events = hub.subscribe()
        let app = hub.subscribeZones()
        fake.setConnected()
        for s in 1...5 { fake.sendZones([zone(seek: s)]) }
        fake.sendZones([zone(seek: 6, state: "paused")])   // sentinel: a real change

        let got = await collect(events) {
            if case .zones(let z) = $0 { return z.first?.state == "paused" } else { return false }
        }
        let zonesEvents = got.filter { if case .zones = $0 { return true } else { return false } }
        XCTAssertEqual(zonesEvents.count, 2)

        // The app's RoonKit zone stream still gets every update (bounded wait).
        let count = OSAllocatedUnfairLock(initialState: 0)
        _ = await firstMatch(app) { _ in
            count.withLock { $0 += 1; return $0 == 6 }
        }
        XCTAssertEqual(count.withLock { $0 }, 6)
    }

    func test_nowPlayingTicksAtMostOncePerSecond() async throws {
        let clock = ManualClock()
        let fake = FakeRoon()
        let hub = HubFixtures.makeHub(fake, configDir: dir, timing: Hub.Timing(now: { clock.now }))
        let events = hub.subscribe()
        fake.setConnected()

        // Three ticks within the same second: only the first goes out.
        for s in 1...3 { fake.sendZones([zone(seek: s)]) }
        // Wait until the hub has applied all three before moving the clock.
        await eventually { (try? await hub.nowPlaying(zone: nil).positionSec) == 3 }
        clock.advance(.seconds(1))
        fake.sendZones([zone(seek: 4)])                        // a second later: sent
        fake.sendZones([zone(seek: 5)])                        // same second: dropped
        await eventually { (try? await hub.nowPlaying(zone: nil).positionSec) == 5 }
        fake.sendZones([zone(seek: 5, track: "Freddie Freeloader")])   // track change: sent at once

        let got = await collect(events) {
            if case .nowPlaying(let np) = $0 { return np.track == "Freddie Freeloader" } else { return false }
        }
        let positions = got.compactMap { e -> Int? in
            if case .nowPlaying(let np) = e { return np.positionSec } else { return nil }
        }
        XCTAssertEqual(positions, [1, 4, 5])
    }

    func test_outputIdResolvesToItsZone() async throws {
        let fake = FakeRoon()
        let hub = HubFixtures.makeHub(fake, configDir: dir)
        fake.setConnected()
        fake.sendZones([
            zone(seek: 0),
            HubFixtures.zone(id: "z2", name: "Study", outputs: [(id: "o2", name: "DAC")]),
        ])
        await eventually { (try? await hub.zones().count) == 2 }

        try await hub.transport(.pause, zone: "o1")
        try await hub.transfer(from: "o1", to: "o2")
        try await hub.selectZone("o2")
        try await hub.setVolume(.absolute(20), zone: "o2", output: nil)
        let np = try await hub.nowPlaying(zone: "o1")
        XCTAssertEqual(np.zone, "Kitchen")
        let state = await hub.state()
        XCTAssertEqual(state.selectedZoneId, "z2")

        let calls = await fake.calls.filter { !$0.hasPrefix("subscribeQueue") }
        XCTAssertEqual(calls, ["control pause z1", "transfer z1 z2", "setVolume 20 o2"])

        do {
            try await hub.transport(.pause, zone: "o-unknown")
            XCTFail("expected not_found")
        } catch let e as HubError {
            XCTAssertEqual(e.code, .notFound)
        }
    }

    func test_queueFollowRetriesAfterEarlyFailure() async throws {
        let clock = ManualClock()
        let fake = FakeRoon()
        await fake.setQueueFailures(1)
        await fake.setQueue([HubFixtures.queueItem(id: 9, track: "Q")])
        let hub = HubFixtures.makeHub(fake, configDir: dir,
                                      timing: Hub.Timing(queueRetry: .seconds(60), now: { clock.now }))
        let events = hub.subscribe()
        fake.setConnected()
        fake.sendZones([zone(seek: 1)])

        // First subscribe fails; the hub forgets the zone and holds it back.
        await eventually { let z = await hub.queueZone; let r = await hub.queueRetry; return z == nil && r != nil }

        // Inside the window a zones update does not resubscribe.
        fake.sendZones([zone(seek: 2)])
        await eventually { (try? await hub.nowPlaying(zone: nil).positionSec) == 2 }
        var subscribes = await fake.calls.filter { $0.hasPrefix("subscribeQueue") }.count
        XCTAssertEqual(subscribes, 1)

        // After it, the next zones update retries and the queue comes through.
        clock.advance(.seconds(61))
        fake.sendZones([zone(seek: 3)])
        let event = await firstMatch(events) { if case .queue = $0 { return true } else { return false } }
        XCTAssertEqual(event, .queue(zone: "z1", items: [QueueEntry(queueItemId: 9, track: "Q")]))
        subscribes = await fake.calls.filter { $0.hasPrefix("subscribeQueue") }.count
        XCTAssertEqual(subscribes, 2)
    }

    // MARK: Fix round 2

    func test_queueRetryHappensWithoutZoneUpdates() async throws {
        let fake = FakeRoon()
        await fake.setQueueFailures(1)
        await fake.setQueue([HubFixtures.queueItem(id: 9, track: "Q")])
        let hub = HubFixtures.makeHub(fake, configDir: dir, timing: Hub.Timing(queueRetry: .milliseconds(50)))
        let events = hub.subscribe()
        fake.setConnected()
        fake.sendZones([zone(seek: 1, state: "paused")])   // the only zones update

        let event = await firstMatch(events) { if case .queue = $0 { return true } else { return false } }
        XCTAssertEqual(event, .queue(zone: "z1", items: [QueueEntry(queueItemId: 9, track: "Q")]))
        let subscribes = await fake.calls.filter { $0.hasPrefix("subscribeQueue") }.count
        XCTAssertEqual(subscribes, 2)
        let retry = await hub.queueRetry
        XCTAssertNil(retry)
    }

    func test_selectOtherZoneNotBlockedByRetryWindow() async throws {
        let fake = FakeRoon()
        await fake.setQueueFailures(1)
        await fake.setQueue([HubFixtures.queueItem(id: 3, track: "S")])
        // A long window: only the failed zone may be held back by it.
        let hub = HubFixtures.makeHub(fake, configDir: dir, timing: Hub.Timing(queueRetry: .seconds(60)))
        let events = hub.subscribe()
        fake.setConnected()
        fake.sendZones([
            zone(seek: 1),
            HubFixtures.zone(id: "z2", name: "Study", outputs: [(id: "o2", name: "DAC")]),
        ])
        await eventually { let r = await hub.queueRetry; return r?.zone.rawValue == "z1" }

        try await hub.selectZone("z2")
        let event = await firstMatch(events) {
            if case .queue(let z, _) = $0 { return z == "z2" } else { return false }
        }
        XCTAssertEqual(event, .queue(zone: "z2", items: [QueueEntry(queueItemId: 3, track: "S")]))
        let retry = await hub.queueRetry
        XCTAssertNil(retry, "following another zone clears the retry window")
    }

    func test_pausedSeekPublishesImmediately() async throws {
        let clock = ManualClock()
        let fake = FakeRoon()
        let hub = HubFixtures.makeHub(fake, configDir: dir, timing: Hub.Timing(now: { clock.now }))
        let events = hub.subscribe()
        fake.setConnected()
        fake.sendZones([zone(seek: 10, state: "paused")])
        fake.sendZones([zone(seek: 200, state: "paused")])   // seek while paused, same instant

        let event = await firstMatch(events) {
            if case .nowPlaying(let np) = $0 { return np.positionSec == 200 } else { return false }
        }
        XCTAssertNotNil(event, "a paused seek must not be throttled away")
    }
}
