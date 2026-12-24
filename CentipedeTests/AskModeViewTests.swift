import XCTest
import SwiftUI
import ViewInspector
@testable import CentipedeUITestHost  // fixture host (same Centipede/ sources); see project.yml
import CentipedeAsk
import CentipedeHub
import RoonKit

/// Answers every ask `not_signed_in` without publishing (an expired session).
private final class ExpiredSessionServing: AskServing, @unchecked Sendable {
    private let stream = AsyncStream<AskActivity>.makeStream()
    func ask(_ r: AskRequest) async throws -> AskResult { .failed(.notSignedIn) }
    func confirm(_ r: AskConfirmRequest) async throws -> AskResult { .failed(.notSignedIn) }
    func activity() -> AsyncStream<AskActivity> { stream.stream }
    func stop() async {}
    func isSignedIn() async -> Bool { false }
}

@MainActor
final class AskModeViewTests: XCTestCase {
    // MARK: Helpers

    private static func zone(playing: Bool) -> Zone {
        let nowPlaying = playing ? """
          "now_playing": {
            "three_line": {"line1": "Roygbiv", "line2": "Boards of Canada", "line3": "Music Has the Right to Children"},
            "length": 151, "seek_position": 62
          },
        """ : ""
        let json = """
        {
          "zone_id": "office", "display_name": "Office", "state": "\(playing ? "playing" : "stopped")",
          \(nowPlaying)
          "is_seek_allowed": true, "is_pause_allowed": true, "is_play_allowed": true,
          "is_previous_allowed": true, "is_next_allowed": true, "outputs": []
        }
        """
        return try! RoonJSON.decoder.decode(Zone.self, from: Data(json.utf8))  // swiftlint:disable:this force_try
    }

    private func mode(_ phase: AskModel.Phase, confirming: Bool = false, confirmNote: String? = nil,
                      planShownAt: Date? = nil,
                      onConfirm: @escaping (AskChoice) -> Void = { _ in },
                      onExample: @escaping (String) -> Bool = { _ in false },
                      onOpenSettings: @escaping () -> Void = {},
                      onStop: @escaping () -> Void = {}) -> AskModeView {
        AskModeView(
            strip: NowPlayingStrip(zone: Self.zone(playing: true), artwork: nil, onTogglePlay: {}),
            phase: phase, draft: .constant(""), confirming: confirming, confirmNote: confirmNote,
            planShownAt: planShownAt,
            onConfirm: onConfirm, onExample: onExample, onOpenSettings: onOpenSettings, onStop: onStop,
            footer: PopoverFooter(zoneName: "Office")
        )
    }

    private func pending(lines: [String], canQueue: Bool, hasPlay: Bool) -> AskModel.Phase {
        .pending(AskResult(status: .needsConfirmation,
                           pending: AskPending(id: "p", lines: lines, canQueue: canQueue, expiresInSec: 120,
                                               hasPlay: hasPlay)), Self.ex)
    }

    private static let ex = AskExchange(text: "x", trail: AskTrail(), reply: nil)

    /// A held plan as the service builds it (the `askPending` fixture's
    /// shape): "A Love Supreme" plays now, "Crescent" goes to the end of the queue.
    private func realPending() -> AskModel.Phase {
        let picks = [AskPick(kind: .album, title: "A Love Supreme", artist: "John Coltrane", action: .playNow),
                     AskPick(kind: .album, title: "Crescent", artist: "John Coltrane", action: .addToQueue)]
        return .pending(AskResult(status: .needsConfirmation, pending: AskPending(
            id: "p", lines: picks.enumerated().map { i, p in AskActionLine.line(p, replacing: i == 0) },
            canQueue: true, expiresInSec: 120, hasPlay: true,
            parts: picks.enumerated().map { i, p in AskActionLine.parts(p, replacing: i == 0) })), Self.ex)
    }

    private static func searchedTrail() -> AskTrail {
        var trail = AskTrail()
        trail.toolStarted("search")
        trail.toolEnded("search")
        return trail
    }

    private func dropdown(signedIn: Bool) -> (DropdownView, AskModel) {
        let player = Player()
        player.state = .playing(Self.zone(playing: true))
        let prefs = Preferences(store: UserDefaults(suiteName: "ask-mode-\(UUID().uuidString)")!)
        let ask = AskModel(service: nil)
        ask.signedIn = signedIn
        let view = DropdownView(
            player: player, prefs: prefs,
            onTransport: { _, _ in }, onVolumeChange: { _, _ in }, onMuteToggle: { _, _ in },
            onPickZone: { _ in }, onCancel: {}, onResetPairing: {}, onJump: { _, _ in },
            ask: ask
        )
        return (view, ask)
    }

    // MARK: The pill

    func test_pillHiddenWhenSignedOut() throws {
        let (view, _) = dropdown(signedIn: false)
        XCTAssertThrowsError(try view.inspect().find(viewWithAccessibilityIdentifier: "ask.pill"))
    }

    func test_pillShownWhenSignedIn() throws {
        let (view, _) = dropdown(signedIn: true)
        XCTAssertNoThrow(try view.inspect().find(viewWithAccessibilityIdentifier: "ask.pill"))
    }

    func test_pillTogglesAskMode() throws {
        let (view, ask) = dropdown(signedIn: true)
        XCTAssertNoThrow(try view.inspect().find(viewWithAccessibilityIdentifier: "transport.playPause"))
        XCTAssertThrowsError(try view.inspect().find(viewWithAccessibilityIdentifier: "ask.mode"))
        try view.inspect().find(viewWithAccessibilityIdentifier: "ask.pill").button().tap()
        XCTAssertTrue(ask.inAskMode)
        let inAsk = try view.inspect()
        XCTAssertEqual(try inAsk.find(viewWithAccessibilityIdentifier: "ask.pill").help().string(), "Back to player")
        XCTAssertNoThrow(try inAsk.find(viewWithAccessibilityIdentifier: "ask.mode"))
        XCTAssertThrowsError(try inAsk.find(viewWithAccessibilityIdentifier: "transport.playPause"), "the player hides")
        XCTAssertThrowsError(try inAsk.find(viewWithAccessibilityIdentifier: "trackList.title"), "the list hides")
    }

    /// The pill's help says what a click does: Ask, or back to the player
    /// (not "Esc": Escape stops or cancels first). Its idle label is
    /// `.primary` at 0.7, readable on the tint.
    func test_pillHelpAndIdleLabel() throws {
        XCTAssertEqual(AskPillButton.help(lit: false), "Ask (⌘K)")
        XCTAssertEqual(AskPillButton.help(lit: true), "Back to player")
        let idle = try AskPillButton(pill: AskPill(lit: false, pulsing: false, action: {})).inspect()
        XCTAssertEqual(try idle.find(viewWithAccessibilityIdentifier: "ask.pill").help().string(), "Ask (⌘K)")
        XCTAssertEqual(AskPillButton.idleLabel, Color.primary.opacity(0.7))
    }

    // MARK: Ask mode screens

    /// One prompt (centipede-e1f): the question is the field's placeholder,
    /// with no heading, and the examples are plain rows that send at once.
    func test_readyShowsPromptAndExamples() throws {
        var sent: [String] = []
        let view = try mode(.ready, onExample: { sent.append($0); return true }).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.ready"))
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.ready").find(text: "What should we play?"),
                             "no heading")
        let field = try view.find(viewWithAccessibilityIdentifier: "ask.field").textField()
        XCTAssertEqual(try field.labelView().text().string(), "What should we play?")
        XCTAssertFalse(field.isDisabled())
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.strip"))

        let first = try view.find(viewWithAccessibilityIdentifier: "ask.example.0")
        let second = try view.find(viewWithAccessibilityIdentifier: "ask.example.1")
        let firstText = try first.find(text: "Queue something calmer")
        XCTAssertEqual(try firstText.attributes().font(), .system(size: 12))
        XCTAssertNoThrow(try second.find(text: "Play another record by Boards of Canada"))
        XCTAssertThrowsError(try view.find(text: "“queue something calmer”"), "no quote marks")
        try first.button().tap()
        try second.button().tap()
        XCTAssertEqual(sent, ["Queue something calmer", "Play another record by Boards of Canada"])
    }

    /// The examples look like something you could say (centipede-kuq): the
    /// sent bubble's shape and padding as an outline, no fill until hover,
    /// still buttons with their ids.
    func test_examplesAreOutlinedBubbles() throws {
        XCTAssertEqual(AskExchangeView.exampleStroke, Color.primary.opacity(0.12))
        XCTAssertEqual(AskExchangeView.exampleStrokeWidth, 1)
        XCTAssertEqual(AskExchangeView.bubbleCornerRadius, 12)
        let view = try mode(.ready).inspect()
        let text = try view.find(viewWithAccessibilityIdentifier: "ask.example.0").find(text: "Queue something calmer")
        XCTAssertEqual(try text.padding(), AskExchangeView.bubblePadding)
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.bubble"), "nothing sent yet")
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.example.1").button())
        let sent = try mode(.running(AskExchange(text: "q", trail: AskTrail(), reply: nil))).inspect()
            .find(viewWithAccessibilityIdentifier: "ask.bubble").text()
        XCTAssertEqual(try sent.padding(), AskExchangeView.bubblePadding)
    }

    /// `askReadyFocused`: the ready screen with the field focused, so the
    /// shot shows the ring (a click open clears focus; this state keeps it).
    func test_readyFocusedFixture() {
        let ask = AskModel(service: nil)
        Fixtures.applyAsk(.askReadyFocused, to: ask)
        XCTAssertEqual(ask.phase, .ready)
        XCTAssertTrue(ask.inAskMode)
        XCTAssertTrue(ask.focusPending)
        XCTAssertTrue(Fixtures.opensWithFieldFocus(.askReadyFocused))
        XCTAssertFalse(Fixtures.opensWithFieldFocus(.askReady))
    }

    /// 10 pt under the hairline and 10 above the field on the ready screen.
    func test_readySpacing() {
        XCTAssertEqual(AskExchangeView.topPadding(for: .ready), 10)
        XCTAssertEqual(AskExchangeView.bottomPadding(for: .ready), 10)
        XCTAssertEqual(AskExchangeView.topPadding(for: .running(Self.ex)), 12)
    }

    /// The second example names the playing artist (the first credited one).
    func test_exampleWording() {
        XCTAssertEqual(AskExchangeView.examples(artist: nil),
                       ["Queue something calmer", "Play another record by this artist"])
        XCTAssertEqual(AskExchangeView.examples(artist: "  ")[1], "Play another record by this artist")
        XCTAssertEqual(AskExchangeView.examples(artist: " Boards of Canada ")[1],
                       "Play another record by Boards of Canada")
        XCTAssertEqual(AskExchangeView.examples(artist: "John Coltrane / McCoy Tyner")[1],
                       "Play another record by John Coltrane")
        XCTAssertEqual(NowPlayingStrip(zone: Self.zone(playing: true), artwork: nil).exampleArtist, "Boards of Canada")
        XCTAssertNil(NowPlayingStrip(zone: Self.zone(playing: false), artwork: nil).exampleArtist)
        XCTAssertNil(NowPlayingStrip(zone: Self.radioZone, artwork: nil).exampleArtist,
                     "a station's second line isn't an artist")
    }

    /// Radio: Roon sends two lines (station, show); the example names no one.
    func test_examplesOnRadio() throws {
        let view = try AskModeView(strip: NowPlayingStrip(zone: Self.radioZone, artwork: nil),
                                   phase: .ready, draft: .constant(""),
                                   footer: PopoverFooter(zoneName: "Office")).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.example.1")
            .find(text: "Play another record by this artist"))
    }

    private static let radioZone: Zone = {
        let json = """
        {
          "zone_id": "office", "display_name": "Office", "state": "playing",
          "now_playing": {"two_line": {"line1": "Jazz FM", "line2": "Late Night Jazz"}},
          "is_seek_allowed": false, "is_pause_allowed": true, "is_play_allowed": true,
          "is_previous_allowed": false, "is_next_allowed": false, "outputs": []
        }
        """
        return try! RoonJSON.decoder.decode(Zone.self, from: Data(json.utf8))  // swiftlint:disable:this force_try
    }()

    /// The exchange keeps 8 pt down to the field in every phase that has
    /// one (running included) but ready (`test_readySpacing`), and 8 above a
    /// waiting plan's buttons, whose own 8 make about 16 from the last plan
    /// row: the buttons belong to it.
    func test_exchangeBottomPadding() {
        XCTAssertEqual(AskExchangeView.bottomPadding(for: .running(Self.ex)), 8)
        XCTAssertEqual(AskExchangeView.bottomPadding(for: .failed("x")), 8)
        XCTAssertEqual(AskExchangeView.bottomPadding(
            for: pending(lines: ["Play “A”"], canQueue: false, hasPlay: true)), 8)
        XCTAssertEqual(AskExchangeView.bottomPadding(for: pending(lines: ["Play “A”"], canQueue: false, hasPlay: true))
                       + AskPlanButtons.verticalPadding, 16)
    }

    /// The macOS 14 hand cursor: pushed once on entry, popped once on exit,
    /// and popped when the row goes away under the pointer (a clicked
    /// example) so it never sticks.
    func test_handCursorBalances() {
        var pushes = 0, pops = 0
        var hand = HandCursor(push: { pushes += 1 }, pop: { pops += 1 })
        hand.hover(true); hand.hover(true)
        XCTAssertEqual(pushes, 1)
        hand.hover(false); hand.hover(false)
        XCTAssertEqual(pops, 1)
        hand.disappear()
        XCTAssertEqual(pops, 1, "nothing left to pop")
        hand.hover(true)
        hand.disappear()
        XCTAssertEqual(pushes, 2)
        XCTAssertEqual(pops, 2)
        hand.hover(false)
        XCTAssertEqual(pops, 2)
    }

    /// Nothing playing: the example doesn't name anyone.
    func test_examplesWithNothingPlaying() throws {
        let view = try AskModeView(strip: NowPlayingStrip(zone: Self.zone(playing: false), artwork: nil),
                                   phase: .ready, draft: .constant(""),
                                   footer: PopoverFooter(zoneName: "Office")).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.example.1")
            .find(text: "Play another record by this artist"))
    }

    /// One rule, under the strip (centipede-qxc): none between the exchange
    /// and the field, and no orb in the field (the pill has it).
    func test_oneHairlineAndNoOrbInTheField() throws {
        let view = try mode(.ready).inspect()
        XCTAssertEqual(view.findAll(where: { (try? $0.accessibilityIdentifier()) == "ask.hairline" }).count, 1)
        XCTAssertThrowsError(try view.find(AskOrb.self))
    }

    /// The field: 13 pt, with a focus ring (2 pt accent at 0.55) only while
    /// it has focus.
    func test_fieldChrome() throws {
        let focused = try AskFieldChrome(focused: true).inspect()
        XCTAssertNoThrow(try focused.find(viewWithAccessibilityIdentifier: "ask.fieldRing"))
        XCTAssertThrowsError(try AskFieldChrome(focused: false).inspect()
            .find(viewWithAccessibilityIdentifier: "ask.fieldRing"))
        XCTAssertEqual(AskFieldChrome.ringWidth, 2)
        XCTAssertEqual(AskFieldChrome.ring, Color.accentColor.opacity(0.55))
        XCTAssertEqual(try mode(.ready).inspect().find(viewWithAccessibilityIdentifier: "ask.field").textField().font(),
                       .system(size: 13))
    }

    /// Purple means the agent: the prompt bubble is neutral.
    func test_bubbleIsNeutral() {
        XCTAssertEqual(AskExchangeView.bubbleFill, Color.primary.opacity(0.07))
    }

    /// The live line wins (centipede-qxc): 13 pt medium primary; finished
    /// steps 12 pt secondary, past tense; every icon in the 14 pt gutter.
    func test_currentStepOutranksFinishedSteps() throws {
        let running = AskExchange(text: "x", trail: Self.searchedTrail(), reply: nil)
        let view = try mode(.running(running)).inspect()
        let current = try view.find(viewWithAccessibilityIdentifier: "ask.current").find(text: "Thinking…")
        XCTAssertEqual(try current.attributes().font(), .system(size: 13, weight: .medium))
        let step = try view.find(viewWithAccessibilityIdentifier: "ask.step.0")
        let stepText = try step.find(text: "Searched Roon")
        XCTAssertEqual(try stepText.attributes().font(), .system(size: 12))
        XCTAssertEqual(try step.find(ViewType.Image.self).fixedWidth(), AskActionStyle.gutter)
        XCTAssertEqual(try view.find(viewWithAccessibilityIdentifier: "ask.orb").fixedWidth(), AskActionStyle.gutter)
    }

    /// Reduce Motion: a small spinner in place of the still orb.
    func test_reduceMotionShowsASpinner() throws {
        let running = AskExchange(text: "x", trail: AskTrail(), reply: nil)
        let still = try AskExchangeView(phase: .running(running), reduceMotion: true).inspect()
        let mark = try still.find(viewWithAccessibilityIdentifier: "ask.orb")
        XCTAssertNoThrow(try mark.find(ViewType.ProgressView.self))
        XCTAssertThrowsError(try mark.find(AskOrb.self))
        let moving = try AskExchangeView(phase: .running(running), reduceMotion: false).inspect()
        XCTAssertNoThrow(try moving.find(viewWithAccessibilityIdentifier: "ask.orb").find(AskOrb.self))
        XCTAssertThrowsError(try moving.find(ViewType.ProgressView.self))
    }

    /// One icon gutter: 14 pt icons, text at 20 pt, list rows under their
    /// lead's text, and the failure's message too.
    func test_oneIconGutter() throws {
        XCTAssertEqual(AskActionStyle.gutter, 14)
        XCTAssertEqual(AskActionStyle.gap, 6)
        XCTAssertEqual(AskActionStyle.indent, 20)
        let exchange = AskExchange(text: "x", trail: AskTrail(), reply: "Two queued.")
        let list = try mode(.answered(AskResult(status: .done, actions: [added("A"), added("B")]), exchange)).inspect()
        let group = try list.find(viewWithAccessibilityIdentifier: "ask.action.group.0")
        XCTAssertEqual(try group.find(ViewType.Image.self).fixedWidth(), AskActionStyle.gutter)
        XCTAssertEqual(try list.find(viewWithAccessibilityIdentifier: "ask.action.0").padding().leading,
                       AskActionStyle.indent)

        let lone = AskResult(status: .done, actions: [Self.queuedCrescent])
        let check = try mode(.answered(lone, exchange)).inspect().find(viewWithAccessibilityIdentifier: "ask.replyCheck")
        XCTAssertEqual(try check.fixedWidth(), AskActionStyle.gutter)

        let failed = try mode(.failed("x", code: .network)).inspect()
        XCTAssertEqual(try failed.find(viewWithAccessibilityIdentifier: "ask.failed").find(ViewType.Image.self)
            .fixedWidth(), AskActionStyle.gutter)

        let ran = AskAction(state: .ran, line: "Add “A” by Y to the end of the queue")
        let row = try mode(.failed("x", ran: [ran])).inspect().find(viewWithAccessibilityIdentifier: "ask.action.0")
        XCTAssertEqual(try row.find(ViewType.Image.self).fixedWidth(), AskActionStyle.gutter)
    }

    /// Semantic greys, not fixed opacities (they follow Increase Contrast
    /// and dark mode), and only 11, 12 and 13 pt type, in every Ask view.
    /// (ViewInspector can't read a Text's own `foregroundStyle`, so this
    /// reads the sources.)
    func test_askViewsUseSemanticGreysAndThreeSizes() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Centipede/Views/Ask")
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThanOrEqual(files.count, 5)
        // With or without `Color.`, any argument.
        let grey = try NSRegularExpression(pattern: #"\.(primary|secondary)\.opacity\([^)]*\)"#)
        // Any size expression, literal or not: only the literals 11, 12, 13 pass.
        let size = try NSRegularExpression(pattern: #"\.system\(size:\s*([^,)]+)"#)
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            let range = NSRange(source.startIndex..., in: source)
            for match in grey.matches(in: source, range: range) {
                let text = String(source[Range(match.range, in: source)!])
                // Fills (the field, hover rows, the bubble, the hairline) aren't text or icon colours.
                let line = source[source.lineRange(for: Range(match.range, in: source)!)]
                // Named exceptions, each a constant read by the tests: the
                // examples' outline and the idle pill's label.
                let named = ["static let exampleStroke", "static let idleLabel"]
                XCTAssertTrue(line.contains(".fill(") || line.contains("bubbleFill")
                              || named.contains { line.contains($0) },
                              "\(file.lastPathComponent): \(text) in “\(line.trimmingCharacters(in: .whitespaces))”")
            }
            for match in size.matches(in: source, range: range) {
                let value = String(source[Range(match.range(at: 1), in: source)!])
                    .trimmingCharacters(in: .whitespaces)
                XCTAssertTrue(["11", "12", "13"].contains(value),
                              "\(file.lastPathComponent): \(value) pt")
            }
        }
        XCTAssertTrue(AskActionStyle.isDimmed(.dropped))
        XCTAssertFalse(AskActionStyle.isDimmed(.ran))
        XCTAssertFalse(AskActionStyle.isDimmed(.pending))
        XCTAssertEqual(AskActionStyle.tint(.pending), Color(nsColor: .tertiaryLabelColor))
    }

    /// Ask sizes are 11, 12 and 13 only: the strip's title is 13.
    func test_stripTypeSizes() throws {
        let strip = try NowPlayingStrip(zone: Self.zone(playing: true), artwork: nil).inspect()
        XCTAssertEqual(try strip.find(text: "Roygbiv").attributes().font(), .system(size: 13, weight: .semibold))
        XCTAssertEqual(try strip.find(text: "Boards of Canada").attributes().font(), .system(size: 12))
    }

    /// The pill pulses only while an ask runs behind the player: in Ask mode
    /// the exchange's orb is the one that moves.
    func test_pillPulsesOnlyOutsideAskMode() {
        let running = AskModel.Phase.running(Self.ex)
        XCTAssertTrue(AskPill.pulses(phase: running, inAskMode: false))
        XCTAssertFalse(AskPill.pulses(phase: running, inAskMode: true))
        XCTAssertFalse(AskPill.pulses(phase: .ready, inAskMode: false))
    }

    func test_runningShowsBubbleStepsAndCurrent() throws {
        let running = AskExchange(text: "queue something calmer", trail: Self.searchedTrail(), reply: nil)
        let view = try mode(.running(running)).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.bubble").find(text: "queue something calmer"))
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.step.0").find(text: "Searched Roon"))
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.current").find(text: "Thinking…"))
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.current")
            .find(viewWithAccessibilityIdentifier: "ask.orb"))
        // Never disabled (centipede-5io); `AskModel.submit` ignores Return here.
        XCTAssertFalse(try view.find(viewWithAccessibilityIdentifier: "ask.field").textField().isDisabled())
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.ready"))
    }

    /// No Done button (centipede-0h7): the next ask replaces the exchange.
    /// One action that ran with nothing to add (centipede-yv5): the reply
    /// says it once, with the green check, and no separate row.
    func test_answeredShowsReplyAndActionsWithoutDone() throws {
        var trail = Self.searchedTrail()
        trail.finish()
        let exchange = AskExchange(text: "queue crescent", trail: trail, reply: "Queued it.")
        let result = AskResult(status: .done, actions: [Self.queuedCrescent])
        let view = try mode(.answered(result, exchange)).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.bubble"))
        XCTAssertEqual(try view.find(viewWithAccessibilityIdentifier: "ask.reply").text().string(), "Queued it.")
        let check = try view.find(viewWithAccessibilityIdentifier: "ask.replyCheck")
        XCTAssertEqual(try check.image().actualImage().name(), AskActionStyle.symbol(.ran))
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.action.0"), "the reply says it")
        XCTAssertThrowsError(try view.find(text: "Queued after the current track: “Crescent” by John Coltrane"))
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.current"))
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.note"))
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.done"))
        XCTAssertThrowsError(try view.find(text: "Done"))
        XCTAssertFalse(try view.find(viewWithAccessibilityIdentifier: "ask.field").textField().isDisabled(),
                       "ask again from a result")

        let noneRan = AskResult(status: .done, message: AskWording.noneRan)
        let withNote = try mode(.answered(noneRan, exchange)).inspect()
        XCTAssertEqual(try withNote.find(viewWithAccessibilityIdentifier: "ask.reply").text().string(), "Queued it.")
        XCTAssertEqual(try withNote.find(viewWithAccessibilityIdentifier: "ask.note").text().string(), AskWording.noneRan)
    }

    private static let queuedCrescent = AskAction(
        state: .ran, line: "Queue “Crescent” by John Coltrane after the current track",
        lead: "Queued after the current track", subject: "“Crescent” by John Coltrane")

    /// Finished = past tense, once (centipede-yv5): the ticked steps go once
    /// the ask has finished; they stay while it runs.
    func test_answeredHidesSteps() throws {
        var trail = Self.searchedTrail()
        trail.finish()
        let exchange = AskExchange(text: "queue crescent", trail: trail, reply: "Queued it.")
        let view = try mode(.answered(AskResult(status: .done, actions: [Self.queuedCrescent]), exchange)).inspect()
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.step.0"))
        XCTAssertThrowsError(try view.find(text: "Searched Roon"))
    }

    /// The reply outranks the rows under it: 13 pt against 12.
    func test_replyIsLargerThanActionRows() throws {
        let exchange = AskExchange(text: "x", trail: AskTrail(), reply: "Two queued.")
        let result = AskResult(status: .done, actions: [added("A"), added("B")])
        let view = try mode(.answered(result, exchange)).inspect()
        XCTAssertEqual(try view.find(viewWithAccessibilityIdentifier: "ask.reply").text().attributes().font(),
                       .system(size: 13))
        XCTAssertEqual(try view.find(viewWithAccessibilityIdentifier: "ask.action.0").find(text: "“A” by Y")
            .attributes().font(), .system(size: 12))
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.replyCheck"), "two actions keep their rows")
    }

    /// The lone ran action keeps its row when it has a detail to show, or
    /// when there is no reply to carry it.
    func test_loneRanActionKeepsRowWithDetailOrNoReply() throws {
        let detailed = AskAction(state: .ran, line: Self.queuedCrescent.line,
                                 detail: "Roon matched “Crescent” by Someone Else",
                                 lead: Self.queuedCrescent.lead, subject: Self.queuedCrescent.subject)
        let exchange = AskExchange(text: "x", trail: AskTrail(), reply: "Queued it.")
        let withDetail = try mode(.answered(AskResult(status: .done, actions: [detailed]), exchange)).inspect()
        XCTAssertNoThrow(try withDetail.find(viewWithAccessibilityIdentifier: "ask.action.0")
            .find(text: "Roon matched “Crescent” by Someone Else"))
        XCTAssertThrowsError(try withDetail.find(viewWithAccessibilityIdentifier: "ask.replyCheck"))

        let noReply = try mode(.answered(AskResult(status: .done, actions: [Self.queuedCrescent]), Self.ex)).inspect()
        XCTAssertNoThrow(try noReply.find(viewWithAccessibilityIdentifier: "ask.action.0")
            .find(text: "Queued after the current track: “Crescent” by John Coltrane"))
    }

    /// With no reply on the exchange (the hub answered without publishing),
    /// the result's message is the reply.
    func test_answeredWithoutReplyShowsMessage() throws {
        let result = AskResult(status: .done, message: "Queued Crescent.")
        let view = try mode(.answered(result, Self.ex)).inspect()
        XCTAssertEqual(try view.find(viewWithAccessibilityIdentifier: "ask.reply").text().string(), "Queued Crescent.")
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.note"))
    }

    func test_answeredShowsFailedStepDetail() throws {
        let result = AskResult(status: .done, actions: [
            AskAction(state: .failed, line: "Play “Crescent”", detail: "zone is gone"),
        ])
        let view = try mode(.answered(result, Self.ex)).inspect()
        XCTAssertNoThrow(try view.find(text: "zone is gone"))
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.reply"))
    }

    func test_failedHasNoDone() throws {
        let view = try mode(.failed("x", exchange: AskExchange(text: "play crescent", trail: Self.searchedTrail(),
                                                               reply: nil)))
            .inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.bubble").find(text: "play crescent"))
        XCTAssertNoThrow(try view.find(text: "x"))
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.step.0"), "no ticks on a failure")
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.done"))
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.current"),
                             "a failed ask never keeps a working line")
    }

    func test_pendingShowsButtons() throws {
        var chosen: [AskChoice] = []
        let view = try mode(pending(lines: ["Play “Crescent” now, replacing what's playing"], canQueue: true, hasPlay: true),
                            onConfirm: { chosen.append($0) }).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.action.0")
            .find(text: "Play “Crescent” now, replacing what's playing"))
        let play = try view.find(viewWithAccessibilityIdentifier: "ask.play")
        XCTAssertNoThrow(try play.find(text: "Play now"))
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.queueInstead").find(text: AskPlanButtons.queueLabel))
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.cancel").find(text: AskPlanButtons.cancelLabel))
        try play.button().tap()
        try view.find(viewWithAccessibilityIdentifier: "ask.queueInstead").button().tap()
        try view.find(viewWithAccessibilityIdentifier: "ask.cancel").button().tap()
        XCTAssertEqual(chosen, [.run, .queue, .cancel])
    }

    /// macOS order, all trailing: Cancel, Queue instead, then the primary.
    func test_planButtonsInMacOrder() throws {
        let view = try mode(pending(lines: ["Play “Crescent”"], canQueue: true, hasPlay: true)).inspect()
        let ids = try view.find(AskPlanButtons.self).findAll(ViewType.Button.self)
            .compactMap { try? $0.accessibilityIdentifier() }
        XCTAssertEqual(ids, ["ask.cancel", "ask.queueInstead", "ask.play"])
    }

    /// No dead field (centipede-kh3): while a plan waits the field is gone,
    /// and it is back once the plan resolves.
    func test_fieldHiddenWhilePlanWaits() throws {
        let waiting = try mode(pending(lines: ["Play “Crescent”"], canQueue: true, hasPlay: true)).inspect()
        XCTAssertThrowsError(try waiting.find(viewWithAccessibilityIdentifier: "ask.field"))
        for phase: AskModel.Phase in [.ready, .running(Self.ex), .failed("x")] {
            XCTAssertNoThrow(try mode(phase).inspect().find(viewWithAccessibilityIdentifier: "ask.field"), "\(phase)")
        }
    }

    /// The plan leads with "Waiting for your OK" at 13 pt semibold; its rows
    /// have no mark (an empty circle reads as a radio button), only the
    /// empty gutter a tick fills once they run, and VoiceOver still hears
    /// that they wait.
    func test_pendingHasLeadAndNoPauseIcons() throws {
        let view = try mode(realPending()).inspect()
        let lead = try view.find(viewWithAccessibilityIdentifier: "ask.plan.lead")
        let title = try lead.find(text: "Waiting for your OK")
        XCTAssertEqual(try title.attributes().font(), .system(size: 13, weight: .semibold))
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.plan.more"))
        XCTAssertThrowsError(try view.find(ViewType.Image.self, where: { try $0.actualImage().name() == "pause.circle" }))
        let row = try view.find(viewWithAccessibilityIdentifier: "ask.action.0")
        XCTAssertThrowsError(try row.find(ViewType.Image.self), "no glyph on a waiting row")
        XCTAssertThrowsError(try view.find(ViewType.Image.self, where: { try $0.actualImage().name() == "circle" }))
        XCTAssertEqual(try row.find(viewWithAccessibilityIdentifier: "ask.mark.empty").fixedWidth(),
                       AskActionStyle.gutter)
        // The empty gutter is an element labelled "Waiting", so the combined
        // row reads "Waiting, Play …" like the other states.
        let mark = try row.find(viewWithAccessibilityIdentifier: "ask.mark.empty")
        XCTAssertEqual(try mark.accessibilityLabel().string(), "Waiting")
        XCTAssertFalse((try? mark.accessibilityHidden()) ?? false, "not hidden from VoiceOver")
        XCTAssertThrowsError(try row.find(ViewType.HStack.self).accessibilityValue(), "no value to replace the text")
    }

    /// A waiting list (a long plan) has no marks either; its lead says it waits.
    func test_longPlanHasNoMarks() throws {
        let view = try mode(longPlanPhase()).inspect()
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.action.group.1")
            .find(ViewType.Image.self))
        XCTAssertEqual(try view.find(viewWithAccessibilityIdentifier: "ask.action.group.1")
            .find(viewWithAccessibilityIdentifier: "ask.mark.empty").accessibilityLabel().string(), "Waiting")
    }

    /// A waiting plan shows no process: no step ticks, and no reply that
    /// only echoes the ask; a reply that says more stays.
    func test_pendingDropsStepsAndEchoReply() throws {
        let result = AskResult(status: .needsConfirmation, message: "A long evening of Coltrane.",
                               pending: AskPending(id: "p", lines: ["Play “A Love Supreme”"], canQueue: true,
                                                   expiresInSec: 120, hasPlay: true))
        let echo = AskExchange(text: "Play a long evening of Coltrane", trail: Self.searchedTrail(),
                               reply: "A long evening of Coltrane.")
        let view = try mode(.pending(result, echo)).inspect()
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.step.0"), "no ticks while waiting")
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.reply"), "an echo is hidden")
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.note"))

        var says = echo
        says.reply = "Starting with A Love Supreme, then the rest of the evening."
        let saying = try mode(.pending(result, says)).inspect()
        XCTAssertEqual(try saying.find(viewWithAccessibilityIdentifier: "ask.reply").text().string(),
                       "Starting with A Love Supreme, then the rest of the evening.")
    }

    /// The plan top is the lead itself, not a zero-height anchor before it
    /// (which added a second 8 pt gap).
    func test_planTopIsTheLead() throws {
        let view = try mode(pending(lines: ["Play “Crescent”"], canQueue: true, hasPlay: true)).inspect()
        let top = try view.find(viewWithId: AskModeView.planTopID)
        XCTAssertEqual(try top.accessibilityIdentifier(), "ask.plan.lead")
        XCTAssertNoThrow(try top.find(viewWithAccessibilityIdentifier: AskModeView.planTopID))
        XCTAssertThrowsError(try view.find(ViewType.Color.self, where: {
            (try? $0.accessibilityIdentifier()) == AskModeView.planTopID
        }))
        // Scrolled to, the lead keeps 8 pt below the top edge: the anchor has
        // the inset inside and gives it back outside, so the padding is there
        // (no padding throws) and the unscrolled layout nets to 0.
        XCTAssertEqual(try top.padding().top, 0)
        XCTAssertEqual(AskExchangeView.planTopInset, 8)
    }

    private func longPlanPhase(_ count: Int = 25) -> AskModel.Phase {
        let lines = ["Play “P” by Y now, replacing what's playing"]
            + (1..<count).map { "Add “T\($0)” by Y to the end of the queue" }
        let parts = [AskLineParts(lead: "Play now, replacing what's playing", subject: "“P” by Y")]
            + (1..<count).map { AskLineParts(lead: "Add to the end of the queue", subject: "“T\($0)” by Y") }
        return .pending(AskResult(status: .needsConfirmation, pending: AskPending(
            id: "p", lines: lines, canQueue: true, expiresInSec: 120, hasPlay: true, parts: parts)), Self.ex)
    }

    /// A long plan (centipede-4z0): the first 5 rows, then "and N more".
    /// No count line under the lead (centipede-sgj): the lines say the counts.
    func test_longPlanCappedWithMore() throws {
        let view = try mode(longPlanPhase()).inspect()
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.plan.summary"), "no count line")
        XCTAssertEqual(try view.find(viewWithAccessibilityIdentifier: "ask.plan.lead").findAll(ViewType.Text.self)
            .map { try $0.string() }, [AskPlan.lead], "the lead alone")
        for i in 0..<5 { XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.action.\(i)"), "row \(i)") }
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.action.5"))
        let more = try view.find(viewWithAccessibilityIdentifier: "ask.plan.more")
        XCTAssertNoThrow(try more.find(text: "and 20 more"))
        XCTAssertNoThrow(try more.find(ViewType.Image.self, where: { try $0.actualImage().name() == "chevron.down" }))
        // "and N more" sits with the rows, at their spacing, not as a group 8 pt below.
        let rows = try view.find(viewWithAccessibilityIdentifier: "ask.plan.rows")
        XCTAssertNoThrow(try rows.find(viewWithAccessibilityIdentifier: "ask.plan.more"))
        XCTAssertNoThrow(try rows.find(viewWithAccessibilityIdentifier: "ask.action.0"))
        XCTAssertEqual(AskActionStyle.rowSpacing, 2)
    }

    /// One rank for a plan's actions (centipede-sgj): the play line and a
    /// list's lead are 13 pt (primary) while the plan waits, the titles
    /// under the lead 12 pt secondary; the receipt keeps its tones.
    func test_planActionsShareOneRank() throws {
        let view = try mode(longPlanPhase()).inspect()
        let play = try view.find(viewWithAccessibilityIdentifier: "ask.action.0")
        XCTAssertEqual(try play.find(ViewType.Text.self).attributes().font(), .system(size: 13))
        let group = try view.find(viewWithAccessibilityIdentifier: "ask.action.group.1")
        XCTAssertEqual(try group.find(text: "Add to the end of the queue").attributes().font(),
                       .system(size: 13))
        XCTAssertEqual(try group.find(viewWithAccessibilityIdentifier: "ask.action.1").find(ViewType.Text.self)
            .attributes().font(), .system(size: 12))

        // The fixture's shape: a play line, then a lone queue line, both 13 pt.
        let short = try mode(realPending()).inspect()
        for i in 0..<2 {
            XCTAssertEqual(try short.find(viewWithAccessibilityIdentifier: "ask.action.\(i)").find(ViewType.Text.self)
                .attributes().font(), .system(size: 13), "line \(i)")
        }

        XCTAssertEqual(AskActionStyle.leadTone(.pending), .primary)
        XCTAssertEqual(AskActionStyle.titleTone(.pending), .secondary)
        XCTAssertEqual(AskActionStyle.artistTone(.pending), .secondary, "the artist keeps its tone beside a secondary title")
        // The receipt's tones are today's.
        for state: AskActionState in [.ran, .failed] {
            XCTAssertEqual(AskActionStyle.leadTone(state), .secondary)
            XCTAssertEqual(AskActionStyle.titleTone(state), .primary)
            XCTAssertEqual(AskActionStyle.artistTone(state), .secondary)
        }
        XCTAssertEqual(AskActionStyle.titleTone(.dropped), .tertiary)
        XCTAssertEqual(AskActionStyle.artistTone(.dropped), .tertiary)

        // A ran list keeps the 11 pt caption and 12 pt rows.
        let ran = AskResult(status: .done, actions: (1...2).map {
            AskAction(state: .ran, line: "Add “T\($0)” to the end of the queue", lead: "Added to the end of the queue",
                      subject: "“T\($0)”", title: "T\($0)")
        })
        let receipt = try mode(.answered(ran, Self.ex)).inspect()
        XCTAssertEqual(try receipt.find(text: "Added 2 to the end of the queue").attributes().font(), .system(size: 11))
        XCTAssertEqual(try receipt.find(text: "T1").attributes().font(), .system(size: 12))
    }

    /// Queue instead says what it does, as its help tag and VoiceOver hint
    /// (centipede-am1), not as a new line on screen.
    func test_queueInsteadSaysWhatItDoes() throws {
        let button = try mode(realPending()).inspect().find(viewWithAccessibilityIdentifier: "ask.queueInstead")
        let said = "Queues “A Love Supreme” after this track instead of playing it now."
        XCTAssertEqual(try button.help().string(), said)
        XCTAssertEqual(try button.accessibilityHint().string(), said)
    }

    /// Expanded, every row shows and the row reads "Show less".
    func test_longPlanExpanded() throws {
        let view = try AskExchangeView(phase: longPlanPhase(), expandedPlan: "p").inspect()
        for i in 0..<25 { XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.action.\(i)"), "row \(i)") }
        let less = try view.find(viewWithAccessibilityIdentifier: "ask.plan.more")
        XCTAssertNoThrow(try less.find(text: "Show less"))
        XCTAssertNoThrow(try less.find(ViewType.Image.self, where: { try $0.actualImage().name() == "chevron.up" }))
        // Another plan's expansion doesn't carry over.
        let other = try AskExchangeView(phase: longPlanPhase(), expandedPlan: "q").inspect()
        XCTAssertThrowsError(try other.find(viewWithAccessibilityIdentifier: "ask.action.5"))
    }

    /// The countdown is on Cancel in the last 30 s ("Cancel (0:24)"); no
    /// separate text until 0, when Cancel reads "Cancel" and "Expired" shows.
    func test_expiryCountdown() throws {
        let start = Date(timeIntervalSinceReferenceDate: 1000)
        let view = try mode(pending(lines: ["Play “Crescent”"], canQueue: true, hasPlay: true), planShownAt: start)
            .inspect()
        let timeline = try view.find(ViewType.TimelineView.self)
        let late = try timeline.contentView(.init(date: start + 96))
        XCTAssertNoThrow(try late.find(viewWithAccessibilityIdentifier: "ask.cancel").find(text: "Cancel (0:24)"))
        XCTAssertThrowsError(try late.find(viewWithAccessibilityIdentifier: "ask.expires"), "no separate countdown")
        // A stable label and width while it counts (centipede-mmq): VoiceOver
        // hears "Cancel" and the time as its value, and a hidden "Cancel
        // (0:00)" holds the width (the digits are monospaced, which
        // ViewInspector can't read).
        let lateCancel = try late.find(viewWithAccessibilityIdentifier: "ask.cancel")
        XCTAssertEqual(try lateCancel.accessibilityLabel().string(), "Cancel")
        XCTAssertEqual(try lateCancel.accessibilityValue().string(), "24 seconds left")
        XCTAssertTrue(try lateCancel.find(text: "Cancel (0:00)").isHidden())
        XCTAssertFalse(try lateCancel.find(text: "Cancel (0:24)").isHidden())
        let early = try timeline.contentView(.init(date: start + 10))
        XCTAssertNoThrow(try early.find(viewWithAccessibilityIdentifier: "ask.cancel").find(text: "Cancel"))
        XCTAssertThrowsError(try early.find(viewWithAccessibilityIdentifier: "ask.cancel").find(text: "Cancel (0:00)"),
                             "no reserve before the countdown")
        XCTAssertEqual(try early.find(viewWithAccessibilityIdentifier: "ask.cancel").accessibilityValue().string(), "",
                       "no time to read before the countdown")
        XCTAssertThrowsError(try early.find(viewWithAccessibilityIdentifier: "ask.expires"))
        let over = try timeline.contentView(.init(date: start + 125))
        XCTAssertNoThrow(try over.find(viewWithAccessibilityIdentifier: "ask.cancel").find(text: "Cancel"))
        let expired = try over.find(viewWithAccessibilityIdentifier: "ask.expires").text()
        XCTAssertEqual(try expired.string(), "Expired")
        XCTAssertEqual(try expired.attributes().font(), .system(size: 11))
        XCTAssertThrowsError(try mode(pending(lines: ["Play “Crescent”"], canQueue: true, hasPlay: true)).inspect()
            .find(ViewType.TimelineView.self), "no start: no countdown")
    }

    func test_confirmNoteShowsUnderPlan() throws {
        let phase = pending(lines: ["Play “Crescent”"], canQueue: true, hasPlay: true)
        let view = try mode(phase, confirmNote: AskWording.busy).inspect()
        XCTAssertEqual(try view.find(viewWithAccessibilityIdentifier: "ask.confirmNote").text().string(), AskWording.busy)
        XCTAssertThrowsError(try mode(phase).inspect().find(viewWithAccessibilityIdentifier: "ask.confirmNote"))
    }

    /// Steps that already ran before the hold show above the plan, marked as
    /// done, so the user sees them while deciding; the held lines stay as they are.
    func test_pendingShowsStepsThatAlreadyRan() throws {
        let result = AskResult(status: .needsConfirmation, actions: [
            AskAction(state: .ran, line: "Queue “Blue” after the current track"),
            AskAction(state: .failed, line: "Set the volume to 20", detail: "no output"),
            AskAction(state: .pending, line: "Play “Crescent” now, replacing what's playing"),
        ], pending: AskPending(id: "p", lines: ["Play “Crescent” now, replacing what's playing"], canQueue: true,
                               expiresInSec: 120, hasPlay: true))
        let view = try mode(.pending(result, Self.ex)).inspect()
        let ran = try view.find(viewWithAccessibilityIdentifier: "ask.planDone.0")
        XCTAssertNoThrow(try ran.find(text: "Queued “Blue” after the current track"))
        XCTAssertNoThrow(try ran.find(ViewType.Image.self, where: { try $0.actualImage().name() == "checkmark.circle.fill" }))
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.planDone.1").find(text: "no output"))
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.planDone.2"), "held steps aren't repeated")
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.action.0")
            .find(text: "Play “Crescent” now, replacing what's playing"))
    }

    // MARK: The result list (centipede-0h7)

    private static let addedLead = "Added to the end of the queue"

    private func added(_ title: String) -> AskAction {
        AskAction(state: .ran, line: "Add “\(title)” by Y to the end of the queue",
                  lead: Self.addedLead, subject: "“\(title)” by Y")
    }

    private func texts<V>(_ view: InspectableView<V>) -> [String] {
        view.findAll(ViewType.Text.self).compactMap { try? $0.string() }
    }

    func test_threeQueuedPicksSayTheActionOnce() throws {
        let result = AskResult(status: .done, actions: [added("A"), added("B"), added("C")])
        let view = try mode(.answered(result, Self.ex)).inspect()
        let all = texts(view)
        XCTAssertEqual(all.filter { $0.contains("end of the queue") }, ["Added 3 to the end of the queue"])
        for (i, title) in ["A", "B", "C"].enumerated() {
            XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.action.\(i)").find(text: "“\(title)” by Y"))
        }
    }

    func test_mixedActionsKeepTheirOwnLeads() throws {
        let queued = AskAction(state: .ran, line: "Queue “Q” by Y after the current track",
                               lead: "Queued after the current track", subject: "“Q” by Y")
        let queued2 = AskAction(state: .ran, line: "Queue “R” by Y after the current track",
                                lead: "Queued after the current track", subject: "“R” by Y")
        let result = AskResult(status: .done, actions: [queued, queued2, added("A"), added("B")])
        let all = texts(try mode(.answered(result, Self.ex)).inspect())
        XCTAssertEqual(all.filter { $0.contains("Queued") || $0.contains("Added") },
                       ["Queued 2 after the current track", "Added 2 to the end of the queue"])
    }

    func test_missesGatheredUnderNotFound() throws {
        let miss = AskAction(state: .failed, line: "Add “X” to the end of the queue",
                             detail: "No results for query 'X'.", lead: AskActionLine.notFoundLead, subject: "“X”")
        let result = AskResult(status: .done, actions: [added("A"), miss, added("B"), added("C")])
        let view = try mode(.answered(result, Self.ex)).inspect()
        let all = texts(view)
        // The built first line (centipede-8eu), then the misses' plain lead (centipede-ins).
        XCTAssertEqual(all.filter { $0.contains("end of the queue") || $0.lowercased().hasSuffix("not found") },
                       ["Added 3 of 4 to the end of the queue.", "Not found"])
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.action.1").find(text: "“X”"))
        XCTAssertThrowsError(try view.find(text: "No results for query 'X'."), "the lead says it")
        XCTAssertNoThrow(try view.find(ViewType.Image.self, where: {
            try $0.actualImage().name() == "exclamationmark.circle.fill"
        }))
    }

    // MARK: Two tones (centipede-4a1)

    private func split(_ state: AskActionState, _ title: String, by artist: String?,
                       lead: String = addedLead) -> AskAction {
        AskAction(state: state, line: "Add “\(title)” to the end of the queue", lead: lead,
                  subject: "“\(title)”" + (artist.map { " by \($0)" } ?? ""), title: title, artist: artist)
    }

    /// A list row: the title, then the artist 6 pt on, no quotes, no "by".
    func test_listRowsInTwoTones() throws {
        let result = AskResult(status: .done, actions: [split(.ran, "Ballads", by: "John Coltrane"),
                                                        split(.ran, "Kind of Blue", by: "Miles Davis")])
        let view = try mode(.answered(result, Self.ex)).inspect()
        let row = try view.find(viewWithAccessibilityIdentifier: "ask.action.0")
        XCTAssertEqual(texts(row), ["Ballads", "John Coltrane"])
        XCTAssertEqual(try row.find(text: "Ballads").attributes().font(), .system(size: 12))
        XCTAssertEqual(try row.find(text: "John Coltrane").attributes().font(), .system(size: 12))
        XCTAssertEqual(try row.find(ViewType.HStack.self).spacing(), AskActionStyle.artistGap)
        XCTAssertEqual(AskActionStyle.artistGap, 6)
        XCTAssertFalse(texts(view).contains { $0.contains("“") || $0.contains(" by ") }, "\(texts(view))")
        // Older data (no title): the subject as before.
        let old = AskResult(status: .done, actions: [added("A"), added("B")])
        XCTAssertNoThrow(try mode(.answered(old, Self.ex)).inspect()
            .find(viewWithAccessibilityIdentifier: "ask.action.0").find(text: "“A” by Y"))
    }

    /// One artist across a list is named once, in its lead.
    func test_sharedArtistInTheLead() throws {
        let result = AskResult(status: .done, actions: ["Ballads", "Crescent", "Sun Ship"].map {
            split(.ran, $0, by: "John Coltrane")
        })
        let view = try mode(.answered(result, Self.ex)).inspect()
        XCTAssertEqual(texts(view).filter { $0.contains("John Coltrane") },
                       ["Added 3 by John Coltrane to the end of the queue"])
        XCTAssertEqual(texts(try view.find(viewWithAccessibilityIdentifier: "ask.action.1")), ["Crescent"])
    }

    /// A lone line is a sentence and keeps its quotes.
    func test_loneLineKeepsQuotes() throws {
        let lone = split(.ran, "Q", by: "A", lead: "Queued after the current track")
        let view = try mode(.answered(AskResult(status: .done, actions: [lone]), Self.ex)).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.action.0")
            .find(text: "Queued after the current track: “Q” by A"))
    }

    /// A group's lead is a caption: 11 pt, keeping its count.
    /// Nothing failed (no built line): the lead keeps its mark.
    func test_groupLeadsAreCaptions() throws {
        let result = AskResult(status: .done, actions: [added("A"), added("B")])
        let view = try mode(.answered(result, Self.ex)).inspect()
        XCTAssertEqual(try view.find(text: "Added 2 to the end of the queue").attributes().font(), .system(size: 11))
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.action.group.0")
            .find(ViewType.Image.self, where: { try $0.actualImage().name() == AskActionStyle.ranSymbol }))
    }

    // MARK: The receipt says it once (centipede-ins)

    private static let missResult = AskResult(status: .done, message: calmer.reply, actions: [
        AskAction(state: .ran, line: "l", lead: addedLead, subject: "“Ballads” by John Coltrane",
                  title: "Ballads", artist: "John Coltrane"),
        AskAction(state: .failed, line: "l", detail: "No results for query 'Moonlight Sonatas'.",
                  lead: AskActionLine.notFoundLead, subject: "“Moonlight Sonatas” by Nobody Real",
                  title: "Moonlight Sonatas", artist: "Nobody Real"),
        AskAction(state: .ran, line: "l", lead: addedLead, subject: "“Kind of Blue” by Miles Davis",
                  title: "Kind of Blue", artist: "Miles Davis"),
    ])

    /// Text's own `foregroundStyle` isn't inspectable: styles compare by description.
    private func same(_ a: HierarchicalShapeStyle, _ b: HierarchicalShapeStyle) -> Bool {
        String(describing: a) == String(describing: b)
    }

    /// `askQueueWithMiss`: one mark, the summary once, the picks right under
    /// it, then "Not found" and the miss.
    func test_receiptSaysItOnce() throws {
        let view = try mode(.answered(Self.missResult, Self.calmer)).inspect()
        let exchange = try view.find(AskExchangeView.self)
        XCTAssertEqual(texts(exchange), ["Queue three calmer records", "Added 2 of 3 to the end of the queue.",
                                         "Ballads", "John Coltrane", "Kind of Blue", "Miles Davis",
                                         "Not found", "Moonlight Sonatas", "Nobody Real"])
        XCTAssertEqual(exchange.findAll(ViewType.Image.self).count, 1, "the summary's mark only")
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.outcomeMark"))
        // The picks sit under the summary at the rows' spacing.
        let receipt = try view.find(viewWithAccessibilityIdentifier: "ask.receipt")
        XCTAssertEqual(try receipt.vStack().spacing(), AskActionStyle.rowSpacing)
        XCTAssertNoThrow(try receipt.find(viewWithAccessibilityIdentifier: "ask.outcome"))
        XCTAssertNoThrow(try receipt.find(viewWithAccessibilityIdentifier: "ask.action.group.0")
            .find(viewWithAccessibilityIdentifier: "ask.action.0"))
    }

    /// "Not found": a plain 11 pt secondary caption, 8 pt above it; the
    /// missed title secondary, its artist tertiary; VoiceOver hears "Not
    /// found" once, on each row. The tones and the gap are checked through
    /// the style helpers and constants: ViewInspector can't read Text's own
    /// foregroundStyle or the laid-out gap; the `askQueueWithMiss`
    /// screenshot confirms them.
    func test_receiptMissesArePlain() throws {
        let view = try mode(.answered(Self.missResult, Self.calmer)).inspect()
        let misses = try view.find(viewWithAccessibilityIdentifier: "ask.action.group.1")
        let lead = try misses.find(text: "Not found")
        XCTAssertEqual(try lead.attributes().font(), .system(size: 11))
        XCTAssertTrue(try lead.accessibilityHidden(), "each row says it")
        XCTAssertThrowsError(try misses.find(ViewType.Image.self), "no mark")
        XCTAssertEqual(try misses.padding().top + AskActionStyle.groupSpacing, AskActionStyle.missGap)
        XCTAssertEqual(AskActionStyle.missGap, 8)
        let row = try misses.find(viewWithAccessibilityIdentifier: "ask.action.1")
        XCTAssertNoThrow(try row.find(text: "Moonlight Sonatas"))
        XCTAssertEqual(try row.accessibilityLabel().string(), "Not found, Moonlight Sonatas, Nobody Real")
        // The miss's title is secondary; what landed stays primary.
        XCTAssertFalse(same(.primary, .secondary), "styles tell apart")
        XCTAssertEqual(AskActionStyle.titleTone(.failed, missed: true), .secondary)
        XCTAssertEqual(AskActionStyle.artistTone(.failed, missed: true), .tertiary, "two tones")
        XCTAssertEqual(AskActionStyle.artistTone(.ran, missed: false), .secondary)
        XCTAssertEqual(AskActionStyle.titleTone(.ran, missed: false), .primary)
        XCTAssertEqual(AskActionStyle.titleTone(.dropped, missed: false), .tertiary)
        XCTAssertEqual(try view.find(viewWithAccessibilityIdentifier: "ask.action.0").accessibilityLabel().string(),
                       "Ballads, John Coltrane")
    }

    /// A stop with a ran pick and a miss: the picks stay right under the
    /// summary, "Stopped." after the groups, so they don't read as its.
    func test_receiptStoppedNoteAfterTheRows() throws {
        let result = AskResult(status: .done, message: AskWording.stopped, actions: [
            split(.ran, "A", by: "Y"), split(.failed, "B", by: "Z", lead: AskActionLine.notFoundLead),
        ])
        let exchange = AskExchange(text: "x", trail: AskTrail(), reply: AskWording.stopped)
        let view = try mode(.answered(result, exchange)).inspect()
        XCTAssertEqual(texts(try view.find(AskExchangeView.self)),
                       ["x", "Added 1 of 2 to the end of the queue.", "A", "Y", "Not found", "B", "Z",
                        AskWording.stopped])
    }

    /// Mixed leads (no receipt): "Stopped." still comes after the groups,
    /// as under the receipt, whatever the result's shape (centipede-62j).
    func test_mixedLeadsStoppedNoteAfterTheGroups() throws {
        let result = AskResult(status: .done, message: AskWording.stopped, actions: [
            split(.ran, "A", by: "Y", lead: "Queued after the current track"),
            split(.ran, "B", by: "Y"),
            split(.failed, "X", by: nil, lead: AskActionLine.notFoundLead),
        ])
        let exchange = AskExchange(text: "x", trail: AskTrail(), reply: AskWording.stopped)
        let view = try mode(.answered(result, exchange)).inspect()
        let shown = texts(try view.find(AskExchangeView.self))
        XCTAssertEqual(shown.first, "x")
        XCTAssertEqual(shown.dropFirst().first, "Done 2 of 3.")
        XCTAssertEqual(shown.last, AskWording.stopped, "the note comes last: \(shown)")
        XCTAssertEqual(shown.filter { $0 == AskWording.stopped }.count, 1)
    }

    /// "Done 2 of 3." describes no one group: the leads keep their marks.
    func test_receiptWithMixedLeadsKeepsLeads() throws {
        let result = AskResult(status: .done, actions: [
            split(.ran, "A", by: "Y", lead: "Queued after the current track"),
            split(.ran, "B", by: "Y"), split(.ran, "C", by: "Y"),
            split(.failed, "X", by: nil, lead: AskActionLine.notFoundLead),
        ])
        let view = try mode(.answered(result, Self.calmer)).inspect()
        XCTAssertNoThrow(try view.find(text: "Done 3 of 4."))
        XCTAssertNoThrow(try view.find(text: "Queued after the current track: “A” by Y"))
        XCTAssertNoThrow(try view.find(text: "Added 2 by Y to the end of the queue"))
        XCTAssertNoThrow(try view.find(text: "Not found"))
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.receipt"))
    }

    // MARK: The honest first line (centipede-8eu)

    private static let calmer = AskExchange(text: "Queue three calmer records", trail: AskTrail(),
                                            reply: "Added two calmer records to the end of the queue.")

    /// A pick missed: the first line is built from the results, with the
    /// filled orange mark in the gutter and its text on the 20 pt axis; the
    /// model's reply goes.
    func test_partialResultLineReplacesTheReply() throws {
        let miss = split(.failed, "Moonlight Sonatas", by: "Nobody Real", lead: AskActionLine.notFoundLead)
        let result = AskResult(status: .done, message: Self.calmer.reply,
                               actions: [split(.ran, "Ballads", by: "John Coltrane"), miss,
                                         split(.ran, "Kind of Blue", by: "Miles Davis")])
        let view = try mode(.answered(result, Self.calmer)).inspect()
        let outcome = try view.find(viewWithAccessibilityIdentifier: "ask.outcome")
        let text = try outcome.find(text: "Added 2 of 3 to the end of the queue.")
        XCTAssertEqual(try text.attributes().font(), .system(size: 13))
        let mark = try outcome.find(ViewType.Image.self)
        XCTAssertEqual(try mark.actualImage().name(), "exclamationmark.circle.fill")
        XCTAssertEqual(try mark.foregroundStyleShapeStyle(Color.self), .orange)
        XCTAssertEqual(try mark.fixedWidth(), AskActionStyle.gutter)
        XCTAssertEqual(try outcome.hStack().spacing(), AskActionStyle.gap)
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.reply"), "the model's reply goes")
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.note"))
        XCTAssertThrowsError(try view.find(text: "Added two calmer records to the end of the queue."))
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.action.group.0"))
    }

    /// Different leads: "Done N of M".
    func test_partialResultLineWithMixedLeads() throws {
        let miss = split(.failed, "X", by: nil, lead: AskActionLine.notFoundLead)
        let result = AskResult(status: .done, actions: [split(.ran, "A", by: "Y", lead: "Queued after the current track"),
                                                        split(.ran, "B", by: "Y"), miss])
        let view = try mode(.answered(result, Self.calmer)).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.outcome").find(text: "Done 2 of 3."))
    }

    /// Nothing missed: the reply as before, and no built line.
    func test_noPartialLineWhenEverythingRan() throws {
        let result = AskResult(status: .done, actions: [split(.ran, "A", by: "Y"), split(.ran, "B", by: "Y")])
        let view = try mode(.answered(result, Self.calmer)).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.reply"))
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.outcome"))
    }

    /// A stopped ask keeps "Stopped." as its first line.
    func test_stoppedAskKeepsStopped() throws {
        let dropped = split(.dropped, "B", by: "Y", lead: "Add to the end of the queue")
        let result = AskResult(status: .done, message: AskWording.stopped, actions: [split(.ran, "A", by: "Y"), dropped])
        let exchange = AskExchange(text: "x", trail: AskTrail(), reply: AskWording.stopped)
        let view = try mode(.answered(result, exchange)).inspect()
        XCTAssertEqual(try view.find(viewWithAccessibilityIdentifier: "ask.reply").text().string(), AskWording.stopped)
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.outcome"))
    }

    /// Cancel (every pick dropped): the reply as on main, no built line.
    func test_cancelledPlanKeepsTheReply() throws {
        let result = AskResult(status: .done, actions: ["A", "B"].map {
            split(.dropped, $0, by: "Y", lead: "Add to the end of the queue")
        })
        let view = try mode(.answered(result, Self.calmer)).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.reply"))
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.outcome"))
    }

    /// Queue instead dropping a radio pick: the reply, no built line.
    func test_queueInsteadDropKeepsTheReply() throws {
        let result = AskResult(status: .done, actions: [split(.ran, "A", by: "Y"), split(.ran, "B", by: "Y"),
                                                        split(.dropped, "R", by: "Y", lead: "Start radio from")])
        let view = try mode(.answered(result, Self.calmer)).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.reply"))
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.outcome"))
    }

    /// Every pick failed: "None of the steps ran." once, as the built line.
    func test_allFailedSaysNoneRan() throws {
        let result = AskResult(status: .done, message: AskWording.noneRan, actions: [
            split(.failed, "A", by: "Y", lead: AskActionLine.notFoundLead),
            split(.failed, "B", by: "Y", lead: AskActionLine.notFoundLead),
        ])
        let view = try mode(.answered(result, Self.calmer)).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.outcome").find(text: AskWording.noneRan))
        XCTAssertEqual(texts(view).filter { $0 == AskWording.noneRan }.count, 1, "said once")
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.reply"))
        XCTAssertFalse(texts(view).contains { $0.hasPrefix("Done ") })
    }

    /// A miss beside a pick that may still land, nothing ran: "Done 0 of 2."
    /// and never "None of the steps ran.", though the confirm's message is
    /// that (centipede-2yy); a stop keeps its "Stopped." note.
    func test_unsurePickAndAMissSaysDoneZero() throws {
        let unsure = AskAction(state: .unsure, line: "l", detail: AskWording.stoppedInFlight,
                               lead: "Add to the end of the queue", subject: "“C” by Y", title: "C", artist: "Y")
        let actions = [split(.failed, "B", by: "Y", lead: AskActionLine.notFoundLead), unsure]
        let view = try mode(.answered(AskResult(status: .done, message: AskWording.noneRan, actions: actions),
                                      Self.calmer)).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.outcome").find(text: "Done 0 of 2."))
        XCTAssertFalse(texts(view).contains(AskWording.noneRan))
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.note"))

        let exchange = AskExchange(text: "x", trail: AskTrail(), reply: AskWording.stopped)
        let stopped = try mode(.answered(AskResult(status: .done, message: AskWording.stopped, actions: actions),
                                         exchange)).inspect()
        XCTAssertNoThrow(try stopped.find(viewWithAccessibilityIdentifier: "ask.outcome").find(text: "Done 0 of 2."))
        XCTAssertEqual(try stopped.find(viewWithAccessibilityIdentifier: "ask.note").text().string(), AskWording.stopped)
        XCTAssertFalse(texts(stopped).contains(AskWording.noneRan))
    }

    /// One pick, not found: "None of the steps ran."
    func test_loneMissSaysNoneRan() throws {
        let result = AskResult(status: .done, actions: [split(.failed, "A", by: "Y", lead: AskActionLine.notFoundLead)])
        let view = try mode(.answered(result, Self.calmer)).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.outcome").find(text: AskWording.noneRan))
    }

    /// Our own result messages are never hidden: a stop with a failed pick
    /// keeps "Stopped." under the built line.
    func test_ownMessageStaysUnderTheBuiltLine() throws {
        let result = AskResult(status: .done, message: AskWording.stopped, actions: [
            split(.ran, "A", by: "Y"), split(.failed, "B", by: "Y", lead: AskActionLine.notFoundLead),
        ])
        let exchange = AskExchange(text: "x", trail: AskTrail(), reply: AskWording.stopped)
        let view = try mode(.answered(result, exchange)).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.outcome")
            .find(text: "Added 1 of 2 to the end of the queue."))
        let note = try view.find(viewWithAccessibilityIdentifier: "ask.note")
        XCTAssertEqual(try note.text().string(), AskWording.stopped)
        XCTAssertEqual(try note.padding().leading, AskActionStyle.indent)
    }

    /// A lone pick stopped mid-call may still land: "Stopped." only.
    func test_stopDuringInFlightPickSaysStoppedOnly() throws {
        let inFlight = AskAction(state: .failed, line: "l", detail: AskWording.stoppedInFlight,
                                 lead: "Add to the end of the queue", subject: "“A” by Y", title: "A", artist: "Y")
        let result = AskResult(status: .done, message: AskWording.stopped, actions: [inFlight])
        let exchange = AskExchange(text: "x", trail: AskTrail(), reply: AskWording.stopped)
        let view = try mode(.answered(result, exchange)).inspect()
        XCTAssertEqual(try view.find(viewWithAccessibilityIdentifier: "ask.reply").text().string(), AskWording.stopped)
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.outcome"))
        XCTAssertThrowsError(try view.find(text: AskWording.noneRan))
    }

    /// centipede-62j: a pick that may still land has the neutral outlined
    /// question mark, never the orange failed one; its detail stays.
    func test_unsurePickHasANeutralMark() throws {
        let unsure = AskAction(state: .unsure, line: "l", detail: AskWording.stoppedInFlight,
                               lead: "Add to the end of the queue", subject: "“A” by Y", title: "A", artist: "Y")
        let result = AskResult(status: .done, message: AskWording.stopped, actions: [split(.ran, "B", by: "Y"), unsure])
        let exchange = AskExchange(text: "x", trail: AskTrail(), reply: AskWording.stopped)
        let view = try mode(.answered(result, exchange)).inspect()
        let row = try view.find(viewWithAccessibilityIdentifier: "ask.action.1")
        let icon = try row.find(ViewType.Image.self)
        XCTAssertEqual(try icon.actualImage().name(), "questionmark.circle")
        XCTAssertEqual(try icon.foregroundStyleShapeStyle(Color.self), Color.secondary)
        XCTAssertEqual(try icon.accessibilityLabel().string(), "May still happen")
        XCTAssertNoThrow(try row.find(text: AskWording.stoppedInFlight))
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.outcome"))
        // An older hub's in-flight failure shows the same mark.
        let old = AskAction(state: .failed, line: "l", detail: AskWording.stoppedInFlight,
                            lead: "Add to the end of the queue", subject: "“A” by Y", title: "A", artist: "Y")
        let oldView = try mode(.answered(AskResult(status: .done, message: AskWording.stopped,
                                                   actions: [split(.ran, "B", by: "Y"), old]), exchange)).inspect()
        XCTAssertEqual(try oldView.find(viewWithAccessibilityIdentifier: "ask.action.1").find(ViewType.Image.self)
            .actualImage().name(), "questionmark.circle")
    }

    /// No answer in time: the existing message, no built line.
    func test_timeoutInFlightKeepsTheMessage() throws {
        let inFlight = AskAction(state: .failed, line: "l", detail: AskWording.noAnswerInTime,
                                 lead: "Add to the end of the queue", subject: "“A” by Y", title: "A", artist: "Y")
        let result = AskResult(status: .done, message: AskWording.noneRan, actions: [inFlight])
        let view = try mode(.answered(result, Self.calmer)).inspect()
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.outcome"))
        XCTAssertEqual(try view.find(viewWithAccessibilityIdentifier: "ask.note").text().string(), AskWording.noneRan)
        XCTAssertNoThrow(try view.find(text: AskWording.noAnswerInTime))
    }

    /// A stop after one ran and one definitely failed: the built line and "Stopped.".
    func test_stopAfterADefiniteFailure() throws {
        let result = AskResult(status: .done, message: AskWording.stopped, actions: [
            split(.ran, "A", by: "Y"), split(.failed, "B", by: "Y", lead: AskActionLine.notFoundLead),
            AskAction(state: .failed, line: "l", detail: AskWording.stoppedInFlight,
                      lead: "Add to the end of the queue", subject: "“C” by Y", title: "C", artist: "Y"),
        ])
        let exchange = AskExchange(text: "x", trail: AskTrail(), reply: AskWording.stopped)
        let view = try mode(.answered(result, exchange)).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.outcome")
            .find(text: "Added 1 of 3 to the end of the queue."))
        XCTAssertEqual(try view.find(viewWithAccessibilityIdentifier: "ask.note").text().string(), AskWording.stopped)
    }

    /// Every answered reply sits on the 20 pt text axis: an empty gutter
    /// when it carries no mark; its note too.
    func test_answeredReplyOnTheTextAxis() throws {
        let result = AskResult(status: .done, message: AskWording.noneRan, actions: [added("A"), added("B")])
        let view = try mode(.answered(result, Self.calmer)).inspect()
        let gutter = try view.find(viewWithAccessibilityIdentifier: "ask.replyGutter")
        XCTAssertEqual(try gutter.fixedWidth(), AskActionStyle.gutter)
        XCTAssertTrue(try gutter.accessibilityHidden())
        XCTAssertEqual(try view.find(viewWithAccessibilityIdentifier: "ask.replyLine").hStack().spacing(),
                       AskActionStyle.gap)
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.replyLine")
            .find(viewWithAccessibilityIdentifier: "ask.reply"))
        XCTAssertEqual(try view.find(viewWithAccessibilityIdentifier: "ask.note").padding().leading,
                       AskActionStyle.indent)
        // The lone ran reply keeps its check instead.
        let lone = try mode(.answered(AskResult(status: .done, actions: [Self.queuedCrescent]), Self.calmer)).inspect()
        XCTAssertNoThrow(try lone.find(viewWithAccessibilityIdentifier: "ask.replyCheck"))
        XCTAssertThrowsError(try lone.find(viewWithAccessibilityIdentifier: "ask.replyGutter"))
    }

    /// An empty reason falls back to a generic heading.
    func test_emptyFailureReasonFallsBack() throws {
        for reason in ["", "  "] {
            let view = try mode(.failed(reason, code: .model)).inspect()
            XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.failed")
                .find(text: "Centipede couldn’t run that ask"), "“\(reason)”")
        }
        XCTAssertEqual(AskExchangeView.failureHeading(""), "Centipede couldn’t run that ask")
        XCTAssertEqual(AskExchangeView.failureHeading("Nope."), "Nope.")
    }

    /// Ran is a green filled check; failed stays orange.
    func test_ranIconIsAGreenCheck() throws {
        XCTAssertEqual(AskActionStyle.symbol(.ran), "checkmark.circle.fill")
        XCTAssertEqual(AskActionStyle.tint(.ran), .green)
        XCTAssertEqual(AskActionStyle.symbol(.failed), "exclamationmark.circle.fill", "filled like ran")
        XCTAssertEqual(AskActionStyle.tint(.failed), .orange)
        XCTAssertEqual(AskActionStyle.symbol(.dropped), "minus.circle")
        XCTAssertNil(AskActionStyle.symbol(.pending), "waiting rows have no mark")
        XCTAssertEqual(AskActionStyle.label(.pending), "Waiting")
        // centipede-62j: may still land is unknown, not failed: no orange.
        XCTAssertEqual(AskActionStyle.symbol(.unsure), "questionmark.circle")
        XCTAssertEqual(AskActionStyle.tint(.unsure), .secondary)
        XCTAssertEqual(AskActionStyle.label(.unsure), "May still happen")
        let result = AskResult(status: .done, actions: [added("A"), added("B")])
        let view = try mode(.answered(result, Self.ex)).inspect()
        XCTAssertNoThrow(try view.find(ViewType.Image.self, where: { try $0.actualImage().name() == "checkmark.circle.fill" }))
        XCTAssertThrowsError(try view.find(ViewType.Image.self, where: { try $0.actualImage().name() == "checkmark.circle" }))
    }

    /// A lone ran pick next to a group reads in the same (past) tense.
    func test_singlePickReadsInThePastTense() throws {
        let queued = AskAction(state: .ran, line: "Queue “Q” by A after the current track",
                               lead: "Queued after the current track", subject: "“Q” by A")
        let result = AskResult(status: .done, actions: [queued, added("A"), added("B")])
        let view = try mode(.answered(result, Self.ex)).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.action.0")
            .find(text: "Queued after the current track: “Q” by A"))
        XCTAssertThrowsError(try view.find(text: "Queue “Q” by A after the current track"))
    }

    /// A group's identifier stays on the group: its rows keep their own.
    func test_groupIdentifierContainsItsRows() throws {
        let result = AskResult(status: .done, actions: [added("A"), added("B")])
        let view = try mode(.answered(result, Self.ex)).inspect()
        let group = try view.find(viewWithAccessibilityIdentifier: "ask.action.group.0")
        XCTAssertNoThrow(try group.find(viewWithAccessibilityIdentifier: "ask.action.0"))
        XCTAssertNoThrow(try group.find(viewWithAccessibilityIdentifier: "ask.action.1"))
    }

    /// An older build's action (no lead or subject) shows its whole line,
    /// in the past tense once it ran.
    func test_oldActionJSONRendersFromLine() throws {
        let old = try JSONDecoder().decode(AskAction.self, from: Data(
            #"{"state":"ran","line":"Add “A” by Y to the end of the queue"}"#.utf8))
        let result = AskResult(status: .done, actions: [old, old])
        let view = try mode(.answered(result, Self.ex)).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.action.0")
            .find(text: "Added “A” by Y to the end of the queue"))
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.action.1")
            .find(text: "Added “A” by Y to the end of the queue"))
        XCTAssertThrowsError(try view.find(text: "Add “A” by Y to the end of the queue"))
    }

    /// A held plan's buttons sit outside the scrolling exchange, so a long
    /// plan never pushes them (or its first line) out of view; the exchange
    /// scrolls to the plan's first line, other phases to the bottom.
    func test_planButtonsOutsideTheScroll() throws {
        let lines = (0..<25).map { "Add “T\($0)” by Y to the end of the queue" }
        let parts = [AskLineParts(lead: "Play now, replacing what's playing", subject: "“P” by Y")]
            + (1..<25).map { AskLineParts(lead: "Add to the end of the queue", subject: "“T\($0)” by Y") }
        let phase = AskModel.Phase.pending(AskResult(status: .needsConfirmation, pending: AskPending(
            id: "p", lines: lines, canQueue: true, expiresInSec: 120, hasPlay: true, parts: parts)), Self.ex)
        let view = try mode(phase).inspect()
        let scroll = try view.find(ViewType.ScrollView.self)
        for id in ["ask.play", "ask.queueInstead", "ask.cancel"] {
            XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: id), id)
            XCTAssertThrowsError(try scroll.find(viewWithAccessibilityIdentifier: id), id)
        }
        XCTAssertNoThrow(try scroll.find(viewWithAccessibilityIdentifier: AskModeView.planTopID))
        XCTAssertEqual(AskModeView.scrollTarget(for: phase).id, AskModeView.planTopID)
        XCTAssertEqual(AskModeView.scrollTarget(for: phase).anchor, .top)
        XCTAssertEqual(AskModeView.scrollTarget(for: .ready).id, AskModeView.bottomAnchorID)
        XCTAssertEqual(AskModeView.scrollTarget(for: .ready).anchor, .bottom)
        XCTAssertEqual(texts(view).filter { $0 == "Add to the end of the queue" }.count, 1)
    }

    func test_pendingWithoutQueue() throws {
        let view = try mode(pending(lines: ["Skip to the next track"], canQueue: false, hasPlay: false)).inspect()
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.queueInstead"))
        let primary = try view.find(viewWithAccessibilityIdentifier: "ask.play")
        XCTAssertNoThrow(try primary.find(text: "Go ahead"))
        XCTAssertThrowsError(try primary.find(text: "Play now"))
    }

    /// Decision 20: a held play that can't be queued instead (radio) still reads Play now.
    func test_pendingPlayWithoutQueueReadsPlay() throws {
        let view = try mode(pending(lines: ["Start radio from “Crescent”"], canQueue: false, hasPlay: true)).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.play").find(text: "Play now"))
    }

    /// The label comes from `has_play`, not from the wording of the lines.
    func test_primaryLabelFollowsHasPlay() throws {
        XCTAssertEqual(AskExchangeView.primaryLabel(hasPlay: true), "Play now")
        XCTAssertEqual(AskExchangeView.primaryLabel(hasPlay: false), "Go ahead")
        let view = try mode(pending(lines: ["Play “Crescent”"], canQueue: false, hasPlay: false)).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.play").find(text: "Go ahead"))
    }

    func test_confirmingDisablesThePlanButtons() throws {
        let phase = pending(lines: ["Play “Crescent”"], canQueue: true, hasPlay: true)
        let busy = try mode(phase, confirming: true).inspect()
        for id in ["ask.play", "ask.queueInstead", "ask.cancel"] {
            XCTAssertTrue(try busy.find(viewWithAccessibilityIdentifier: id).button().isDisabled(), id)
        }
        let idle = try mode(phase).inspect()
        XCTAssertFalse(try idle.find(viewWithAccessibilityIdentifier: "ask.play").button().isDisabled())
    }

    /// A failure looks like one (centipede-tbe), and the reason is the news
    /// (centipede-8eu): the filled orange mark and the reason at 13 pt
    /// semibold, with no generic line above it.
    func test_failedHasHeading() throws {
        let view = try mode(.failed(AskWording.text(for: .network), code: .network)).inspect()
        let heading = try view.find(viewWithAccessibilityIdentifier: "ask.failed")
        let title = try heading.find(text: "Couldn’t reach OpenAI. Check your connection.")
        XCTAssertEqual(try title.attributes().font(), .system(size: 13, weight: .semibold))
        let icon = try heading.find(ViewType.Image.self)
        XCTAssertEqual(try icon.actualImage().name(), "exclamationmark.circle.fill")
        XCTAssertEqual(try icon.foregroundStyleShapeStyle(Color.self), AskActionStyle.tint(.failed))
        XCTAssertThrowsError(try view.find(text: "Couldn't complete your ask"))
        XCTAssertThrowsError(try view.find(text: "Couldn’t complete your ask"))
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.failedMessage"))
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.reply"), "not set as a reply")
    }

    /// What ran before a failure shows under the message, in the past tense.
    func test_failedShowsWhatRan() throws {
        let ran = AskAction(state: .ran, line: "Queue “Blue” after the current track",
                            lead: "Queued after the current track", subject: "“Blue”")
        let old = AskAction(state: .ran, line: "Add “A” by Y to the end of the queue")
        let view = try mode(.failed("x", exchange: Self.ex, ran: [ran, old])).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.action.0")
            .find(text: "Queued after the current track: “Blue”"))
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.action.1")
            .find(text: "Added “A” by Y to the end of the queue"))
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.failed"))
        XCTAssertThrowsError(try mode(.failed("x", exchange: Self.ex)).inspect()
            .find(viewWithAccessibilityIdentifier: "ask.action.0"), "nothing ran: nothing more")
    }

    /// A result message that says something other than the reply keeps the row.
    func test_loneRanFalseWhenMessageDiffersFromReply() {
        let exchange = AskExchange(text: "x", trail: AskTrail(), reply: "Queued it.")
        XCTAssertTrue(AskExchangeView.loneRan(AskResult(status: .done, message: "Queued it.",
                                                        actions: [Self.queuedCrescent]), exchange: exchange))
        XCTAssertFalse(AskExchangeView.loneRan(AskResult(status: .done, message: "Something else.",
                                                         actions: [Self.queuedCrescent]), exchange: exchange))
    }

    func test_planLimit() throws {
        let view = try mode(.failed(AskWording.text(for: .planLimit), code: .planLimit)).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.failed")
            .find(text: "You’ve hit your ChatGPT plan’s usage limit."))
        let link = try view.find(ViewType.Link.self)
        XCTAssertEqual(try link.url(), URL(string: "https://chatgpt.com/settings/usage"))
        XCTAssertNoThrow(try link.find(text: "View ChatGPT usage"))
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.settings"))
    }

    func test_otherFailureHasNoUsageLink() throws {
        let view = try mode(.failed(AskWording.text(for: .network), code: .network)).inspect()
        XCTAssertNoThrow(try view.find(text: "Couldn’t reach OpenAI. Check your connection."))
        XCTAssertThrowsError(try view.find(ViewType.Link.self))
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.settings"))
    }

    /// A failure whose fix is the ChatGPT account offers Settings….
    func test_accountFailureOffersSettings() throws {
        var opened = 0
        let view = try mode(.failed(AskWording.text(for: .notEligible), code: .notEligible),
                            onOpenSettings: { opened += 1 }).inspect()
        let button = try view.find(viewWithAccessibilityIdentifier: "ask.settings")
        XCTAssertNoThrow(try button.find(text: "Settings…"))
        try button.button().tap()
        XCTAssertEqual(opened, 1)
    }

    // MARK: Stop

    /// A Stop button follows the field while an ask runs, and clicking it stops.
    func test_stopShowsWhileAnAskRuns() throws {
        var stops = 0
        let view = try mode(.running(Self.ex), onStop: { stops += 1 }).inspect()
        let stop = try view.find(viewWithAccessibilityIdentifier: "ask.stop").button()
        XCTAssertEqual(try stop.labelView().text().string(), "Stop")
        try stop.tap()
        XCTAssertEqual(stops, 1)
    }

    /// Stop is a small bordered system button, enabled, with a help tag
    /// (centipede-ea1). No shortcut of its own: Escape is routed by
    /// `AskModel.handleEscape`, and a second route would handle it twice.
    func test_stopIsASmallEnabledBorderedButton() throws {
        let stop = try mode(.running(Self.ex)).inspect().find(viewWithAccessibilityIdentifier: "ask.stop")
        XCTAssertTrue(try stop.button().buttonStyle() is BorderedButtonStyle)
        XCTAssertEqual(try stop.controlSize(), .small)
        XCTAssertFalse(stop.isDisabled())
        XCTAssertEqual(try stop.help().string(), "Stop (Esc)")
        // ViewInspector can't read shortcuts, so the source is checked.
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Centipede/Views/Ask/AskModeView.swift"), encoding: .utf8)
        // Only Stop's own code: the file may have other shortcuts.
        let start = try XCTUnwrap(source.range(of: "Button(\"Stop\""))
        // The first line closing at the `if phase.canStop` indent.
        let end = try XCTUnwrap(source.range(of: "\n            }\n", range: start.upperBound..<source.endIndex))
        let stopSource = source[start.lowerBound..<end.upperBound]
        XCTAssertTrue(stopSource.contains(".accessibilityIdentifier(\"ask.stop\")"), "the slice is Stop's")
        XCTAssertFalse(stopSource.contains(".keyboardShortcut("))
    }

    /// Stop sits after the field's box, not inside it, so it doesn't read as
    /// part of a disabled field; the row is as tall running as ready.
    func test_stopIsOutsideTheFieldAndTheComposerKeepsItsHeight() throws {
        for phase in [AskModel.Phase.ready, .running(Self.ex)] {
            let composer = try mode(phase).inspect().find(viewWithAccessibilityIdentifier: "ask.composer")
            XCTAssertEqual(try composer.fixedHeight(), 28, "\(phase)")
            let box = try composer.hStack().hStack(0)
            XCTAssertNoThrow(try box.find(viewWithAccessibilityIdentifier: "ask.field"))
            XCTAssertThrowsError(try box.find(viewWithAccessibilityIdentifier: "ask.stop"))
            XCTAssertNoThrow(try box.background().view(AskFieldChrome.self))
            XCTAssertEqual(try box.fixedHeight(), 28)
        }
    }

    /// While an ask runs the field teaches Escape and isn't dimmed
    /// (centipede-edf).
    func test_runningFieldSaysEscToStop() throws {
        let running = try mode(.running(Self.ex)).inspect()
        let field = try running.find(viewWithAccessibilityIdentifier: "ask.field").textField()
        XCTAssertEqual(try field.labelView().text().string(), "Esc to stop")
        XCTAssertThrowsError(try field.opacity(), "never dimmed")
        // Running a confirmed plan: nothing to stop, so no "Esc to stop".
        var confirming = AskTrail()
        confirming.confirming(queue: false)
        XCTAssertEqual(AskModeView.placeholder(for: .running(AskExchange(text: "x", trail: confirming, reply: "r"))),
                       AskModeView.placeholder)
        for phase in [AskModel.Phase.ready, .failed("x")] {
            XCTAssertEqual(AskModeView.placeholder(for: phase), "What should we play?")
        }
        XCTAssertThrowsError(try mode(.ready).inspect().find(viewWithAccessibilityIdentifier: "ask.field").textField()
            .opacity())
    }

    func test_stopHiddenUnlessAnAskRuns() throws {
        var confirming = AskTrail()
        confirming.confirming(queue: false)
        let phases: [AskModel.Phase] = [
            .ready,
            .answered(AskResult(status: .done, message: AskWording.stopped), Self.ex),
            pending(lines: ["Play “A”"], canQueue: false, hasPlay: true),
            .failed("x"),
            .running(AskExchange(text: "x", trail: confirming, reply: "r")),
        ]
        for phase in phases {
            XCTAssertThrowsError(try mode(phase).inspect().find(viewWithAccessibilityIdentifier: "ask.stop"),
                                 "\(phase)")
        }
    }

    /// A stopped ask reads "Stopped." with what ran, never as a failure.
    func test_stoppedAskShowsStoppedAndWhatRan() throws {
        let result = AskResult(status: .done, message: AskWording.stopped,
                               actions: [AskAction(state: .ran, line: "Queue “Crescent” after the current track")])
        let exchange = AskExchange(text: "x", trail: AskTrail(), reply: AskWording.stopped)
        let view = try mode(.answered(result, exchange)).inspect()
        XCTAssertEqual(try view.find(viewWithAccessibilityIdentifier: "ask.reply").text().string(), AskWording.stopped)
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.note"), "said once")
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.action.0")
            .find(text: "Queued “Crescent” after the current track"))
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.replyCheck"), "no check on Stopped.")
    }

    func test_loneRanFalseForAStoppedAsk() {
        let result = AskResult(status: .done, message: AskWording.stopped,
                               actions: [AskAction(state: .ran, line: "Queue “Crescent” after the current track")])
        let exchange = AskExchange(text: "x", trail: AskTrail(), reply: AskWording.stopped)
        XCTAssertFalse(AskExchangeView.loneRan(result, exchange: exchange))
    }

    /// After Play: the reply stays above "Playing…" while the confirm runs.
    func test_runningAfterConfirmKeepsReply() throws {
        var trail = Self.searchedTrail()
        trail.confirming(queue: false)
        let exchange = AskExchange(text: "play crescent", trail: trail, reply: "Here's Crescent.")
        let view = try mode(.running(exchange)).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.bubble").find(text: "play crescent"))
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.step.0").find(text: "Searched Roon"))
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.reply").find(text: "Here's Crescent."))
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.current").find(text: "Playing…"))
    }

    /// After Play on a plan whose reply only echoed the ask, the echo stays hidden.
    func test_runningAfterConfirmHidesEchoReply() throws {
        var trail = Self.searchedTrail()
        trail.confirming(queue: false)
        let exchange = AskExchange(text: "Play a long evening of Coltrane", trail: trail,
                                   reply: "A long evening of Coltrane.")
        let view = try mode(.running(exchange)).inspect()
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.reply"))
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.current"))
    }

    /// The exchange ends in a bottom anchor it keeps scrolled to, so the
    /// newest step, reply or plan buttons show past 320 pt.
    func test_exchangeHasBottomAnchor() throws {
        let view = try mode(pending(lines: ["Play “Crescent” now"], canQueue: true, hasPlay: true)).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: AskModeView.bottomAnchorID))
    }

    /// An expired session's failure stays in Ask mode (with Settings…),
    /// though the pill has gone with the sign-in.
    func test_signInFailureShowsInAskMode() async throws {
        let (view, ask) = dropdown(signedIn: true)
        ask.attach(ExpiredSessionServing())
        ask.enterAskMode()
        ask.draft = "x"
        ask.submit(zone: nil)
        await ask.work?.value
        XCTAssertFalse(ask.signedIn)
        XCTAssertTrue(ask.inAskMode)
        let inspected = try view.inspect()
        XCTAssertNoThrow(try inspected.find(viewWithAccessibilityIdentifier: "ask.mode"))
        XCTAssertNoThrow(try inspected.find(viewWithAccessibilityIdentifier: "ask.settings"))
        XCTAssertThrowsError(try inspected.find(viewWithAccessibilityIdentifier: "ask.pill"))
    }

    // MARK: Eligibility

    /// Ask mode needs a zone on screen.
    func test_askEligible() {
        let z = Self.zone(playing: true)
        let cases: [(Player.State, Zone?, Bool, String)] = [
            (.playing(z), nil, true, "playing"),
            (.idle(z), nil, true, "idle"),
            (.reconnecting, z, true, "reconnecting with a zone"),
            (.reconnecting, nil, false, "reconnecting without a zone"),
            (.away, z, false, "away"),
            (.searching, z, false, "searching"),
            (.noZones, z, false, "no zones"),
            (.awaitingPairing, z, false, "pairing"),
            (.zoneUnavailable(zoneName: "Office", available: [z]), z, false, "zone unavailable"),
            (.failed("x"), z, false, "failed"),
            (.localNetworkBlocked, z, false, "local network blocked"),
        ]
        for (state, shown, eligible, name) in cases {
            XCTAssertEqual(AppModel.askEligible(state, displayZone: { shown }), eligible, name)
        }
    }

    // MARK: The strip and the player

    func test_stripPlaying() throws {
        var toggles = 0
        let view = try NowPlayingStrip(zone: Self.zone(playing: true), artwork: nil, onTogglePlay: { toggles += 1 })
            .inspect()
        XCTAssertNoThrow(try view.find(text: "Roygbiv"))
        XCTAssertNoThrow(try view.find(text: "Boards of Canada"))
        try view.find(viewWithAccessibilityIdentifier: "ask.strip.playPause").button().tap()
        XCTAssertEqual(toggles, 1)
    }

    func test_stripIdle() throws {
        let view = try NowPlayingStrip(zone: Self.zone(playing: false), artwork: nil, onTogglePlay: {}).inspect()
        XCTAssertNoThrow(try view.find(text: "Nothing playing"))
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.strip.playPause"))
    }
}
