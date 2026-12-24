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

    /// A pick with its title and artist apart (centipede-4a1).
    private func pick(_ state: AskActionState, _ title: String, by artist: String?, lead: String = added,
                      detail: String? = nil) -> AskAction {
        AskAction(state: state, line: "line \(title)", detail: detail, lead: lead,
                  subject: "“\(title)”" + (artist.map { " by \($0)" } ?? ""), title: title, artist: artist)
    }

    private func split(_ index: Int, _ title: String, _ artist: String?, detail: String? = nil) -> AskActionGroup.Row {
        AskActionGroup.Row(index: index, subject: "“\(title)”" + (artist.map { " by \($0)" } ?? ""),
                           detail: detail, title: title, artist: artist)
    }

    /// A row whose artist the lead names: the subject keeps it, the row doesn't.
    private func titled(_ index: Int, _ title: String, by artist: String) -> AskActionGroup.Row {
        AskActionGroup.Row(index: index, subject: "“\(title)” by \(artist)", detail: nil, title: title, artist: nil)
    }

    /// Rows carry the title and artist apart, for two tones.
    func test_rowsCarryTitleAndArtist() {
        let groups = AskActionGroup.groups([pick(.ran, "A", by: "X"), pick(.ran, "B", by: "Z"), pick(.ran, "C", by: nil)])
        XCTAssertEqual(groups, [.list(state: .ran, lead: "Added 3 to the end of the queue",
                                      rows: [split(0, "A", "X"), split(1, "B", "Z"), split(2, "C", nil)])])
    }

    /// One artist across a group is said once, in the lead, from the same
    /// builder as the count; the rows list titles only.
    func test_sharedArtistSaidOnceInTheLead() {
        let coltrane = "John Coltrane"
        XCTAssertEqual(AskActionGroup.groups((0..<2).map { pick(.ran, "T\($0)", by: coltrane) }),
                       [.list(state: .ran, lead: "Added 2 by John Coltrane to the end of the queue",
                              rows: [titled(0, "T0", by: coltrane), titled(1, "T1", by: coltrane)])])
        XCTAssertEqual(AskActionGroup.groups((0..<24).map {
            pick(.pending, "T\($0)", by: coltrane, lead: "Add to the end of the queue")
        }), [.list(state: .pending, lead: "Add 24 by John Coltrane to the end of the queue",
                   rows: (0..<24).map { titled($0, "T\($0)", by: coltrane) })])
        XCTAssertEqual(AskActionGroup.groups((0..<2).map {
            pick(.dropped, "T\($0)", by: "X", lead: "Add to the end of the queue")
        }), [.list(state: .dropped, lead: "2 by X not added to the end of the queue",
                   rows: [titled(0, "T0", by: "X"), titled(1, "T1", by: "X")])])
        let misses = (0..<2).map { pick(.failed, "T\($0)", by: "X", lead: AskActionLine.notFoundLead) }
        XCTAssertEqual(AskActionGroup.groups(misses),
                       [.list(state: .failed, lead: "2 by X not found", rows: [titled(0, "T0", by: "X"), titled(1, "T1", by: "X")])])
        // A lead that ends on its object can't take it: the rows keep the artist.
        XCTAssertEqual(AskActionGroup.groups((0..<2).map { pick(.ran, "T\($0)", by: "X", lead: "Started radio from") }),
                       [.list(state: .ran, lead: "Started radio from", rows: [split(0, "T0", "X"), split(1, "T1", "X")])])
        // Two artists, or one row missing it: each row keeps its own.
        XCTAssertEqual(AskActionGroup.groups([pick(.ran, "A", by: "X"), pick(.ran, "B", by: nil)]),
                       [.list(state: .ran, lead: "Added 2 to the end of the queue",
                              rows: [split(0, "A", "X"), split(1, "B", nil)])])
        // A lone miss keeps its artist on its row.
        XCTAssertEqual(AskActionGroup.groups([pick(.failed, "A", by: "X", lead: AskActionLine.notFoundLead)]),
                       [.list(state: .failed, lead: "1 not found", rows: [split(0, "A", "X")])])
    }

    /// A lone line is a sentence: it keeps the quotes and "by".
    func test_loneLineKeepsQuotes() {
        let lone = pick(.ran, "Q", by: "A", lead: "Queued after the current track")
        XCTAssertEqual(AskActionGroup.groups([lone]), [.line(index: 0, lone)])
        XCTAssertEqual(AskActionGroup.text(lone), "Queued after the current track: “Q” by A")
    }

    /// Plan parts carry the title and artist through.
    func test_planActionsCarryTitleAndArtist() {
        let parts = [AskLineParts(lead: "Add to the end of the queue", subject: "“A” by Y", title: "A", artist: "Y")]
        let plan = AskPending(id: "p", lines: ["Add “A” by Y to the end of the queue"], canQueue: false,
                              expiresInSec: 120, parts: parts)
        let action = AskActionGroup.planActions(plan)[0]
        XCTAssertEqual(action.title, "A")
        XCTAssertEqual(action.artist, "Y")
    }

    // MARK: The honest first line (centipede-8eu)

    private func notFound(_ title: String) -> AskAction {
        pick(.failed, title, by: "X", lead: AskActionLine.notFoundLead)
    }

    func test_outcomeWhenAPickFailed() {
        let actions = [pick(.ran, "A", by: "X"), notFound("B"), pick(.ran, "C", by: "Z")]
        XCTAssertEqual(AskActionGroup.outcome(actions), "Added 2 of 3 to the end of the queue.")
        // Ran picks under different leads: "Done N of M".
        let mixed = [pick(.ran, "A", by: "X", lead: "Queued after the current track"), pick(.ran, "B", by: "X"),
                     notFound("C")]
        XCTAssertEqual(AskActionGroup.outcome(mixed), "Done 2 of 3.")
        // A lead that can't take the count: "Done".
        XCTAssertEqual(AskActionGroup.outcome([pick(.ran, "A", by: "X", lead: "Started radio from"), notFound("C")]),
                       "Done 1 of 2.")
    }

    /// A pick failed and none ran: our own "None of the steps ran.", never "Done 0 of N".
    func test_outcomeWhenNothingRan() {
        XCTAssertEqual(AskActionGroup.outcome([notFound("A"), notFound("B")]), AskWording.noneRan)
        XCTAssertEqual(AskActionGroup.outcome([notFound("A")]), AskWording.noneRan, "a lone miss")
        XCTAssertEqual(AskActionGroup.outcome([notFound("A"), pick(.dropped, "B", by: "X", lead: "Start radio from")]),
                       AskWording.noneRan)
    }

    /// A definite miss beside a pick that may still land, nothing ran: not
    /// "None of the steps ran." while the unsure line says it may still
    /// happen, but "Done 0 of N." (centipede-2yy).
    func test_outcomeWithAnUnsurePickAndNothingRan() {
        let unsure = pick(.unsure, "F", by: nil, lead: "Add to the end of the queue", detail: AskWording.stoppedInFlight)
        XCTAssertEqual(AskActionGroup.outcome([notFound("A"), unsure]), "Done 0 of 2.")
        XCTAssertEqual(AskActionGroup.outcome([unsure, notFound("A"), notFound("B")]), "Done 0 of 3.")
        // An older hub's in-flight failure is unsure too.
        let old = pick(.failed, "F", by: nil, lead: "Add to the end of the queue", detail: AskWording.noAnswerInTime)
        XCTAssertEqual(AskActionGroup.outcome([notFound("A"), old]), "Done 0 of 2.")
        // The kit's `noneRan` (the CLI's exit code) is as before: a real failure.
        XCTAssertTrue([notFound("A"), unsure].noneRan)
    }

    /// A failure that may still land (stopped mid-call, no answer in time)
    /// isn't a miss: only definite failures build the line.
    func test_mayStillLandIsNotAMiss() {
        let inFlight = { (detail: String) in
            AskAction(state: .failed, line: "l", detail: detail, lead: "Add to the end of the queue",
                      subject: "“F”", title: "F")
        }
        for detail in [AskWording.stoppedInFlight, AskWording.noAnswerInTime] {
            XCTAssertNil(AskActionGroup.outcome([inFlight(detail)]), detail)
            XCTAssertNil(AskActionGroup.outcome([pick(.ran, "A", by: "X"), inFlight(detail)]), detail)
            XCTAssertEqual(AskActionGroup.outcome([pick(.ran, "A", by: "X"), notFound("B"), inFlight(detail)]),
                           "Added 1 of 3 to the end of the queue.", detail)
        }
        XCTAssertTrue(AskActionGroup.mayStillLand(inFlight(AskWording.stoppedInFlight)))
        XCTAssertFalse(AskActionGroup.mayStillLand(notFound("B")))
    }

    /// centipede-62j: the hub says `unsure` for a pick that may still land;
    /// an older hub's `failed` with the in-flight wording reads the same.
    func test_unsureIsNotAMiss() {
        let unsure = pick(.unsure, "F", by: nil, lead: "Add to the end of the queue", detail: AskWording.stoppedInFlight)
        XCTAssertTrue(AskActionGroup.mayStillLand(unsure))
        XCTAssertNil(AskActionGroup.outcome([unsure]))
        XCTAssertNil(AskActionGroup.outcome([pick(.ran, "A", by: "X"), unsure]))
        XCTAssertEqual(AskActionGroup.outcome([pick(.ran, "A", by: "X"), notFound("B"), unsure]),
                       "Added 1 of 3 to the end of the queue.")
        // Whatever the detail says, the state decides.
        XCTAssertTrue(AskActionGroup.mayStillLand(pick(.unsure, "G", by: nil, detail: "anything")))
        XCTAssertFalse(AskActionGroup.mayStillLand(pick(.failed, "G", by: nil, detail: "Roon said no")))
    }

    /// An older hub's in-flight `failed` is read as `unsure`, in one place.
    func test_olderHubsInFlightFailureReadsAsUnsure() {
        for detail in [AskWording.stoppedInFlight, AskWording.noAnswerInTime] {
            let old = pick(.failed, "F", by: nil, detail: detail)
            XCTAssertEqual(AskActionGroup.normalized(old), pick(.unsure, "F", by: nil, detail: detail), detail)
        }
        let miss = notFound("B")
        XCTAssertEqual(AskActionGroup.normalized(miss), miss)
        let ranOne = pick(.ran, "A", by: "X", detail: AskWording.stoppedInFlight)
        XCTAssertEqual(AskActionGroup.normalized(ranOne), ranOne, "only a failure is reread")
    }

    /// With no built line too, a pick that may still land isn't listed as
    /// one that didn't run: it is its own line, after the misses.
    func test_groupsKeepUnsureOutOfTheMisses() {
        let unsure = pick(.unsure, "F", by: nil, lead: "Add to the end of the queue", detail: AskWording.noAnswerInTime)
        XCTAssertEqual(AskActionGroup.groups([ran("A"), unsure]), [.line(index: 0, ran("A")), .line(index: 1, unsure)])
        XCTAssertEqual(AskActionGroup.groups([unsure, ran("A"), ran("B")]), [
            .list(state: .ran, lead: "Added 2 to the end of the queue", rows: [row(1, "A"), row(2, "B")]),
            .line(index: 0, unsure),
        ])
        let old = pick(.failed, "F", by: nil, lead: "Add to the end of the queue", detail: AskWording.noAnswerInTime)
        XCTAssertEqual(AskActionGroup.groups([ran("A"), old]), [.line(index: 0, ran("A")), .line(index: 1, unsure)],
                       "an older hub’s reads the same")
    }

    /// Drops alone (Cancel, Queue instead dropping a radio pick) never build a line.
    func test_noOutcomeForDropsAlone() {
        let cancelled = (0..<3).map { pick(.dropped, "T\($0)", by: "X", lead: "Add to the end of the queue") }
        XCTAssertNil(AskActionGroup.outcome(cancelled))
        let queuedInstead = [pick(.ran, "A", by: "X"), pick(.ran, "B", by: "X"),
                             pick(.dropped, "R", by: "X", lead: "Start radio from")]
        XCTAssertNil(AskActionGroup.outcome(queuedInstead))
        XCTAssertEqual(AskActionGroup.outcome(queuedInstead + [notFound("C")]),
                       "Added 2 of 4 to the end of the queue.", "a failure among drops")
    }

    /// Nothing failed, or only non-pick steps failed: no built line.
    func test_noOutcomeWithoutAFailedPick() {
        XCTAssertNil(AskActionGroup.outcome([pick(.ran, "A", by: "X"), pick(.ran, "B", by: "X")]))
        XCTAssertNil(AskActionGroup.outcome([]))
        let volume = AskAction(state: .failed, line: "Set the volume to 20", detail: "no output")
        XCTAssertNil(AskActionGroup.outcome([pick(.ran, "A", by: "X"), volume]))
        // Non-pick steps aren't counted in M.
        XCTAssertEqual(AskActionGroup.outcome([pick(.ran, "A", by: "X"), volume, notFound("B")]),
                       "Added 1 of 2 to the end of the queue.")
    }

    // MARK: The receipt says it once (centipede-ins)

    /// The built line says what was added and where: the group it describes
    /// loses its lead (its rows sit under the line, artists on the rows), and
    /// the misses' lead is the plain "Not found", no count.
    func test_receiptDropsTheLeadTheSummarySays() {
        let actions = [pick(.ran, "Ballads", by: "John Coltrane"), notFound("Moonlight Sonatas"),
                       pick(.ran, "Kind of Blue", by: "Miles Davis")]
        XCTAssertEqual(AskActionGroup.receipt(actions), [
            .rows(state: .ran, rows: [split(0, "Ballads", "John Coltrane"), split(2, "Kind of Blue", "Miles Davis")]),
            .misses(lead: "Not found", rows: [split(1, "Moonlight Sonatas", "X")]),
        ])
    }

    /// One artist across the rows: the lead that named it is gone, so the rows keep it.
    func test_receiptRowsKeepASharedArtist() {
        let actions = [pick(.ran, "A", by: "Y"), pick(.ran, "B", by: "Y"), notFound("C"), notFound("D")]
        XCTAssertEqual(AskActionGroup.receipt(actions), [
            .rows(state: .ran, rows: [split(0, "A", "Y"), split(1, "B", "Y")]),
            .misses(lead: "Not found", rows: [split(2, "C", "X"), split(3, "D", "X")]),
        ])
    }

    /// A lone pick that ran is a row under the line too, not a sentence.
    func test_receiptLonePickIsARow() {
        XCTAssertEqual(AskActionGroup.receipt([pick(.ran, "A", by: "Y"), notFound("B")]), [
            .rows(state: .ran, rows: [split(0, "A", "Y")]),
            .misses(lead: "Not found", rows: [split(1, "B", "X")]),
        ])
    }

    /// "Done N of M" (mixed leads) describes no group: every lead stays.
    func test_receiptWithMixedLeadsKeepsTheLeads() {
        let queued = pick(.ran, "A", by: "Y", lead: Self.queued)
        let added = pick(.ran, "B", by: "Y")
        XCTAssertEqual(AskActionGroup.receipt([queued, added, notFound("C")]), [
            .line(index: 0, queued), .line(index: 1, added),
            .misses(lead: "Not found", rows: [split(2, "C", "X")]),
        ])
    }

    /// Other failure kinds keep their verb, without the count, and each row its reason.
    func test_receiptDidntRun() {
        let gone = AskAction(state: .failed, line: "Add “G” by Y to the end of the queue", detail: "zone is gone",
                             lead: "Add to the end of the queue", subject: "“G” by Y")
        XCTAssertEqual(AskActionGroup.receipt([ran("A"), miss("X"), gone]), [
            .rows(state: .ran, rows: [row(0, "A")]),
            .misses(lead: "Didn’t run", rows: [row(1, "X", by: false, detail: "Not found"),
                                               row(2, "G", detail: "zone is gone")]),
        ])
    }

    /// Nothing ran: "None of the steps ran.", then the plain misses.
    func test_receiptWhenNothingRan() {
        XCTAssertEqual(AskActionGroup.receipt([notFound("A"), notFound("B")]), [
            .misses(lead: "Not found", rows: [split(0, "A", "X"), split(1, "B", "X")]),
        ])
    }

    /// The described group keeps its lead unless it comes first, right under
    /// the line: rows under another step would read as that step's.
    func test_receiptKeepsTheLeadWhenTheGroupIsntFirst() {
        let volume = AskAction(state: .ran, line: "Set the volume to 20")
        XCTAssertEqual(AskActionGroup.receipt([volume, ran("A"), ran("B"), miss("X")]), [
            .line(index: 0, volume),
            .list(state: .ran, lead: "Added 2 to the end of the queue", rows: [row(1, "A"), row(2, "B")]),
            .misses(lead: "Not found", rows: [row(3, "X", by: false)]),
        ])
    }

    /// A pick that may still land isn't a miss: it stays out of the misses,
    /// its own line with its detail, after them.
    func test_receiptKeepsMayStillLandOutOfTheMisses() {
        let inFlight = AskAction(state: .unsure, line: "l", detail: AskWording.stoppedInFlight,
                                 lead: "Add to the end of the queue", subject: "“F”", title: "F")
        XCTAssertEqual(AskActionGroup.receipt([ran("A"), miss("X"), inFlight]), [
            .rows(state: .ran, rows: [row(0, "A")]),
            .misses(lead: "Not found", rows: [row(1, "X", by: false)]),
            .line(index: 2, inFlight),
        ])
        // An older hub's `failed` with the wording: the same, read as unsure.
        let old = AskAction(state: .failed, line: "l", detail: AskWording.stoppedInFlight,
                            lead: "Add to the end of the queue", subject: "“F”", title: "F")
        XCTAssertEqual(AskActionGroup.receipt([ran("A"), miss("X"), old]),
                       AskActionGroup.receipt([ran("A"), miss("X"), inFlight]))
    }

    /// No built line: the groups as they are.
    func test_receiptWithoutAMissIsTheGroups() {
        let actions = [ran("A"), ran("B")]
        XCTAssertEqual(AskActionGroup.receipt(actions), AskActionGroup.groups(actions))
        let inFlight = AskAction(state: .failed, line: "l", detail: AskWording.stoppedInFlight,
                                 lead: "Add to the end of the queue", subject: "“F”", title: "F")
        XCTAssertEqual(AskActionGroup.receipt([ran("A"), inFlight]), AskActionGroup.groups([ran("A"), inFlight]))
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

    /// A miss among other failures: "N didn’t run", each with its reason.
    func test_mixedFailuresDidntRun() {
        let gone = AskAction(state: .failed, line: "Add “G” by Y to the end of the queue", detail: "zone is gone",
                             lead: "Add to the end of the queue", subject: "“G” by Y")
        let groups = AskActionGroup.groups([ran("A"), miss("X"), gone])
        XCTAssertEqual(groups, [
            .line(index: 0, ran("A")),
            .list(state: .failed, lead: "2 didn’t run", rows: [row(1, "X", by: false, detail: "Not found"),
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

    /// Counts (centipede-8vl): a dropped group says how many too, and that
    /// it wasn't done, number first like "1 not found"; a held plan's
    /// groups say no count (its rows and “and N more” show how many).
    func test_droppedGroupCountedPlanNot() {
        let drop = { (t: String) in
            AskAction(state: .dropped, line: "l", lead: "Add to the end of the queue", subject: "“\(t)” by Y")
        }
        XCTAssertEqual(AskActionGroup.groups([drop("A"), drop("B")]),
                       [.list(state: .dropped, lead: "2 not added to the end of the queue",
                              rows: [row(0, "A"), row(1, "B")])])
        let held = { (t: String) in
            AskAction(state: .pending, line: "l", lead: "Add to the end of the queue", subject: "“\(t)” by Y")
        }
        XCTAssertEqual(AskActionGroup.groups([held("A"), held("B")]),
                       [.list(state: .pending, lead: "Add to the end of the queue", rows: [row(0, "A"), row(1, "B")])])
    }

    /// A dropped (cancelled) pick reads as not done, never as an
    /// instruction: "Not added to the end of the queue: “A” by Y".
    func test_droppedReadsNotDone() {
        let cases = [
            ("Add to the end of the queue", "Not added to the end of the queue"),
            ("Queue after the current track", "Not queued after the current track"),
            ("Play now, replacing what's playing", "Not played"),
            ("Play", "Not played"),
            ("Start radio from", "Radio not started from"),
        ]
        for (lead, notDone) in cases {
            XCTAssertEqual(AskActionGroup.notDone(lead), notDone, lead)
            let lone = AskAction(state: .dropped, line: "l", lead: lead, subject: "“A” by Y")
            XCTAssertEqual(AskActionGroup.text(lone), "\(notDone): “A” by Y", lead)
        }
        XCTAssertNil(AskActionGroup.notDone("Something new"))
        let unknown = AskAction(state: .dropped, line: "l", lead: "Something new", subject: "“A” by Y")
        XCTAssertEqual(AskActionGroup.text(unknown), "Something new: “A” by Y", "an unknown lead stays")
        let queued = { (t: String) in
            AskAction(state: .dropped, line: "l", lead: "Queue after the current track", subject: "“\(t)” by Y")
        }
        XCTAssertEqual(AskActionGroup.groups([queued("A"), queued("B"), queued("C")]),
                       [.list(state: .dropped, lead: "3 not queued after the current track",
                              rows: [row(0, "A"), row(1, "B"), row(2, "C")])])
    }

    // MARK: The plan's cap (centipede-4z0)

    private func longPlan(_ count: Int) -> AskPending {
        let parts = [AskLineParts(lead: "Play now, replacing what's playing", subject: "“P” by Y")]
            + (1..<count).map { AskLineParts(lead: "Add to the end of the queue", subject: "“T\($0)” by Y") }
        let lines = ["Play “P” by Y now, replacing what's playing"]
            + (1..<count).map { "Add “T\($0)” by Y to the end of the queue" }
        return AskPending(id: "p", lines: lines, canQueue: true, expiresInSec: 120, hasPlay: true, parts: parts)
    }

    /// The first 5 pick rows across groups show; a group's lead isn't a row.
    func test_cappedPlan() {
        let groups = AskActionGroup.groups(AskActionGroup.planActions(longPlan(25)))
        let capped = AskActionGroup.capped(groups, to: 5)
        XCTAssertEqual(capped.hidden, 20)
        XCTAssertEqual(capped.groups.count, 2)
        if case .line(0, _) = capped.groups[0] {} else { XCTFail("\(capped.groups[0])") }
        XCTAssertEqual(capped.groups[1], .list(state: .pending, lead: "Add to the end of the queue",
                                               rows: (1...4).map { row($0, "T\($0)") }))

        let short = AskActionGroup.groups(AskActionGroup.planActions(longPlan(5)))
        XCTAssertEqual(AskActionGroup.capped(short, to: 5).groups, short)
        XCTAssertEqual(AskActionGroup.capped(short, to: 5).hidden, 0)

        // Lines alone (older builds): one row each.
        let old = AskPending(id: "p", lines: (0..<7).map { "Line \($0)" }, canQueue: false, expiresInSec: 120)
        let oldCapped = AskActionGroup.capped(AskActionGroup.groups(AskActionGroup.planActions(old)), to: 5)
        XCTAssertEqual(oldCapped.groups.count, 5)
        XCTAssertEqual(oldCapped.hidden, 2)

        // A group cut at the cap is dropped whole when none of its rows fit.
        let six = AskActionGroup.groups(AskActionGroup.planActions(old) + AskActionGroup.planActions(longPlan(3)))
        XCTAssertEqual(AskActionGroup.capped(six, to: 5).groups.count, 5)
        XCTAssertEqual(AskActionGroup.capped(six, to: 5).hidden, 5)
    }
}
