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
    func stop() async {}
    func isSignedIn() async -> Bool { true }
}

/// The field editor never became first responder (already reported).
private struct FocusPreconditionFailed: Error {}

/// Never key, so the tests don't depend on which window (or app) holds key
/// status, which differs between a local run, the full suite and a CI
/// runner. SwiftUI still tracks focus in it, and the original bug shows in
/// it as in the key popover.
private final class NeverKeyWindow: NSWindow {
    override var canBecomeKey: Bool { false }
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
            planShownAt: ask.planShownAt,
            planArmed: ask.planArmed,
            onSubmit: { ask.submit(zone: "office") },
            onConfirm: { ask.confirm($0) },
            onReturn: { ask.confirmViaReturn() },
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

    /// Runs the main run loop until `condition` holds (up to 10 s: CI
    /// runners can be slow), never a fixed time.
    @discardableResult
    private func spin(until what: String, file: StaticString = #filePath, line: UInt = #line,
                      _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if condition() { return true }
            spin(0.02)
        }
        XCTFail("timed out waiting for \(what)", file: file, line: line)
        return false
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

    /// Makes the field's editor first responder and waits until it is, and
    /// until SwiftUI's focus (and so `AskModel.fieldFocused`) has caught up.
    private func focus(_ field: NSTextField, _ ask: AskModel) throws {
        let window = try XCTUnwrap(field.window)
        XCTAssertTrue(window.makeFirstResponder(field), "the ask field refused first responder")
        // SwiftUI's focus (and so `AskModel.fieldFocused`) catches up a turn
        // or more later; Return before then never hit the original bug.
        guard spin(until: "the field editor to be first responder and focused",
                   { isEditing(field) && ask.fieldFocused }) else {
            throw FocusPreconditionFailed()
        }
    }

    /// Return through the field editor, as a key press does.
    private func pressReturn(in field: NSTextField) throws {
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView, "precondition: field isn't being edited")
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    }

    /// Hosts the field, focuses it and types `text` through the field editor.
    private func host(_ ask: AskModel, typing text: String) throws -> NSTextField {
        let hosting = NSHostingView(rootView: HostedAskMode(ask: ask))
        // Off screen: nothing flashes on the user's display.
        let frame = NSRect(x: -10000, y: -10000, width: 340, height: 400)
        let window = NeverKeyWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = hosting
        window.orderFront(nil)
        self.window = window
        var found: NSTextField?
        spin(until: "the ask field to lay out") { found = Self.textField(in: hosting); return found != nil }
        let field = try XCTUnwrap(found, "no ask field")
        try focus(field, ask)
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView, "precondition: field isn't being edited")
        editor.insertText(text, replacementRange: editor.selectedRange())
        spin(until: "the draft to take the typing") { ask.draft == text }
        // Let SwiftUI render the typed text, as a person's pause before
        // Return does. Without it the original bug (centipede-5io) never
        // shows: Return in the same turn as the typing cleared the field.
        spin(0.3)
        XCTAssertEqual(ask.draft, text)
        return field
    }

    private static func isRunning(_ ask: AskModel) -> Bool { if case .running = ask.phase { true } else { false } }
    private static func isAnswered(_ ask: AskModel) -> Bool { if case .answered = ask.phase { true } else { false } }

    /// Return sends the ask; the field is empty while it runs and after the reply.
    func test_returnClearsTheFieldWhileRunningAndAfterTheReply() throws {
        let service = HeldAskServing()
        let ask = AskModel(service: service)
        ask.signedIn = true
        let field = try host(ask, typing: "some mariah carey")

        try pressReturn(in: field)
        spin(until: "the ask to be sent") { !service.asks.isEmpty }
        XCTAssertTrue(Self.isRunning(ask), "phase after Return: \(ask.phase)")
        XCTAssertEqual(service.asks, ["some mariah carey"])
        XCTAssertEqual(ask.draft, "", "draft while running")
        // The original bug: the field kept showing the sent text.
        spin(until: "the field to clear while running") { field.stringValue.isEmpty }
        XCTAssertEqual(field.stringValue, "", "field while running")
        XCTAssertEqual(field.currentEditor()?.string ?? "", "", "field editor while running")
        // Gives up focus, so Space/arrows/M work again while the ask runs.
        spin(until: "the field to give up focus") { !isEditing(field) && !ask.fieldFocused }
        XCTAssertFalse(isEditing(field), "field still first responder after Return")
        XCTAssertFalse(ask.fieldFocused, "model still thinks the field is focused")

        service.release()
        spin(until: "the answer") { Self.isAnswered(ask) }
        spin(0.2)  // let the view update for the answer
        XCTAssertEqual(ask.draft, "", "draft after the reply")
        XCTAssertEqual(field.stringValue, "", "field after the reply")
    }

    /// The answer gives the field its focus back in Ask mode, so the next
    /// ask is typed straight away (centipede-8ef); model and view agree.
    func test_answerRefocusesTheField() throws {
        let service = HeldAskServing()
        let ask = AskModel(service: service)
        ask.signedIn = true
        ask.enterAskMode()
        let field = try host(ask, typing: "some mariah carey")
        try pressReturn(in: field)
        spin(until: "the ask to be sent") { !service.asks.isEmpty }
        spin(until: "the field to give up focus") { !isEditing(field) && !ask.fieldFocused }

        service.release()
        spin(until: "the answer") { Self.isAnswered(ask) }
        spin(until: "focus back on the field") { isEditing(field) && ask.fieldFocused }
        XCTAssertFalse(ask.focusPending)
    }

    /// The run ends while the field already has focus (typed while it ran,
    /// or the loss not yet reported): the focus asked for settles at once,
    /// so it never keeps the popover keys off once the field loses it.
    func test_endingWhileTheFieldHasFocusSettles() throws {
        let service = HeldAskServing()
        let ask = AskModel(service: service)
        ask.signedIn = true
        ask.enterAskMode()
        let field = try host(ask, typing: "x")
        let exchange = AskExchange(text: "q", trail: AskTrail(), reply: nil)
        ask.phase = .running(exchange)
        ask.phase = .failed(AskWording.busy, exchange: exchange)
        spin(until: "the pending focus to settle") { !ask.focusPending }
        XCTAssertTrue(isEditing(field))
        XCTAssertTrue(ask.fieldFocused)
    }

    /// Typed while the ask runs: the reply leaves it, and Return sends nothing yet.
    func test_textTypedWhileRunningSurvivesTheReply() throws {
        let service = HeldAskServing()
        let ask = AskModel(service: service)
        ask.signedIn = true
        let field = try host(ask, typing: "some mariah carey")
        try pressReturn(in: field)
        spin(until: "the ask to be sent") { !service.asks.isEmpty }
        spin(until: "the field to give up focus") { !isEditing(field) && !ask.fieldFocused }

        try focus(field, ask)
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView, "precondition: field isn't being edited")
        editor.insertText("now some whitney", replacementRange: editor.selectedRange())
        spin(until: "the draft to take the typing") { ask.draft == "now some whitney" }
        try pressReturn(in: field)
        spin(0.3)  // nothing should be sent: give a wrong send time to show
        XCTAssertEqual(service.asks, ["some mariah carey"])
        XCTAssertTrue(isEditing(field), "a Return that sends nothing keeps focus")

        service.release()
        spin(until: "the answer") { Self.isAnswered(ask) }
        spin(0.2)  // let the view update for the answer
        XCTAssertEqual(ask.draft, "now some whitney")
        XCTAssertEqual(field.currentEditor()?.string ?? field.stringValue, "now some whitney")
    }

    /// A plan that arrives while the user types hides the field
    /// (centipede-kh3): the typing stays in the draft and is back in the
    /// field once the plan resolves; the popover keys work meanwhile.
    func test_planHidesTheFieldAndKeepsTheDraft() throws {
        let service = HeldAskServing()
        let ask = AskModel(service: service)
        ask.signedIn = true
        let exchange = AskExchange(text: "some mariah carey", trail: AskTrail(), reply: nil)
        ask.phase = .running(exchange)
        ask.enterAskMode()
        let field = try host(ask, typing: "actually")
        let hosting = try XCTUnwrap(field.window?.contentView)

        let plan = AskResult(status: .needsConfirmation,
                             pending: AskPending(id: "p", lines: ["Play “Emotions” now"], canQueue: true,
                                                 expiresInSec: 120))
        ask.phase = .pending(plan, exchange)
        spin(until: "the field to go") { Self.textField(in: hosting) == nil }
        XCTAssertEqual(service.asks, [])
        XCTAssertEqual(ask.draft, "actually")
        XCTAssertFalse(ask.fieldFocused)
        XCTAssertTrue(PopoverKeys.enabled(fieldFocused: ask.fieldFocused, focusPending: ask.focusPending))

        ask.phase = .ready
        var back: NSTextField?
        spin(until: "the field to come back") { back = Self.textField(in: hosting); return back != nil }
        XCTAssertEqual(back?.stringValue, "actually")
        XCTAssertEqual(ask.draft, "actually")
        // It had focus when the plan came, so it gets it back; the view's
        // focus and the model's agree, so `/` and the bare keys aren't swallowed.
        let field2 = try XCTUnwrap(back)
        spin(until: "focus back on the field") { isEditing(field2) && ask.fieldFocused }
        XCTAssertEqual(isEditing(field2), ask.fieldFocused)
        XCTAssertFalse(ask.focusPending)
    }
}
