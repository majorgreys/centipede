import XCTest
import AppKit
@testable import CentipedeUITestHost  // fixture host (same Centipede/ sources); see project.yml

/// The popover must close like a menu even though macOS refuses
/// `NSApp.activate()` from a status item click (the panel then never becomes
/// key, so `windowDidResignKey` alone never fires).
@MainActor
final class PopoverDismissalTests: XCTestCase {
    /// A key panel without app activation: Escape and resign-key work.
    func test_panel_becomesKeyWithoutActivatingTheApp() {
        let panel = PopoverPanel()
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(panel.canBecomeKey)
    }

    func test_spaceChange_dismisses() {
        var count = 0
        let dismissal = PopoverDismissal { count += 1 }
        dismissal.start()
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification,
                                                   object: NSWorkspace.shared)
        XCTAssertEqual(count, 1)
        dismissal.stop()
    }

    func test_appResigningActive_dismisses() {
        var count = 0
        let dismissal = PopoverDismissal { count += 1 }
        dismissal.start()
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        XCTAssertEqual(count, 1)
        dismissal.stop()
    }

    func test_stopped_neverDismisses() {
        var count = 0
        let dismissal = PopoverDismissal { count += 1 }
        dismissal.start()
        dismissal.stop()
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification,
                                                   object: NSWorkspace.shared)
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        XCTAssertEqual(count, 0)
        XCTAssertFalse(dismissal.isActive)
    }

    func test_start_isIdempotent() {
        var count = 0
        let dismissal = PopoverDismissal { count += 1 }
        dismissal.start()
        dismissal.start()
        XCTAssertTrue(dismissal.isActive)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification,
                                                   object: NSWorkspace.shared)
        XCTAssertEqual(count, 1, "one set of observers, not two")
        dismissal.stop()
    }
}
