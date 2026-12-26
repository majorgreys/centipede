import AppKit
import SwiftUI
import Observation

/// The menubar item and its popover, in AppKit rather than SwiftUI's
/// `MenuBarExtra`.
///
/// On macOS 27 status items are drawn by MenuBarAgent from snapshots
/// ("replicants") of the app's status button. `MenuBarExtra` re-renders its
/// SwiftUI label and re-snapshots it whenever it sees a change; after a
/// MenuBarAgent restart that got into a loop (Centipede at ~45% CPU, every
/// pass also work for MenuBarAgent). Here the button holds a plain template
/// image, and its image, tint and tooltip are set only when
/// `Player.menuBarAppearance` changes. AppKit re-hosts the item by itself
/// when MenuBarAgent restarts, and the default behavior has no
/// `.terminationOnRemoval`, so a restart never quits the app.
@MainActor
final class StatusItemController: NSObject, NSWindowDelegate {
    private let player: Player
    private let statusItem: NSStatusItem
    private let panel: PopoverPanel
    private let hosting: PopoverHostingView
    /// The popover's SwiftUI content. Installed in `hosting` only while the
    /// panel is open: a hidden hosting view still renders every update (and
    /// runs animations), which cost ~20% CPU with the popover closed.
    private let content: AnyView
    /// When the panel last closed because it lost key status. A click on the
    /// status item that arrives right after (the click that took focus away)
    /// must not reopen it.
    private var lastResignClose: Date = .distantPast
    /// Closes the popover on a click elsewhere, a Space change or the app
    /// resigning active; see `PopoverDismissal`.
    private var dismissal: PopoverDismissal!
    /// Called at the top of `showPopover`, before the content is built;
    /// true when the global shortcut opened it.
    var willShow: ((_ viaShortcut: Bool) -> Void)?
    /// Escape with nothing in the popover handling it: true when it was used
    /// (Ask mode left), else the popover closes.
    var onEscape: (() -> Bool)?
    /// Whether the ask can take a new one (`AskModel.Phase.canSubmit`). The
    /// shortcut focuses the field only then: while an ask runs or a plan
    /// waits the field is still enabled, but focusing it would switch off
    /// Space/arrows/M on a popover opened to watch.
    var askCanSubmit: () -> Bool = { true }
    #if CENTIPEDE_FIXTURES
    /// Fixture builds only (`askReadyFocused`): a click opens the popover
    /// with the ask field focused, as the shortcut does.
    var opensWithFieldFocus = false
    #endif

    init(player: Player, content: AnyView) {
        self.player = player
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // A plain hosting view, not an NSHostingController as the window's
        // content controller: that lets the window size itself to the
        // SwiftUI content through constraints, which looped ("more Update
        // Constraints in Window passes than there are views") and threw.
        // Here only `fitPanelToContent` sizes the panel.
        self.content = content
        hosting = PopoverHostingView(rootView: AnyView(EmptyView()))
        hosting.sizingOptions = [.intrinsicContentSize]
        panel = PopoverPanel()
        super.init()

        panel.contentView = hosting
        panel.delegate = self
        panel.onCancel = { [weak self] in
            guard let self else { return }
            if self.onEscape?() != true { self.closePopover() }
        }
        dismissal = PopoverDismissal(
            ignoresClick: { [weak self] point in self?.statusButtonContains(point) ?? false },
            onDismiss: { [weak self] in self?.dismissPopover() })
        hosting.onIntrinsicSizeChange = { [weak self] in
            guard let self, self.panel.isVisible else { return }
            self.fitPanelToContent()
        }

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleProportionallyDown
            button.setAccessibilityLabel(MenuBarLabel.accessibilityName)
        }

        trackAppearance()
    }

    // MARK: Appearance

    /// Applies `player.menuBarAppearance` now and again each time it changes.
    /// `Player` only writes it when the icon, tint or tooltip differ, so a
    /// seek tick never touches the button.
    private func trackAppearance() {
        let appearance = withObservationTracking {
            player.menuBarAppearance
        } onChange: { [weak self] in
            Task { @MainActor in self?.trackAppearance() }
        }
        apply(appearance)
    }

    /// What the button currently shows, so `apply` touches only the parts
    /// that changed: every property write redraws the button and is
    /// forwarded to MenuBarAgent (as anomalyco/hex and rune do: images made
    /// once, set only on a real change).
    private var applied: MenuBarLabel.Appearance?

    private func apply(_ appearance: MenuBarLabel.Appearance) {
        guard let button = statusItem.button else { return }
        let old = applied
        applied = appearance
        Self.configure(button, from: old, to: appearance)
        let titleChanged = old?.title != appearance.title || old?.showsIcon != appearance.showsIcon
        if titleChanged {
            let length = Self.length(for: appearance.title, imageWidth: Self.glyphSize.width,
                                     showsIcon: appearance.showsIcon)
            if statusItem.length != length { statusItem.length = length }
        }
        // An image, alpha or title change redraws the button and drops its
        // highlight; keep it while the popover is open. A title change also
        // moves the glyph, so re-hang the popover under it.
        if panel.isVisible {
            button.highlight(true)
            // The status bar moves the item on a later pass; anchor then.
            if titleChanged {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.panel.isVisible else { return }
                    self.fitPanelToContent()
                }
            }
        }
    }

    /// Brings `button` from `old` to `new`, touching only what changed:
    /// every property write redraws the button and is forwarded to
    /// MenuBarAgent.
    static func configure(_ button: NSButton, from old: MenuBarLabel.Appearance?,
                          to appearance: MenuBarLabel.Appearance) {
        if old?.icon != appearance.icon {
            button.image = Self.images[appearance.icon] ?? nil
        }
        // No `contentTintColor`: on macOS 27 MenuBarAgent draws a tinted
        // template image in plain black, invisible on a dark menu bar. The
        // glyph stays an untinted template (white or black with the bar) and
        // is dimmed through the button's alpha; the orange warning icons are
        // pre-colored, non-template images.
        if old?.color != appearance.color {
            button.alphaValue = NSColor(appearance.color).alphaComponent
        }
        if old?.tooltip != appearance.tooltip {
            button.toolTip = appearance.tooltip
        }
        // The experimental menu bar title: plain `title` (never a coloured
        // attributed one) so it follows the menu bar's light/dark text.
        if old?.title != appearance.title || old?.showsIcon != appearance.showsIcon {
            if let title = appearance.title {
                let font = button.font ?? NSFont.menuBarFont(ofSize: 0)
                // Fitted when the title changes only: a later change of the
                // menu bar text size shows from the next track. With the
                // icon hidden the image stays set, just not drawn.
                button.imagePosition = appearance.showsIcon ? .imageLeading : .noImage
                button.title = (appearance.showsIcon ? " " : "") + title.displayText(font: font)
                button.setAccessibilityValue(title.fullText)
            } else {
                // Title first: AppKit turns an image-only button with a
                // title to clear into "overlaps" when set the other way.
                button.title = ""
                button.imagePosition = .imageOnly
                button.setAccessibilityValue(nil)
            }
        }
    }

    /// The status item's length: as wide as its content, or with the
    /// "Fixed" width setting the glyph (unless hidden) plus the full title
    /// cap, so items to its left don't shift on each track.
    static func length(for title: MenuBarTitle?, imageWidth: CGFloat, showsIcon: Bool = true) -> CGFloat {
        guard let title, title.fixedWidth else { return NSStatusItem.variableLength }
        return showsIcon ? imageWidth + MenuBarTitle.fixedTextWidth + 12 : MenuBarTitle.fixedTextWidth + 8
    }

    static let glyphSize = NSSize(width: 22, height: 18)

    /// Built once; `apply` only swaps between them.
    private static let images: [MenuBarLabel.Appearance.Icon: NSImage?] = [
        .glyph: makeImage(for: .glyph),
        .awaitingPairing: makeImage(for: .awaitingPairing),
        .localNetworkBlocked: makeImage(for: .localNetworkBlocked),
    ]

    private static func makeImage(for icon: MenuBarLabel.Appearance.Icon) -> NSImage? {
        let image: NSImage?
        switch icon {
        case .glyph:
            image = NSImage(named: "CentipedeMenuBar")?.copy() as? NSImage
            image?.size = glyphSize
            image?.isTemplate = true
        case .awaitingPairing:
            image = orangeSymbol("music.note.badge.plus")
        case .localNetworkBlocked:
            image = orangeSymbol("lock.shield")
        }
        return image
    }

    private static func orangeSymbol(_ name: String) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [.systemOrange]))
        image?.isTemplate = false
        return image
    }

    // MARK: Popover

    @objc private func togglePopover(_ sender: Any?) {
        if panel.isVisible {
            closePopover()
        } else if Date().timeIntervalSince(lastResignClose) > 0.3 {
            showPopover()
        }
    }

    /// The global Ask shortcut: closes an open popover, else opens it in
    /// Ask mode (`willShow` runs before the view is built, so the field
    /// takes focus as it appears).
    func toggleFromHotkey() {
        if panel.isVisible {
            closePopover()
        } else {
            showPopover(fromHotkey: true)
        }
    }

    /// Opened by the Now Playing widget: like the shortcut, there's no click
    /// on the item to place it by, but it opens on the player, not in Ask.
    func showFromWidget() {
        guard !panel.isVisible else { return }
        showPopover(noClick: true)
    }

    /// Opened by the shortcut or the widget: anchor top right when the item
    /// can't be found (no pointer click to fall back on).
    private var openedFromHotkey = false

    private func showPopover(fromHotkey: Bool = false, noClick: Bool = false) {
        willShow?(fromHotkey)
        openedFromHotkey = fromHotkey || noClick
        #if CENTIPEDE_FIXTURES
        let focusOnOpen = fromHotkey || opensWithFieldFocus
        #else
        let focusOnOpen = fromHotkey
        #endif
        let focusField = Self.wantsFieldFocus(fromHotkey: focusOnOpen, canSubmit: askCanSubmit())
        hosting.rootView = content
        fitPanelToContent()
        // No `NSApp.activate()`: macOS refuses it from a status item click,
        // and a menu doesn't take focus from the frontmost app either. The
        // panel is non-activating, so it becomes key (Escape, text fields)
        // without the app becoming active.
        panel.makeKeyAndOrderFront(nil)
        // The shortcut wants the ask field focused: leave it.
        if !focusField { Self.clearInitialFocus(panel) }
        dismissal.start()
        // Like an open status menu. Set on the next turn: the click that
        // opened the popover unhighlights the button when its tracking ends.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.panel.isVisible else { return }
            self.statusItem.button?.highlight(true)
            Self.settleFocus(self.panel, focusField: focusField)
        }
    }

    /// The shortcut opened the popover and the ask can take a new one.
    static func wantsFieldFocus(fromHotkey: Bool, canSubmit: Bool) -> Bool {
        fromHotkey && canSubmit
    }

    /// A turn after the popover opens. Not wanted: SwiftUI may hand the ask
    /// field first responder once the new root has laid out; take it back.
    /// Wanted: SwiftUI focuses the field when the shortcut asks, but drops
    /// the request on some opens (the field had focus when the popover last
    /// closed), so focus it directly once the panel is key.
    static func settleFocus(_ window: NSWindow, focusField: Bool) {
        if !focusField {
            clearInitialFocus(window)
        } else if !(window.firstResponder is NSText) {
            focusTextField(window)
        }
    }

    /// Nothing in the popover has focus when it opens. SwiftUI tends to make
    /// the first text field (the ask field) first responder when its window
    /// becomes key, which would switch off Space/arrows/M on every open; the
    /// field gets focus only from a click, `/` or ⌘K.
    static func clearInitialFocus(_ window: NSWindow) {
        if window.firstResponder is NSText || window.firstResponder is NSTextField {
            window.makeFirstResponder(nil)
        }
    }

    /// Makes the window's first editable, enabled text field (the ask
    /// field) first responder. False when there is none (no field in this
    /// state). The ask field is never disabled; `wantsFieldFocus` decides
    /// whether the shortcut focuses it.
    @discardableResult
    static func focusTextField(_ window: NSWindow) -> Bool {
        func find(_ view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable, field.isEnabled, !field.isHidden { return field }
            for sub in view.subviews { if let found = find(sub) { return found } }
            return nil
        }
        guard let root = window.contentView, let field = find(root) else { return false }
        return window.makeFirstResponder(field)
    }

    func closePopover() {
        dismissal.stop()
        panel.orderOut(nil)
        hosting.rootView = AnyView(EmptyView())
        statusItem.button?.highlight(false)
    }

    /// Closes on a click elsewhere, a Space change or the app resigning
    /// active. The click may be the one on the status item that would
    /// otherwise reopen it, hence the same guard as resigning key.
    private func dismissPopover() {
        guard panel.isVisible else { return }
        lastResignClose = Date()
        closePopover()
    }

    /// Whether `point` (screen coordinates) is on the status button, whose
    /// own action toggles the popover. False when AppKit reports no usable
    /// frame.
    private func statusButtonContains(_ point: NSPoint) -> Bool {
        guard let button = statusItem.button, let window = button.window else { return false }
        let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
        return rect.width > 0 && rect.contains(point)
    }

    func windowDidResignKey(_ notification: Notification) {
        guard panel.isVisible else { return }
        lastResignClose = Date()
        closePopover()
    }

    /// Sizes the panel to the SwiftUI content and hangs it under the status
    /// item, its top edge fixed so a height change grows it downwards.
    private func fitPanelToContent() {
        let size = hosting.fittingSize
        guard size.width >= 1, size.height >= 1 else { return }

        let anchor = statusItemFrame()
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: anchor.midX, y: anchor.midY)) }
            ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        let top = min(anchor.minY, visible.maxY) - 1
        // Centred under the glyph, which a title moves off the item's centre.
        var x = glyphMidX() ?? anchor.midX
        x -= size.width / 2
        if visible.width > 0 {
            x = max(visible.minX + 4, min(x, visible.maxX - size.width - 4))
        }
        let frame = NSRect(x: x, y: top - size.height, width: size.width, height: size.height).integral
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    /// Where the button draws the glyph, in its own coordinates.
    static func glyphRect(in button: NSButton) -> NSRect {
        button.cell?.imageRect(forBounds: button.bounds) ?? button.bounds
    }

    /// The glyph's centre on screen, when AppKit reports a usable frame and
    /// the glyph shows (else the popover centres under the whole item).
    private func glyphMidX() -> CGFloat? {
        guard applied?.showsIcon != false else { return nil }
        guard let button = statusItem.button, let window = button.window else { return nil }
        let rect = window.convertToScreen(button.convert(Self.glyphRect(in: button), to: nil))
        guard rect.width > 0, NSScreen.screens.contains(where: { $0.frame.intersects(rect) }) else { return nil }
        return rect.midX
    }

    /// The status button's frame on screen. Falls back to the pointer (the
    /// user just clicked the item) when AppKit reports no usable frame.
    private func statusItemFrame() -> NSRect {
        if let button = statusItem.button, let window = button.window {
            let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
            if rect.width > 0, NSScreen.screens.contains(where: { $0.frame.intersects(rect) }) {
                return rect
            }
        }
        let mouse = NSEvent.mouseLocation
        if openedFromHotkey, let visible = NSScreen.main?.visibleFrame {
            // No click to place it by (hidden menu bar, full-screen Space):
            // top right of the screen the user is working on.
            return NSRect(x: visible.maxX - 60, y: visible.maxY, width: 22, height: 24)
        }
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let top = screen?.frame.maxY ?? mouse.y
        return NSRect(x: mouse.x - 11, y: top - 24, width: 22, height: 24)
    }
}

/// Reports SwiftUI content size changes (a state change while the popover is
/// open) so the panel can be resized, on the next run-loop turn: resizing
/// inside the layout pass that reported the change would re-enter it.
final class PopoverHostingView: NSHostingView<AnyView> {
    var onIntrinsicSizeChange: (@MainActor () -> Void)?
    private var resizeScheduled = false

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        guard !resizeScheduled else { return }
        resizeScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.resizeScheduled = false
            self.onIntrinsicSizeChange?()
        }
    }
}

/// Borderless, transparent panel for the popover. `PopoverShell` draws the
/// material background and rounded corners itself.
final class PopoverPanel: NSPanel {
    init() {
        // Non-activating: becomes key without activating the app, which
        // macOS refuses from a status item click (see `PopoverDismissal`).
        super.init(contentRect: .zero, styleMask: [.borderless, .fullSizeContentView, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .statusBar
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
        // UI tests find the popover as a dialog, as they did MenuBarExtra's.
        setAccessibilitySubrole(.dialog)
    }

    override var canBecomeKey: Bool { true }

    /// Escape closes it, like a menu (via `windowDidResignKey`-style
    /// cleanup in the controller, which owns the content).
    var onCancel: (() -> Void)?

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}
