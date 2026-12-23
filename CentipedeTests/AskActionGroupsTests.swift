import XCTest
@testable import CentipedeUITestHost  // fixture host (same Centipede/ sources); see project.yml
import CentipedeAsk
import CentipedeHub

/// centipede-0h7: how the popover gathers an ask's actions into groups.
final class AskActionGroupsTests: XCTestCase {
    private static let added = "Added to the end of the queue"
    private static let queued = "Queued after the current track"

    private func ran(_ title: String, _ lead: String = added, detail: String? = nil) -> AskAction {
        AskAction(state: .ran, line: "line \(title)", detail: detail, lead: lead, subject: "“\(title)” by Y")
    }

    private func miss(_ title: String) -> AskAction {
        AskAction(state: .failed, line: "Add “\(title)” to the end of the queue",
                  detail: "No results for query '\(title)'.", lead: AskActionLine.notFoundLead, subject: "“\(title)”")
    }

    private func row(_ index: Int, _ title: String, by: Bool = true, detail: String? = nil) -> AskActionGroup.Row {
        AskActionGroup.Row(index: index, subject: "“\(title)”" + (by ? " by Y" : ""), detail: detail)
    }

    func test_sameLeadOneGroup() {
        let groups = AskActionGroup.groups([ran("A"), ran("B"), ran("C")])
        XCTAssertEqual(groups, [.list(state: .ran, lead: "Added 3 to the end of the queue",
                                      rows: [row(0, "A"), row(1, "B"), row(2, "C")])])
    }

    func test_mixedLeadsKeepSeparateGroups() {
        let replacing = AskAction(state: .ran, line: "Play “P” by Y now, replacing what's playing",
                                  lead: "Played, replacing what was playing", subject: "“P” by Y")
        let actions = [replacing, ran("A", Self.queued), ran("B", Self.queued), ran("C"), ran("D")]
        XCTAssertEqual(AskActionGroup.groups(actions), [
            .line(index: 0, replacing),
            .list(state: .ran, lead: "Queued 2 after the current track", rows: [row(1, "A"), row(2, "B")]),
            .list(state: .ran, lead: "Added 2 to the end of the queue", rows: [row(3, "C"), row(4, "D")]),
        ])
    }

    /// The same lead in another state is another group.
    func test_stateSplitsGroups() {
        let dropped = AskAction(state: .dropped, line: "l", lead: Self.added, subject: "“B” by Y")
        let groups = AskActionGroup.groups([ran("A"), dropped])
        XCTAssertEqual(groups, [.line(index: 0, ran("A")), .line(index: 1, dropped)])
    }

    func test_missesGatheredAfterSuccesses() {
        let actions = [ran("A"), miss("X"), ran("B"), miss("Z"), ran("C")]
        XCTAssertEqual(AskActionGroup.groups(actions), [
            .list(state: .ran, lead: "Added 3 to the end of the queue", rows: [row(0, "A"), row(2, "B"), row(4, "C")]),
            .list(state: .failed, lead: "2 not found", rows: [row(1, "X", by: false), row(3, "Z", by: false)]),
        ])
    }

    /// A miss among other failures: "N didn't run", each with its reason.
    func test_mixedFailuresDidntRun() {
        let gone = AskAction(state: .failed, line: "Add “G” by Y to the end of the queue", detail: "zone is gone",
                             lead: "Add to the end of the queue", subject: "“G” by Y")
        let groups = AskActionGroup.groups([ran("A"), miss("X"), gone])
        XCTAssertEqual(groups, [
            .line(index: 0, ran("A")),
            .list(state: .failed, lead: "2 didn't run", rows: [row(1, "X", by: false, detail: "Not found"),
                                                                 row(2, "G", detail: "zone is gone")]),
        ])
    }

    /// Older data and non-pick steps have no lead or subject: one line each, in place.
    func test_actionsWithoutLeadRenderAsLines() {
        let old = AskAction(state: .ran, line: "Queue “Crescent” after the current track")
        let failed = AskAction(state: .failed, line: "Set the volume to 20", detail: "no output")
        XCTAssertEqual(AskActionGroup.groups([old, failed, old]),
                       [.line(index: 0, old), .line(index: 1, failed), .line(index: 2, old)])
    }

    func test_ranDetailKeptOnItsRow() {
        let groups = AskActionGroup.groups([ran("A", detail: "Roon matched “A” by Z"), ran("B")])
        XCTAssertEqual(groups, [.list(state: .ran, lead: "Added 2 to the end of the queue",
                                      rows: [row(0, "A", detail: "Roon matched “A” by Z"), row(1, "B")])])
    }

    /// The held plan: from `parts` when they match `lines`, else from `lines`.
    func test_planActions() {
        let parts = [AskLineParts(lead: "Play now, replacing what's playing", subject: "“P” by Y"),
                     AskLineParts(lead: "Add to the end of the queue", subject: "“A” by Y"),
                     AskLineParts(lead: "Add to the end of the queue", subject: "“B” by Y")]
        let lines = ["Play “P” by Y now, replacing what's playing", "Add “A” by Y to the end of the queue",
                     "Add “B” by Y to the end of the queue"]
        let plan = AskPending(id: "p", lines: lines, canQueue: true, expiresInSec: 120, hasPlay: true, parts: parts)
        let groups = AskActionGroup.groups(AskActionGroup.planActions(plan))
        XCTAssertEqual(groups.count, 2)
        if case .line(0, let first) = groups[0] {
            XCTAssertEqual(first.line, lines[0])
        } else { XCTFail("\(groups[0])") }
        XCTAssertEqual(groups[1], .list(state: .pending, lead: "Add to the end of the queue",
                                        rows: [row(1, "A"), row(2, "B")]))

        let old = AskPending(id: "p", lines: lines, canQueue: true, expiresInSec: 120)
        XCTAssertEqual(AskActionGroup.groups(AskActionGroup.planActions(old)).count, 3)
    }

    /// A lone pick reads in the same tense as a group: "lead: subject".
    /// Data without a lead shows `line` (in the past tense once it ran);
    /// the held plan shows `line` as is.
    func test_singleLineText() {
        let queued = AskAction(state: .ran, line: "Queue “Q” by A after the current track",
                               lead: "Queued after the current track", subject: "“Q” by A")
        XCTAssertEqual(AskActionGroup.text(queued), "Queued after the current track: “Q” by A")
        let replacing = AskAction(state: .ran, line: "Play “P” by Y now, replacing what's playing",
                                  lead: "Played, replacing what was playing", subject: "“P” by Y")
        XCTAssertEqual(AskActionGroup.text(replacing), "Played, replacing what was playing: “P” by Y")
        let old = AskAction(state: .ran, line: "Queue “Crescent” after the current track")
        XCTAssertEqual(AskActionGroup.text(old), "Queued “Crescent” after the current track")
        let oldFailed = AskAction(state: .failed, line: "Set the volume to 20", detail: "no output")
        XCTAssertEqual(AskActionGroup.text(oldFailed), "Set the volume to 20", "only what ran turns past tense")
        let held = AskAction(state: .pending, line: "Play “P” by Y now, replacing what's playing",
                             lead: "Play now, replacing what's playing", subject: "“P” by Y")
        XCTAssertEqual(AskActionGroup.text(held), "Play “P” by Y now, replacing what's playing")
    }

    /// Counts (centipede-8vl): a dropped group says how many too; a held
    /// plan's groups are left for the plan's own pass.
    func test_droppedGroupCountedPlanNot() {
        let drop = { (t: String) in
            AskAction(state: .dropped, line: "l", lead: "Add to the end of the queue", subject: "“\(t)” by Y")
        }
        XCTAssertEqual(AskActionGroup.groups([drop("A"), drop("B")]),
                       [.list(state: .dropped, lead: "Add 2 to the end of the queue", rows: [row(0, "A"), row(1, "B")])])
        let held = { (t: String) in
            AskAction(state: .pending, line: "l", lead: "Add to the end of the queue", subject: "“\(t)” by Y")
        }
        XCTAssertEqual(AskActionGroup.groups([held("A"), held("B")]),
                       [.list(state: .pending, lead: "Add to the end of the queue", rows: [row(0, "A"), row(1, "B")])])
    }
}
