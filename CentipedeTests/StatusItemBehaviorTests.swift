import XCTest
import AppKit
import SwiftUI
import RoonKit
import CentipedeAsk
import CentipedeHub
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
        XCTAssertEqual(button.title, "", "no menu bar title unless the setting is on")
        XCTAssertTrue(button.subviews.allSatisfy { !($0 is NSHostingView<AnyView>) })
    }

    // MARK: Menu bar title (experimental)

    private func playing(_ title: String, _ artist: String) throws -> Player.State {
        let json = """
        {"zone_id": "office", "display_name": "Office", "state": "playing",
         "now_playing": {"two_line": {"line1": "\(title)", "line2": "\(artist)"}},
         "is_seek_allowed": true, "is_pause_allowed": true, "is_play_allowed": true,
         "is_previous_allowed": true, "is_next_allowed": true, "outputs": []}
        """
        return .playing(try RoonJSON.decoder.decode(Zone.self, from: Data(json.utf8)))
    }

    func test_configure_setsAndClearsTitle() throws {
        let button = NSButton()
        button.setAccessibilityLabel(MenuBarLabel.accessibilityName)
        let options = MenuBarTitleOptions(content: .titleAndArtist, width: .fit)
        let titled = MenuBarLabel.Appearance(state: try playing("Roygbiv", "Boards of Canada"), title: options)
        StatusItemController.configure(button, from: nil, to: titled)
        XCTAssertEqual(button.imagePosition, .imageLeading)
        XCTAssertTrue(button.title.hasPrefix(" Roygbiv"), button.title)
        XCTAssertEqual(button.accessibilityValue() as? String, "Roygbiv — Boards of Canada")
        XCTAssertEqual(button.accessibilityLabel(), MenuBarLabel.accessibilityName)

        let plain = MenuBarLabel.Appearance(state: .away)
        StatusItemController.configure(button, from: titled, to: plain)
        XCTAssertEqual(button.imagePosition, .imageOnly)
        XCTAssertEqual(button.title, "")
        XCTAssertNil(button.accessibilityValue())
        XCTAssertEqual(button.accessibilityLabel(), MenuBarLabel.accessibilityName)
    }

    func test_length_fitAndFixed() throws {
        XCTAssertEqual(StatusItemController.length(for: nil, imageWidth: 22), NSStatusItem.variableLength)
        let state = try playing("Xtal", "AFX")
        let fit = MenuBarLabel.Appearance(state: state, title: .init(content: .titleAndArtist, width: .fit))
        XCTAssertEqual(StatusItemController.length(for: fit.title, imageWidth: 22), NSStatusItem.variableLength)
        let fixed = MenuBarLabel.Appearance(state: state, title: .init(content: .titleAndArtist, width: .fixed))
        XCTAssertEqual(StatusItemController.length(for: fixed.title, imageWidth: 22),
                       22 + MenuBarTitle.fixedTextWidth + 12)
    }

    /// "Hide the icon": text only while the title shows, and the icon back
    /// (image-only) as soon as it doesn't.
    func test_configure_hiddenIcon() throws {
        let button = NSButton()
        let textOnly = MenuBarTitleOptions(content: .titleAndArtist, width: .fixed, hideIcon: true)
        let titled = MenuBarLabel.Appearance(state: try playing("Roygbiv", "Boards of Canada"), title: textOnly)
        StatusItemController.configure(button, from: nil, to: titled)
        XCTAssertEqual(button.imagePosition, .noImage)
        XCTAssertNotNil(button.image, "kept, just not drawn")
        XCTAssertTrue(button.title.hasPrefix("Roygbiv"), "no leading space without the icon: \(button.title)")
        XCTAssertEqual(StatusItemController.length(for: titled.title, imageWidth: 22, showsIcon: false),
                       MenuBarTitle.fixedTextWidth + 8)

        let plain = MenuBarLabel.Appearance(state: .away, title: textOnly)
        StatusItemController.configure(button, from: titled, to: plain)
        XCTAssertEqual(button.imagePosition, .imageOnly)
        XCTAssertEqual(button.title, "")

        // Turning the setting off with the same track shows the icon again.
        let withIcon = MenuBarLabel.Appearance(state: try playing("Roygbiv", "Boards of Canada"),
                                               title: .init(content: .titleAndArtist, width: .fixed))
        StatusItemController.configure(button, from: titled, to: withIcon)
        XCTAssertEqual(button.imagePosition, .imageLeading)
        XCTAssertTrue(button.title.hasPrefix(" Roygbiv"), button.title)
    }

    /// The popover hangs under the glyph, wherever the title puts it.
    func test_glyphRect_followsTheTitle() throws {
        let button = NSButton(frame: .zero)
        button.isBordered = false
        let plain = MenuBarLabel.Appearance(state: .away)
        StatusItemController.configure(button, from: nil, to: plain)
        button.sizeToFit()
        XCTAssertEqual(StatusItemController.glyphRect(in: button).midX, button.bounds.midX, accuracy: 1)

        let titled = MenuBarLabel.Appearance(state: try playing("Roygbiv", "Boards of Canada"),
                                             title: .init(content: .titleAndArtist, width: .fit))
        StatusItemController.configure(button, from: plain, to: titled)
        button.sizeToFit()
        let glyph = StatusItemController.glyphRect(in: button)
        XCTAssertLessThan(glyph.midX, button.bounds.midX - 30, "glyph at the leading edge")
        XCTAssertEqual(glyph.width, StatusItemController.glyphSize.width, accuracy: 1)
    }
}

/// Opening the popover must not leave a text field (the ask field) first
/// responder, or Space/arrows/M stop working.
@MainActor
final class PopoverInitialFocusTests: XCTestCase {
    func test_clearInitialFocusDropsATextField() {
        let panel = PopoverPanel()
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 22))
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 50))
        content.addSubview(field)
        panel.contentView = content
        XCTAssertTrue(panel.makeFirstResponder(field))
        XCTAssertTrue(panel.firstResponder is NSText || panel.firstResponder is NSTextField)

        StatusItemController.clearInitialFocus(panel)
        XCTAssertFalse(panel.firstResponder is NSText)
        XCTAssertFalse(panel.firstResponder is NSTextField)
    }

    func test_focusTextFieldFocusesTheField() {
        let panel = PopoverPanel()
        let button = NSButton(frame: NSRect(x: 0, y: 30, width: 80, height: 22))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 22))
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 60))
        content.addSubview(button)
        content.addSubview(field)
        panel.contentView = content
        XCTAssertTrue(StatusItemController.focusTextField(panel))
        XCTAssertTrue((panel.firstResponder as? NSText)?.delegate === field)
    }

    func test_focusTextFieldWithNoFieldDoesNothing() {
        let panel = PopoverPanel()
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 60))
        content.addSubview(NSButton(frame: NSRect(x: 0, y: 0, width: 80, height: 22)))
        panel.contentView = content
        XCTAssertFalse(StatusItemController.focusTextField(panel))
    }

    private func panelWithField() -> (PopoverPanel, NSTextField) {
        let panel = PopoverPanel()
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 22))
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 50))
        content.addSubview(field)
        panel.contentView = content
        return (panel, field)
    }

    /// The shortcut opened the popover and the ask can take a new one: the
    /// field gets focus even when SwiftUI dropped the request.
    func test_settleFocusFocusesTheFieldWhenWanted() {
        let (panel, field) = panelWithField()
        StatusItemController.settleFocus(panel, focusField: true)
        XCTAssertTrue((panel.firstResponder as? NSText)?.delegate === field)
    }

    /// An ask running or a plan waiting (the field stays enabled, centipede-5io):
    /// the shortcut's open leaves the field alone and drops any focus SwiftUI
    /// gave it, so Space/arrows/M work.
    func test_settleFocusLeavesTheFieldWhenNotWanted() {
        let (panel, field) = panelWithField()
        StatusItemController.settleFocus(panel, focusField: false)
        XCTAssertFalse(panel.firstResponder is NSText)

        XCTAssertTrue(panel.makeFirstResponder(field))
        StatusItemController.settleFocus(panel, focusField: false)
        XCTAssertFalse(panel.firstResponder is NSText)
        XCTAssertFalse(panel.firstResponder is NSTextField)
    }

    /// Only the shortcut, and only while the ask can take a new one, focuses the field.
    func test_shortcutFocusesTheFieldOnlyWhenTheAskCanSubmit() {
        XCTAssertTrue(StatusItemController.wantsFieldFocus(fromHotkey: true, canSubmit: true))
        XCTAssertFalse(StatusItemController.wantsFieldFocus(fromHotkey: true, canSubmit: false))
        XCTAssertFalse(StatusItemController.wantsFieldFocus(fromHotkey: false, canSubmit: true))
        let ask = AskModel(service: nil)
        for phase: AskModel.Phase in [.running(AskExchange(text: "x", trail: AskTrail(), reply: nil)),
                                      .pending(AskResult(status: .needsConfirmation),
                                               AskExchange(text: "x", trail: AskTrail(), reply: nil))] {
            ask.phase = phase
            XCTAssertFalse(StatusItemController.wantsFieldFocus(fromHotkey: true, canSubmit: ask.phase.canSubmit))
        }
    }

    func test_clearInitialFocusKeepsOtherResponders() {
        let panel = PopoverPanel()
        let button = NSButton(frame: NSRect(x: 0, y: 0, width: 80, height: 22))
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 50))
        content.addSubview(button)
        panel.contentView = content
        _ = panel.makeFirstResponder(button)
        let before = panel.firstResponder
        StatusItemController.clearInitialFocus(panel)
        XCTAssertTrue(panel.firstResponder === before)
    }
}
