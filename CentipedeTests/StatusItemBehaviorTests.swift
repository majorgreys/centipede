import XCTest
import AppKit
import SwiftUI
@testable import CentipedeUITestHost  // fixture host (same Centipede/ sources); see project.yml

/// The app once quit when MenuBarAgent restarted (a `MenuBarExtra` status item
/// had `.terminationOnRemoval`). These tests read the live status item that
/// the fixture host's `StatusItemController` created.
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
            if !items.isEmpty { return items }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw XCTSkip("no status item found; NSStatusBarWindow internals changed?")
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
        XCTAssertTrue(items.contains { $0.isVisible })
    }

    func test_app_doesNotQuitWhenLastWindowCloses() throws {
        let delegate = try XCTUnwrap(NSApp.delegate)
        let answer = delegate.applicationShouldTerminateAfterLastWindowClosed?(NSApp) ?? false
        XCTAssertFalse(answer)
    }

    /// The button carries the accessibility name UI tests click, and a
    /// template image (no SwiftUI label, which re-snapshotted in a loop).
    func test_statusItem_isPlainTemplateButton() async throws {
        let items = try await statusItems()
        let button = try XCTUnwrap(items.compactMap(\.button).first)
        XCTAssertEqual(button.accessibilityLabel(), MenuBarLabel.accessibilityName)
        XCTAssertEqual(button.image?.isTemplate, true)
        XCTAssertTrue(button.subviews.allSatisfy { !($0 is NSHostingView<AnyView>) })
    }
}
