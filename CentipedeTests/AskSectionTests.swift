import XCTest
import SwiftUI
import ViewInspector
@testable import CentipedeUITestHost  // fixture host (same Centipede/ sources); see project.yml
import CentipedeAsk
import CentipedeHub

@MainActor
final class AskSectionTests: XCTestCase {
    private func section(_ phase: AskModel.Phase, onConfirm: @escaping (AskChoice) -> Void = { _ in },
                         onOpenSettings: @escaping () -> Void = {}, confirming: Bool = false) -> AskSection {
        AskSection(phase: phase, draft: .constant(""), onConfirm: onConfirm, onOpenSettings: onOpenSettings,
                   confirming: confirming)
    }

    private func pending(lines: [String], canQueue: Bool, hasPlay: Bool) -> AskModel.Phase {
        .pending(AskResult(status: .needsConfirmation,
                           pending: AskPending(id: "p", lines: lines, canQueue: canQueue, expiresInSec: 120,
                                               hasPlay: hasPlay)))
    }

    func test_fieldState() throws {
        let view = try section(.field).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.field"))
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.spinner"))
    }

    func test_running() throws {
        let view = try section(.running("put crescent on next")).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.spinner"))
        XCTAssertNoThrow(try view.find(text: "put crescent on next"))
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.field"))
    }

    func test_answered() throws {
        let result = AskResult(status: .done, message: "Queued Crescent.",
                               actions: [AskAction(state: .ran, line: "Queue “Crescent” after the current track")])
        let view = try section(.answered(result)).inspect()
        XCTAssertEqual(try view.find(viewWithAccessibilityIdentifier: "ask.message").text().string(), "Queued Crescent.")
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.action.0")
            .find(text: "Queue “Crescent” after the current track"))
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.dismiss"))
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.field"), "ask again from a result")
    }

    func test_answeredShowsFailedStepDetail() throws {
        let result = AskResult(status: .done, actions: [
            AskAction(state: .failed, line: "Play “Crescent”", detail: "zone is gone"),
        ])
        let view = try section(.answered(result)).inspect()
        XCTAssertNoThrow(try view.find(text: "zone is gone"))
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.message"))
    }

    func test_pendingWithQueue() throws {
        var chosen: [AskChoice] = []
        let view = try section(pending(lines: ["Play “Crescent” now, replacing what's playing"], canQueue: true, hasPlay: true),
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
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.field"))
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
        let view = try section(.pending(result)).inspect()
        let ran = try view.find(viewWithAccessibilityIdentifier: "ask.done.0")
        XCTAssertNoThrow(try ran.find(text: "Queue “Blue” after the current track"))
        XCTAssertNoThrow(try ran.find(ViewType.Image.self, where: { try $0.actualImage().name() == "checkmark.circle" }))
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.done.1").find(text: "no output"))
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.done.2"), "held steps aren't repeated")
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.action.0")
            .find(text: "Play “Crescent” now, replacing what's playing"))
    }

    func test_pendingWithoutQueue() throws {
        let view = try section(pending(lines: ["Skip to the next track"], canQueue: false, hasPlay: false)).inspect()
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.queueInstead"))
        let primary = try view.find(viewWithAccessibilityIdentifier: "ask.play")
        XCTAssertNoThrow(try primary.find(text: "Continue"))
        XCTAssertThrowsError(try primary.find(text: "Play"))
    }

    /// Decision 20: a held play that can't be queued instead (radio) still reads Play.
    func test_pendingPlayWithoutQueueReadsPlay() throws {
        let view = try section(pending(lines: ["Start radio from “Crescent”"], canQueue: false, hasPlay: true)).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.play").find(text: "Play"))
    }

    /// The label comes from `has_play`, not from the wording of the lines.
    func test_primaryLabelFollowsHasPlay() throws {
        XCTAssertEqual(AskSection.primaryLabel(hasPlay: true), "Play")
        XCTAssertEqual(AskSection.primaryLabel(hasPlay: false), "Continue")
        let view = try section(pending(lines: ["Play “Crescent”"], canQueue: false, hasPlay: false)).inspect()
        XCTAssertNoThrow(try view.find(viewWithAccessibilityIdentifier: "ask.play").find(text: "Continue"))
    }

    func test_confirmingDisablesThePlanButtons() throws {
        let phase = pending(lines: ["Play “Crescent”"], canQueue: true, hasPlay: true)
        let busy = try section(phase, confirming: true).inspect()
        for id in ["ask.play", "ask.queueInstead", "ask.cancel"] {
            XCTAssertTrue(try busy.find(viewWithAccessibilityIdentifier: id).button().isDisabled(), id)
        }
        let idle = try section(phase).inspect()
        XCTAssertFalse(try idle.find(viewWithAccessibilityIdentifier: "ask.play").button().isDisabled())
    }

    func test_signedOut() throws {
        var opened = 0
        let view = try section(.signedOut, onOpenSettings: { opened += 1 }).inspect()
        let button = try view.find(viewWithAccessibilityIdentifier: "ask.signIn")
        XCTAssertNoThrow(try button.find(text: "Sign in with ChatGPT in Settings to ask"))
        try button.button().tap()
        XCTAssertEqual(opened, 1)
        XCTAssertThrowsError(try view.find(viewWithAccessibilityIdentifier: "ask.field"))
    }

    func test_planLimit() throws {
        let view = try section(.failed(AskWording.text(for: .planLimit), code: .planLimit)).inspect()
        XCTAssertNoThrow(try view.find(text: "You've hit your ChatGPT plan's usage limit."))
        let link = try view.find(ViewType.Link.self)
        XCTAssertEqual(try link.url(), URL(string: "https://chatgpt.com/settings/usage"))
        XCTAssertNoThrow(try link.find(text: "Usage"))
    }

    func test_otherFailureHasNoUsageLink() throws {
        let view = try section(.failed(AskWording.text(for: .network), code: .network)).inspect()
        XCTAssertNoThrow(try view.find(text: "Couldn't reach OpenAI. Check your connection."))
        XCTAssertThrowsError(try view.find(ViewType.Link.self))
    }
}
