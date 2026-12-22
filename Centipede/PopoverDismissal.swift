import AppKit

/// Closes the popover the way a menu closes, while it is open: on a click in
/// any other app (a window, the desktop, another menu bar item), on a Space
/// change, and when the app stops being active.
///
/// `windowDidResignKey` alone is not enough: on macOS 27 the system refuses
/// `NSApp.activate()` from a status item click, so the app stays inactive and
/// another app's window can take the click without the panel ever losing key
/// status. A global monitor sees clicks delivered to other apps (it needs no
/// Accessibility permission for mouse events); clicks in the panel itself
/// never reach it.
@MainActor
final class PopoverDismissal {
    private let onDismiss: @MainActor () -> Void
    /// Clicks to leave alone (the status item's own: its action toggles).
    private let ignoresClick: @MainActor (NSPoint) -> Bool
    private var mouseMonitor: Any?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    var isActive: Bool { mouseMonitor != nil || !observers.isEmpty }

    init(ignoresClick: @escaping @MainActor (NSPoint) -> Bool = { _ in false },
         onDismiss: @escaping @MainActor () -> Void) {
        self.ignoresClick = ignoresClick
        self.onDismiss = onDismiss
    }

    /// Starts watching; call when the popover opens. A second call is a no-op.
    func start() {
        guard !isActive else { return }
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            // Global events carry no window: read the pointer in screen space.
            let location = NSEvent.mouseLocation
            MainActor.assumeIsolated {
                guard let self, !self.ignoresClick(location) else { return }
                self.onDismiss()
            }
        }
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.activeSpaceDidChangeNotification)
        observe(NotificationCenter.default, NSApplication.didResignActiveNotification)
    }

    /// Stops watching; call when the popover closes.
    func stop() {
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        mouseMonitor = nil
        for (center, token) in observers { center.removeObserver(token) }
        observers = []
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onDismiss() }
        }
        observers.append((center, token))
    }
}
