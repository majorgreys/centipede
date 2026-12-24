import XCTest
import HQPlayerKit
@testable import CentipedeHub

/// HQPlayer calls get a deadline and always disconnect (centipede-7fu).
final class HubHQPlayerDeadlineTests: XCTestCase {
    private var dir: URL!
    private var fake: FakeHQPlayer!

    override func setUp() async throws {
        dir = try HubFixtures.tempDir()
        try #"{"host":"hqplayer.invalid","port":4321,"profiles":[]}"#
            .write(to: dir.appendingPathComponent("hqplayer.json"), atomically: true, encoding: .utf8)
        fake = FakeHQPlayer()
    }

    override func tearDown() async throws {
        await fake.releaseAll()
        try? FileManager.default.removeItem(at: dir)
    }

    private func hub(deadline: Duration = .milliseconds(200)) -> Hub {
        let fake = fake!
        return HubFixtures.makeHub(
            FakeRoon(), configDir: dir, timing: Hub.Timing(hqplayerDeadline: deadline),
            external: ExternalServices(
                makeHQPlayer: { _, _ in fake },
                makeLastFM: { _ in fatalError("unused") },
                makeListenBrainz: { _, _ in fatalError("unused") }))
    }

    func test_defaultDeadlineIsThreeSeconds() {
        XCTAssertEqual(Hub.Timing.defaultHQPlayerDeadline, .seconds(3))
        XCTAssertEqual(Hub.Timing().hqplayerDeadline, .seconds(3))
    }

    func test_statusThatNeverAnswersTimesOutAndDisconnects() async throws {
        await fake.set(hangStatus: true)
        let hub = hub()
        let start = ContinuousClock.now
        do {
            _ = try await hub.hqStatus()
            XCTFail("expected a timeout")
        } catch let e as HubError {
            XCTAssertEqual(e.code, .upstreamError)
            XCTAssertEqual(e.message, "HQPlayer didn't answer in time.")
        }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(2))
        let disconnects = await fake.disconnects
        XCTAssertGreaterThanOrEqual(disconnects, 1)
    }

    func test_connectThatNeverAnswersTimesOutAndDisconnects() async throws {
        await fake.set(hangConnect: true)
        let hub = hub()
        let start = ContinuousClock.now
        do {
            _ = try await hub.hqInfo()
            XCTFail("expected a timeout")
        } catch let e as HubError {
            XCTAssertEqual(e.message, "HQPlayer didn't answer in time.")
        }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(2))
        let disconnects = await fake.disconnects
        XCTAssertGreaterThanOrEqual(disconnects, 1)
    }

    func test_successDisconnects() async throws {
        let s = try await hub().hqStatus()
        XCTAssertEqual(s.activeFilter, "poly-sinc-gauss")
        let disconnects = await fake.disconnects
        XCTAssertGreaterThanOrEqual(disconnects, 1)
    }

    func test_statusAsksForOneSnapshotNotASubscription() async throws {
        _ = try await hub().hqStatus()
        let calls = await fake.statusCalls
        XCTAssertEqual(calls, ["snapshot"])
    }

    func test_failureDisconnectsAndIsUpstreamError() async throws {
        await fake.set(failStatus: true)
        do {
            _ = try await hub().hqStatus()
            XCTFail("expected error")
        } catch let e as HubError {
            XCTAssertEqual(e.code, .upstreamError)
            XCTAssertTrue(e.message.hasPrefix("HQPlayer status failed:"), e.message)
        }
        let disconnects = await fake.disconnects
        XCTAssertGreaterThanOrEqual(disconnects, 1)
    }

    func test_cancelledCallReturnsPromptlyAndDisconnects() async throws {
        await fake.set(hangStatus: true)
        let hub = hub(deadline: .seconds(30))
        let task = Task { try await hub.hqStatus() }
        try await Task.sleep(for: .milliseconds(100))
        let start = ContinuousClock.now
        task.cancel()
        let result = await task.result
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(2))
        guard case .failure(let error) = result else { return XCTFail("expected failure") }
        XCTAssertTrue(error is CancellationError, "\(error)")
        let disconnects = await fake.disconnects
        XCTAssertGreaterThanOrEqual(disconnects, 1)
    }

    func test_alreadyCancelledCallerNeverConnectsOrRunsTheBody() async throws {
        let hub = hub(deadline: .seconds(30))
        let task = Task { () -> HQStatusInfo in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await hub.hqStatus()
        }
        let result = await task.result
        guard case .failure(let error) = result else { return XCTFail("expected failure") }
        XCTAssertTrue(error is CancellationError, "\(error)")
        // Give a worker that slipped through time to connect and run.
        try await Task.sleep(for: .milliseconds(300))
        let events = await fake.events
        XCTAssertFalse(events.contains("status"), "\(events)")
        if let lastDisconnect = events.lastIndex(of: "disconnect") {
            XCTAssertFalse(events[lastDisconnect...].contains("connect"), "\(events)")
        }
        XCTAssertEqual(events.last, "disconnect", "\(events)")
    }

    func test_workerDisconnectsWhenItFinishesAfterTheDeadline() async throws {
        await fake.set(hangStatus: true)
        _ = try? await hub().hqStatus()
        await fake.releaseAll()
        try await Task.sleep(for: .milliseconds(200))
        let events = await fake.events
        XCTAssertEqual(events.last, "disconnect", "\(events)")
    }
}

/// A HQPlayer that can hang (ignoring cancellation, like a socket read) until
/// `releaseAll()`.
private actor FakeHQPlayer: HQPlayerControlling {
    private(set) var disconnects = 0
    private(set) var statusCalls: [String] = []
    private(set) var events: [String] = []
    private var hangConnect = false
    private var hangStatus = false
    private var failStatus = false
    private var parked: [CheckedContinuation<Void, Never>] = []

    func set(hangConnect: Bool = false, hangStatus: Bool = false, failStatus: Bool = false) {
        self.hangConnect = hangConnect
        self.hangStatus = hangStatus
        self.failStatus = failStatus
    }

    func releaseAll() {
        parked.forEach { $0.resume() }
        parked.removeAll()
    }

    private func park() async {
        await withCheckedContinuation { parked.append($0) }
    }

    struct Boom: Error {}

    private static let sample = HQPlayerStatus(activeFilter: "poly-sinc-gauss", state: 2)

    func connect() async throws { events.append("connect"); if hangConnect { await park() } }
    func disconnect() async { disconnects += 1; events.append("disconnect") }
    func status() async throws -> HQPlayerStatus {
        statusCalls.append("subscribe")
        return try await answerStatus()
    }
    func statusSnapshot() async throws -> HQPlayerStatus {
        statusCalls.append("snapshot")
        return try await answerStatus()
    }
    private func answerStatus() async throws -> HQPlayerStatus {
        events.append("status")
        if hangStatus { await park(); events.append("status answered late") }
        if failStatus { throw Boom() }
        return Self.sample
    }
    func getInfo() async throws -> HQPlayerInfo {
        HQPlayerInfo(engine: "5.36.3", name: "fake", platform: "Mac", product: "HQPlayer", version: "5")
    }
    func getFilters() async throws -> [HQPlayerFilter] { [] }
    func getShapers() async throws -> [HQPlayerShaper] { [] }
    func getRates() async throws -> [Int] { [] }
    func getModes() async throws -> [String] { [] }
    func setFilter(value: String) async throws {}
    func setShaping(value: String) async throws {}
    func setRate(value: Int) async throws {}
    func setMode(value: String) async throws {}
    func volume(db: Double) async throws {}
    func play() async throws {}
    func pause() async throws {}
    func stop() async throws {}
    func next() async throws {}
    func previous() async throws {}
    func seek(seconds: Int) async throws {}
    func applyProfile(_ profile: HQPlayerProfile) async throws {}
}
