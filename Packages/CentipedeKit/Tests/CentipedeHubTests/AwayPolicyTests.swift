import XCTest
@testable import CentipedeHub

/// One slow probe must not drop a healthy session, but a network change
/// must still go away at once. (Copy of the app's tests, for the hub's copy.)
final class AwayPolicyTests: XCTestCase {
    func testConnectedWithoutPathChangeIsConfirmed() {
        XCTAssertTrue(AwayPolicy.confirmBeforeTeardown(clientConnected: true, sinceLastPathChange: nil))
        XCTAssertTrue(AwayPolicy.confirmBeforeTeardown(clientConnected: true, sinceLastPathChange: .seconds(40)))
    }

    func testRecentPathChangeGoesAwayAtOnce() {
        XCTAssertFalse(AwayPolicy.confirmBeforeTeardown(clientConnected: true, sinceLastPathChange: .seconds(2)))
    }

    func testNotConnectedGoesAwayAtOnce() {
        XCTAssertFalse(AwayPolicy.confirmBeforeTeardown(clientConnected: false, sinceLastPathChange: nil))
        XCTAssertFalse(AwayPolicy.confirmBeforeTeardown(clientConnected: false, sinceLastPathChange: .seconds(40)))
    }

    func testWindowIsConfigurable() {
        XCTAssertTrue(AwayPolicy.confirmBeforeTeardown(clientConnected: true, sinceLastPathChange: .seconds(2), window: .seconds(1)))
        XCTAssertFalse(AwayPolicy.confirmBeforeTeardown(clientConnected: true, sinceLastPathChange: .seconds(2), window: .seconds(3)))
    }

    func testPathChangeClockMarksEachElementAndPassesItThrough() async {
        let clock = PathChangeClock()
        XCTAssertNil(clock.sinceLast())
        let (source, input) = AsyncStream<Bool>.makeStream()
        var output = clock.observing(source).makeAsyncIterator()
        input.yield(false)
        let first = await output.next()
        XCTAssertEqual(first, false)
        let since = clock.sinceLast()
        XCTAssertNotNil(since)
        XCTAssertLessThan(since ?? .seconds(99), .seconds(1))
        input.yield(true)
        let second = await output.next()
        XCTAssertEqual(second, true)
        input.finish()
        let end = await output.next()
        XCTAssertNil(end)
    }

    func testPathChangeClockUsesInjectedClock() async {
        let manual = ManualClock()
        let clock = PathChangeClock(now: { manual.now })
        clock.mark()
        manual.advance(.seconds(7))
        XCTAssertEqual(clock.sinceLast(), .seconds(7))
    }

    func testObservingCallsOnChange() async {
        let clock = PathChangeClock()
        let (source, input) = AsyncStream<Bool>.makeStream()
        let (changes, changed) = AsyncStream<Void>.makeStream()
        var output = clock.observing(source) { changed.yield(()) }.makeAsyncIterator()
        input.yield(true)
        _ = await output.next()
        var it = changes.makeAsyncIterator()
        let got: Void? = await it.next()
        XCTAssertNotNil(got)
    }
}
