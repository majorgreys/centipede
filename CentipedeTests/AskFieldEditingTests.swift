import XCTest
import SwiftUI
import AppKit
@testable import CentipedeUITestHost  // fixture host (same Centipede/ sources); see project.yml
import CentipedeAsk
import CentipedeHub
import RoonKit

/// Holds every ask until `release()`; publishes nothing.
private final class HeldAskServing: AskServing, @unchecked Sendable {
    private let lock = NSLock()
    private var _asks: [String] = []
    private var gate: CheckedContinuation<Void, Never>?
    private var released = false
    private let stream = AsyncStream<AskActivity>.makeStream()
    var result = AskResult(status: .done, message: "Playing.")

    var asks: [String] { lock.withLock { _asks } }

    func release() {
        let g = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            released = true
            defer { gate = nil }
            return gate
        }
        g?.resume()
    }

    func ask(_ r: AskRequest) async throws -> AskResult {
        lock.withLock { _asks.append(r.text) }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let go = lock.withLock { () -> Bool in
                if released { return true }
                gate = c
                return false
            }
            if go { c.resume() }
        }
        return result
    }
    func confirm(_ r: AskConfirmRequest) async throws -> AskResult { AskResult(status: .done) }
    func activity() -> AsyncStream<AskActivity> { stream.stream }
    func isSignedIn() async -> Bool { true }
}

/// The Ask field bound to a real `AskModel`, as `DropdownView` builds it.
private struct HostedAskMode: View {
    let ask: AskModel

    var body: some View {
        AskModeView(
            strip: NowPlayingStrip(zone: AskFieldEditingTests.zone, artwork: nil, onTogglePlay: {}),
            phase: ask.phase,
            draft: Binding(get: { ask.draft }, set: { ask.draft = $0 }),
            confirming: ask.confirming,
            focusPending: ask.focusPending,
            confirmNote: ask.confirmNote,
            onSubmit: { ask.submit(zone: "office") },
            onConfirm: { ask.confirm($0) },
            onDone: { ask.dismiss() },
            onFocusChange: { ask.fieldFocused = $0 },
            footer: PopoverFooter(zoneName: "Office")
        )
    }
}

/// The field in a real window with the AppKit field editor: what the
/// popover does when Return sends an ask (centipede-5io).
@MainActor
final class AskFieldEditingTests: XCTestCase {
    static let zone: Zone = {
        let json = """
        {"zone_id": "office", "display_name": "Office", "state": "playing",
         "now_playing": {"three_line": {"line1": "Roygbiv", "line2": "Boards of Canada", "line3": "Music"},
                         "length": 151, "seek_position": 62},
         "is_seek_allowed": true, "is_pause_allowed": true, "is_play_allowed": true,
         "is_previous_allowed": true, "is_next_allowed": true, "outputs": []}
        """
        return try! RoonJSON.decoder.decode(Zone.self, from: Data(json.utf8))  // swiftlint:disable:this force_try
    }()

    private var window: NSWindow?

    override func tearDown() async throws {
        window?.orderOut(nil)
        window = nil
    }

    private func spin(_ seconds: TimeInterval = 0.2) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func spin(until what: String, _ condition: () -> Bool) {
        for _ in 0..<200 {
            if condition() { return }
            spin(0.02)
        }
        XCTFail("timed out waiting for \(what)")
    }

    private static func textField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable { return field }
        for sub in view.subviews {
            if let found = textField(in: sub) { return found }
        }
        return nil
    }

    private func isEditing(_ field: NSTextField) -> Bool {
        (field.window?.firstResponder as? NSText)?.delegate === field
    }

    private func focus(_ field: NSTextField) {
        XCTAssertTrue(field.window?.makeFirstResponder(field) ?? false)
        spin()
    }

    /// Hosts the field, focuses it and types `text` through the field editor.
    private func host(_ ask: AskModel, typing text: String) throws -> NSTextField {
        let hosting = NSHostingView(rootView: HostedAskMode(ask: ask))
        // Off screen: nothing flashes on the user's display.
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 340, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        self.window = window
        spin()
        let field = try XCTUnwrap(Self.textField(in: hosting), "no ask field")
        focus(field)
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView, "field isn't being edited")
        editor.insertText(text, replacementRange: editor.selectedRange())
        spin()
        XCTAssertEqual(ask.draft, text)
        return field
    }

    /// Return sends the ask; the field is empty while it runs and after the reply.
    func test_returnClearsTheFieldWhileRunningAndAfterTheReply() throws {
        let service = HeldAskServing()
        let ask = AskModel(service: service)
        ask.signedIn = true
        let field = try host(ask, typing: "some mariah carey")
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)

        editor.insertNewline(nil)
        spin(until: "the ask to run") { if case .running = ask.phase { true } else { false } }
        spin()
        XCTAssertEqual(service.asks, ["some mariah carey"])
        XCTAssertEqual(ask.draft, "", "draft while running")
        XCTAssertEqual(field.stringValue, "", "field while running")
        XCTAssertEqual(field.currentEditor()?.string ?? "", "", "field editor while running")
        // Gives up focus, so Space/arrows/M work again while the ask runs.
        XCTAssertFalse(isEditing(field), "field still focused after Return")
        XCTAssertFalse(ask.fieldFocused)

        service.release()
        spin(until: "the answer") { if case .answered = ask.phase { true } else { false } }
        spin()
        XCTAssertEqual(ask.draft, "", "draft after the reply")
        XCTAssertEqual(field.stringValue, "", "field after the reply")
    }

    /// Typed while the ask runs: the reply leaves it, and Return sends nothing yet.
    func test_textTypedWhileRunningSurvivesTheReply() throws {
        let service = HeldAskServing()
        let ask = AskModel(service: service)
        ask.signedIn = true
        let field = try host(ask, typing: "some mariah carey")
        try XCTUnwrap(field.currentEditor() as? NSTextView).insertNewline(nil)
        spin(until: "the ask to run") { if case .running = ask.phase { true } else { false } }
        spin()

        focus(field)
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.insertText("now some whitney", replacementRange: editor.selectedRange())
        spin()
        editor.insertNewline(nil)
        spin()
        XCTAssertEqual(service.asks, ["some mariah carey"])
        XCTAssertTrue(isEditing(field), "a Return that sends nothing keeps focus")

        service.release()
        spin(until: "the answer") { if case .answered = ask.phase { true } else { false } }
        spin()
        XCTAssertEqual(ask.draft, "now some whitney")
        XCTAssertEqual(field.currentEditor()?.string ?? field.stringValue, "now some whitney")
    }

    /// While a plan waits, the field takes typing but Return sends nothing
    /// and keeps the text; the plan stays.
    func test_returnDuringAPendingPlanSendsNothing() throws {
        let service = HeldAskServing()
        let ask = AskModel(service: service)
        ask.signedIn = true
        let plan = AskResult(status: .needsConfirmation,
                             pending: AskPending(id: "p", lines: ["Play “Emotions” now"], canQueue: true,
                                                 expiresInSec: 120))
        let exchange = AskExchange(text: "some mariah carey", trail: AskTrail(), reply: nil)
        ask.phase = .pending(plan, exchange)
        let field = try host(ask, typing: "actually")
        XCTAssertTrue(field.isEnabled)

        try XCTUnwrap(field.currentEditor() as? NSTextView).insertNewline(nil)
        spin()
        XCTAssertEqual(service.asks, [])
        XCTAssertEqual(ask.draft, "actually")
        XCTAssertEqual(field.stringValue, "actually")
        XCTAssertEqual(ask.phase, .pending(plan, exchange))
    }
}
