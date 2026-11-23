import Foundation
import XCTest
import RoonKit
import CentipedeCore
@testable import CentipedeHub

/// What Centipede.app uses of the hub in-process beyond `HubAPI`: the queue
/// stream shared with the hub's own follow, clearing the selected zone, and
/// the WebSocket snapshot.
final class HubAppSurfaceTests: XCTestCase {
    private var dir: URL!
    private var fake: FakeRoon!
    private var hub: Hub!

    private let kitchen = HubFixtures.zone(
        id: "z-kitchen", name: "Kitchen", state: "playing",
        track: "So What", artist: "Miles Davis", album: "Kind of Blue", length: 545, seek: 12,
        outputs: [(id: "o-kitchen", name: "Kitchen Speaker")]
    )
    private let study = HubFixtures.zone(
        id: "z-study", name: "Study", state: "paused",
        track: "Roygbiv", artist: "Boards of Canada", album: "Music Has the Right to Children",
        length: 151, seek: 40, outputs: [(id: "o-study", name: "Study DAC")]
    )
    private let items = [HubFixtures.queueItem(id: 1, track: "One"), HubFixtures.queueItem(id: 2, track: "Two")]

    override func setUp() async throws {
        dir = try HubFixtures.tempDir()
        fake = FakeRoon()
        await fake.setQueue(items)
        hub = HubFixtures.makeHub(fake, configDir: dir)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    /// Connected, both zones known, the hub following the first zone's queue.
    private func connect() async {
        fake.setConnected()
        fake.sendZones([kitchen, study])
        let fake = fake!
        await eventually { await fake.calls.contains("subscribeQueue z-kitchen 100") }
    }

    private func subscribeCount() async -> Int {
        await fake.calls.filter { $0.hasPrefix("subscribeQueue") }.count
    }

    func test_appQueueForFollowedZoneSharesTheHubsSubscription() async throws {
        await connect()
        let stream = try await hub.queue(for: ZoneID(rawValue: "z-kitchen"), maxItemCount: 100)
        var it = stream.makeAsyncIterator()
        let first = try await it.next()
        XCTAssertEqual(first?.map(\.queueItemId), [1, 2])
        let count = await subscribeCount()
        XCTAssertEqual(count, 1, "the app's queue must not open a second Roon subscription")
    }

    func test_appQueueHonoursASmallerLimit() async throws {
        await connect()
        let stream = try await hub.queue(for: ZoneID(rawValue: "z-kitchen"), maxItemCount: 1)
        var it = stream.makeAsyncIterator()
        let first = try await it.next()
        XCTAssertEqual(first?.map(\.queueItemId), [1])
    }

    func test_appQueueForAnotherZoneSubscribesItself() async throws {
        await connect()
        let stream = try await hub.queue(for: ZoneID(rawValue: "z-study"), maxItemCount: 100)
        var it = stream.makeAsyncIterator()
        _ = try await it.next()
        let calls = await fake.calls
        XCTAssertTrue(calls.contains("subscribeQueue z-study 100"), "\(calls)")
    }

    func test_sharedQueueEndsWhenTheFollowStops() async throws {
        await connect()
        let stream = try await hub.queue(for: ZoneID(rawValue: "z-kitchen"), maxItemCount: 100)
        var it = stream.makeAsyncIterator()
        _ = try await it.next()
        // The socket dropped: the hub stops following, as a dead Roon stream would end.
        fake.setState(.disconnected)
        let next = try await it.next()
        XCTAssertNil(next)
    }

    func test_clearSelectedZone() async throws {
        await connect()
        try await hub.selectZone("z-study")
        let events = hub.subscribe()
        try await hub.clearSelectedZone()
        let state = await hub.state()
        XCTAssertNil(state.selectedZoneId)
        XCTAssertNil(CentipedeConfig.load(from: dir.appendingPathComponent("config.json")).selectedZoneId)
        let event = await firstMatch(events) { if case .hub = $0 { return true } else { return false } }
        XCTAssertEqual(event, .hub(HubState(roon: .connected(coreName: "Test Core"), selectedZoneId: nil)))
    }

    func test_eventSnapshot() async throws {
        await connect()
        let hub = hub!
        await eventually { (try? await hub.nowPlaying(zone: nil)) != nil }
        let snapshot = await hub.eventSnapshot()
        XCTAssertEqual(snapshot.first, .roon(.connected(coreName: "Test Core")))
        XCTAssertTrue(snapshot.contains(.hub(HubState(roon: .connected(coreName: "Test Core"), selectedZoneId: nil))))
        XCTAssertTrue(snapshot.contains { if case .zones(let z) = $0 { return z.count == 2 } else { return false } })
        XCTAssertTrue(snapshot.contains { if case .nowPlaying(let np) = $0 { return np.zone == "Kitchen" } else { return false } })
    }

    // MARK: Fix round 1: dedicated connection-state stream

    func test_roonStatesReplaysCurrentAndFollowsEveryChange() async throws {
        var it = hub.roonStates().makeAsyncIterator()
        let initial = await it.next()
        XCTAssertEqual(initial, .disconnected)
        fake.setConnected()
        let next = await it.next()
        XCTAssertEqual(next, .connected(coreName: "Test Core"))
        // Re-sent on every reconnect, even unchanged.
        fake.setConnected()
        let again = await it.next()
        XCTAssertEqual(again, .connected(coreName: "Test Core"))
    }
}
