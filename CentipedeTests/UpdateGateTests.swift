import XCTest
import RoonKit
@testable import CentipedeUITestHost  // fixture host (same Centipede/ sources); see project.yml

/// Sparkle may only reach the update feed while the Roon Core answers (i.e.
/// we're on the Core's network).
final class UpdateGateTests: XCTestCase {
    func testScheduledCheckBlockedWhileAway() {
        let gate = UpdateGate()
        gate.reachability = .away
        XCTAssertFalse(gate.mayCheck())
    }

    /// A user check while away makes no request.
    func testUserCheckBlockedWhileAway() {
        let gate = UpdateGate()
        for r: Reachability in [.unknown, .away, .localNetworkDenied] {
            gate.reachability = r
            XCTAssertFalse(gate.mayCheck(), "\(r)")
        }
        gate.reachability = .reachable
        XCTAssertTrue(gate.mayCheck())
    }

    func testStartsBlocked() {
        XCTAssertFalse(UpdateGate().mayCheck())
    }

    func testCatchUpWhenOverdue() {
        let now = Date()
        let gate = UpdateGate()
        gate.lastCheck = now.addingTimeInterval(-25 * 3600)
        XCTAssertTrue(gate.shouldCatchUp(now: now, interval: 86400))
        gate.lastCheck = now.addingTimeInterval(-3600)
        XCTAssertFalse(gate.shouldCatchUp(now: now, interval: 86400))
    }

    /// Never checked (first launch, or every scheduled check so far was
    /// blocked while away): the first reachable moment catches up.
    func testCatchUpWhenNeverChecked() {
        let gate = UpdateGate()
        gate.lastCheck = nil
        XCTAssertTrue(gate.shouldCatchUp(now: Date(), interval: 86400))
    }

    // MARK: Fix round 1: Sparkle's own timer never reaches the feed

    /// Sparkle's timer runs on wall time, so a check due during sleep fires
    /// right after wake, before any probe. Only checks the app itself
    /// started (after a fresh `.reachable`) may go through.
    func testSparkleScheduledBackgroundCheckRefusedEvenWhenReachable() {
        let gate = UpdateGate()
        gate.reachability = .reachable
        XCTAssertFalse(gate.mayPerform(.background))
        XCTAssertTrue(gate.mayPerform(.user))
    }

    func testBackgroundAllowanceIsConsumedOnce() {
        let gate = UpdateGate()
        gate.reachability = .reachable
        gate.allowNextBackgroundCheck()
        XCTAssertTrue(gate.mayPerform(.background))
        XCTAssertFalse(gate.mayPerform(.background))
    }

    func testBackgroundAllowanceStillNeedsReachable() {
        let gate = UpdateGate()
        gate.reachability = .reachable
        gate.allowNextBackgroundCheck()
        gate.reachability = .away
        XCTAssertFalse(gate.mayPerform(.background))
        // ...and a refused attempt used it up.
        gate.reachability = .reachable
        XCTAssertFalse(gate.mayPerform(.background))
    }

    func testBackgroundAllowanceExpires() {
        let now = Date()
        let gate = UpdateGate()
        gate.reachability = .reachable
        gate.allowNextBackgroundCheck(now: now)
        XCTAssertFalse(gate.mayPerform(.background, now: now.addingTimeInterval(UpdateGate.allowanceWindow + 1)))
    }

    /// Sleep and network-path changes make the last answer stale.
    func testInvalidateBlocksUserCheckUntilNextProbe() {
        let gate = UpdateGate()
        gate.reachability = .reachable
        gate.allowNextBackgroundCheck()
        gate.invalidate()
        XCTAssertEqual(gate.reachability, .unknown)
        XCTAssertFalse(gate.mayCheck())
        XCTAssertFalse(gate.mayPerform(.user))
        gate.reachability = .reachable
        XCTAssertFalse(gate.mayPerform(.background), "invalidate drops a pending allowance")
        XCTAssertTrue(gate.mayPerform(.user))
    }
}
