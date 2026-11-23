import XCTest
import AppKit
@testable import CentipedeUITestHost  // fixture host (same Centipede/ sources); see project.yml

/// The app quit when MenuBarAgent restarted. A `MenuBarExtra` built
/// without `isInserted:` gets `.terminationOnRemoval`, so AppKit terminates the
/// app when the status item's host goes away. These tests read the live status
/// item that the fixture host's MenuBarExtra scene created.
@MainActor
final class StatusItemBehaviorTests: XCTestCase {
    /// Status items owned by this process. AppKit has no public list, so this
    /// reads `statusItem` off each NSStatusBarWindow (test-only private KVC).
    private func statusItems() async throws -> [NSStatusItem] {
        // The scene inserts its item shortly after launch.
        for _ in 0..<50 {
            let items = NSApp.windows.compactMap { window -> NSStatusItem? in
                guard window.className == "NSStatusBarWindow",
                      window.responds(to: NSSelectorFromString("statusItem")) else { return nil }
                return window.value(forKey: "statusItem") as? NSStatusItem
            }
            if items.contains(where: { $0.behavior.contains(.removalAllowed) }) { return items }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw XCTSkip("no removable status item found; NSStatusBarWindow internals changed?")
    }

    func test_statusItem_doesNotTerminateAppOnRemoval() async throws {
        let items = try await statusItems()
        for item in items {
            XCTAssertFalse(item.behavior.contains(.terminationOnRemoval),
                           "behavior=\(item.behavior.rawValue): app would quit when MenuBarAgent restarts")
        }
    }

    func test_statusItem_isVisible() async throws {
        let items = try await statusItems()
        XCTAssertTrue(items.contains { $0.behavior.contains(.removalAllowed) && $0.isVisible })
    }

    func test_app_doesNotQuitWhenLastWindowCloses() throws {
        let delegate = try XCTUnwrap(NSApp.delegate)
        let answer = delegate.applicationShouldTerminateAfterLastWindowClosed?(NSApp) ?? false
        XCTAssertFalse(answer)
    }

    func test_reinsertDelay_isShort() {
        XCTAssertGreaterThan(CentipedeApp.reinsertDelay, .zero)
        XCTAssertLessThanOrEqual(CentipedeApp.reinsertDelay, .seconds(5))
    }
}
