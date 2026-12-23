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
                      onConfirm: @escaping (AskChoice) -> Void = { _ in }, onDone: @escaping () -> Void = {},
                      onOpenSettings: @escaping () -> Void = {}) -> AskModeView {
        AskModeView(
            strip: NowPlayingStrip(zone: Self.zone(playing: true), artwork: nil, onTogglePlay: {}),
            phase: phase, draft: .constant(""), confirming: confirming, confirmNote: confirmNote,
            onConfirm: onConfirm, onDone: onDone, onOpenSettings: onOpenSettings,
            footer: PopoverFooter(zoneName: "Office")
        )
    }

    private func pending(lines: [String], canQueue: Bool, hasPlay: Bool) -> AskModel.Phase {
        .pending(AskResult(status: .needsConfirmation,
                           pending: AskPending(id: "p", lines: lines, canQueue: canQueue, expiresInSec: 120,
                                               hasPlay: hasPlay)), Self.ex)
    }

    private static let ex = AskExchange(text: "x", trail: AskTrail(), reply: nil)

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
        XCTAssertNoThrow(try inAsk.find(viewWithAccessibilityIdentifier: "ask.mode"))
        XCTAssertThrowsError(try inAsk.find(viewWithAccessibilityIdentifier: "transport.playPause"), "the player hides")
        XCTAssertThrowsError(try inAsk.find(viewWithAccessibilityIdentifier: "trackList.title"), "the list hides")
    }

    // MARK: Ask mode screens

    func test_readyShowsPromptAndExamples() throws {
        let view = try mode(.ready).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.ready"))
        XCTAssertNoThrow(try view.find(text: "What should we play?"))
        XCTAssertNoThrow(try view.find(text: "“queue something calmer”"))
        XCTAssertNoThrow(try view.find(text: "“play another record by this artist”"))
        let field = try view.find(viewWithAccessibilityIdentifier: "ask.field").textField()
        XCTAssertEqual(try field.labelView().text().string(), "Ask Centipede…")
        XCTAssertFalse(field.isDisabled())
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.strip"))
    }

    func test_runningShowsBubbleStepsAndCurrent() throws {
        let running = AskExchange(text: "queue something calmer", trail: Self.searchedTrail(), reply: nil)
        let view = try mode(.running(running)).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.bubble").find(text: "queue something calmer"))
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.step.0").find(text: "Searching Roon"))
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.current").find(text: "Thinking…"))
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.current")
            .find(viewWithAccessibilityIdentifier: "ask.orb"))
        // Never disabled (centipede-5io); `AskModel.submit` ignores Return here.
        XCTAssertFalse(try view.find(viewWithAccessibilityIdentifier: "ask.field").textField().isDisabled())
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.ready"))
    }

    func test_answeredShowsReplyActionsAndDone() throws {
        var trail = Self.searchedTrail()
        trail.finish()
        let exchange = AskExchange(text: "queue crescent", trail: trail, reply: "Queued it.")
        let result = AskResult(status: .done,
                               actions: [AskAction(state: .ran, line: "Queue “Crescent” after the current track")])
        var dones = 0
        let view = try mode(.answered(result, exchange), onDone: { dones += 1 }).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.bubble"))
        XCTAssertEqual(try view.find(viewWithAccessibilityIdentifier: "ask.reply").text().string(), "Queued it.")
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.action.0")
            .find(text: "Queue “Crescent” after the current track"))
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.current"))
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.note"))
        let done = try view.find(viewWithAccessibilityIdentifier: "ask.done")
        XCTAssertNoThrow(try done.find(text: "Done"))
        try done.button().tap()
        XCTAssertEqual(dones, 1)
        XCTAssertFalse(try view.find(viewWithAccessibilityIdentifier: "ask.field").textField().isDisabled(),
                       "ask again from a result")

        let noneRan = AskResult(status: .done, message: AskWording.noneRan)
        let withNote = try mode(.answered(noneRan, exchange)).inspect()
        XCTAssertEqual(try withNote.find(viewWithAccessibilityIdentifier: "ask.reply").text().string(), "Queued it.")
        XCTAssertEqual(try withNote.find(viewWithAccessibilityIdentifier: "ask.note").text().string(), AskWording.noneRan)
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

    func test_failedHasDone() throws {
        let view = try mode(.failed("x", exchange: AskExchange(text: "play crescent", trail: AskTrail(), reply: nil)))
            .inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.bubble").find(text: "play crescent"))
        XCTAssertNoThrow(try view.find(text: "x"))
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.done"))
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
        XCTAssertNoThrow(try play.find(text: "Play"))
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.queueInstead").find(text: "Queue instead"))
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.cancel").find(text: "Cancel"))
        try play.button().tap()
        try view.find(viewWithAccessibilityIdentifier: "ask.queueInstead").button().tap()
        try view.find(viewWithAccessibilityIdentifier: "ask.cancel").button().tap()
        XCTAssertEqual(chosen, [.run, .queue, .cancel])
        // Never disabled (centipede-5io); `AskModel.submit` ignores Return here.
        XCTAssertFalse(try view.find(viewWithAccessibilityIdentifier: "ask.field").textField().isDisabled())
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
        XCTAssertNoThrow(try ran.find(text: "Queue “Blue” after the current track"))
        XCTAssertNoThrow(try ran.find(ViewType.Image.self, where: { try $0.actualImage().name() == "checkmark.circle" }))
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.planDone.1").find(text: "no output"))
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.planDone.2"), "held steps aren't repeated")
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.action.0")
            .find(text: "Play “Crescent” now, replacing what's playing"))
    }

    func test_pendingWithoutQueue() throws {
        let view = try mode(pending(lines: ["Skip to the next track"], canQueue: false, hasPlay: false)).inspect()
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.queueInstead"))
        let primary = try view.find(viewWithAccessibilityIdentifier: "ask.play")
        XCTAssertNoThrow(try primary.find(text: "Continue"))
        XCTAssertThrowsError(try primary.find(text: "Play"))
    }

    /// Decision 20: a held play that can't be queued instead (radio) still reads Play.
    func test_pendingPlayWithoutQueueReadsPlay() throws {
        let view = try mode(pending(lines: ["Start radio from “Crescent”"], canQueue: false, hasPlay: true)).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.play").find(text: "Play"))
    }

    /// The label comes from `has_play`, not from the wording of the lines.
    func test_primaryLabelFollowsHasPlay() throws {
        XCTAssertEqual(AskExchangeView.primaryLabel(hasPlay: true), "Play")
        XCTAssertEqual(AskExchangeView.primaryLabel(hasPlay: false), "Continue")
        let view = try mode(pending(lines: ["Play “Crescent”"], canQueue: false, hasPlay: false)).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.play").find(text: "Continue"))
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

    func test_planLimit() throws {
        let view = try mode(.failed(AskWording.text(for: .planLimit), code: .planLimit)).inspect()
        XCTAssertNoThrow(try view.find(text: "You've hit your ChatGPT plan's usage limit."))
        let link = try view.find(ViewType.Link.self)
        XCTAssertEqual(try link.url(), URL(string: "https://chatgpt.com/settings/usage"))
        XCTAssertNoThrow(try link.find(text: "Usage"))
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.settings"))
    }

    func test_otherFailureHasNoUsageLink() throws {
        let view = try mode(.failed(AskWording.text(for: .network), code: .network)).inspect()
        XCTAssertNoThrow(try view.find(text: "Couldn't reach OpenAI. Check your connection."))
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

    /// After Play: the reply stays above "Playing…" while the confirm runs.
    func test_runningAfterConfirmKeepsReply() throws {
        var trail = Self.searchedTrail()
        trail.confirming(queue: false)
        let exchange = AskExchange(text: "play crescent", trail: trail, reply: "Here's Crescent.")
        let view = try mode(.running(exchange)).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.bubble").find(text: "play crescent"))
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.step.0").find(text: "Searching Roon"))
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.reply").find(text: "Here's Crescent."))
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.current").find(text: "Playing…"))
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
