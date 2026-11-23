import Foundation
import XCTest
@testable import CentipedeHub

final class EventBusTests: XCTestCase {
    func test_twoSubscribersBothReceiveEvents() async throws {
        let bus = EventBus<Int>()
        let a = bus.subscribe()
        let b = bus.subscribe()
        bus.publish(1)
        bus.publish(2)
        bus.finish()

        var gotA: [Int] = []
        for await v in a { gotA.append(v) }
        var gotB: [Int] = []
        for await v in b { gotB.append(v) }
        XCTAssertEqual(gotA, [1, 2])
        XCTAssertEqual(gotB, [1, 2])
    }

    func test_hubEventsReachTwoSubscribers() async throws {
        let dir = try HubFixtures.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fake = FakeRoon()
        let hub = HubFixtures.makeHub(fake, configDir: dir)
        let a = hub.subscribe()
        let b = hub.subscribe()
        fake.setConnected()

        let expected = HubEvent.roon(.connected(coreName: "Test Core"))
        let gotA = await firstMatch(a) { $0 == expected }
        let gotB = await firstMatch(b) { $0 == expected }
        XCTAssertEqual(gotA, expected)
        XCTAssertEqual(gotB, expected)
    }

    func test_slowSubscriberKeepsNewest64AndPublishDoesNotBlock() async throws {
        let bus = EventBus<Int>()
        let slow = bus.subscribe()
        for i in 0..<1000 { bus.publish(i) }   // nobody reading: must not block
        bus.finish()
        var got: [Int] = []
        for await v in slow { got.append(v) }
        XCTAssertEqual(got, Array(936..<1000))
        XCTAssertEqual(EventBus<Int>.bufferSize, 64)
    }

    func test_replayLatestToNewSubscriber() async throws {
        let bus = EventBus<String>(replayLatest: true)
        bus.publish("old")
        bus.publish("new")
        let late = bus.subscribe()
        bus.finish()
        var got: [String] = []
        for await v in late { got.append(v) }
        XCTAssertEqual(got, ["new"])
    }

    func test_cancelledSubscriberIsRemoved() async throws {
        let bus = EventBus<Int>()
        let task = Task { for await _ in bus.subscribe() {} }
        await eventually { bus.subscriberCount == 1 }
        task.cancel()
        await eventually { bus.subscriberCount == 0 }
    }
}
