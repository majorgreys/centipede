import XCTest
import os
import CentipedeCore
import CentipedeHub
@testable import CentipedeAsk

final class AskPickRunnerTests: XCTestCase {
    private var hub: FakeHub!

    override func setUp() { hub = FakeHub() }

    private func pick(_ title: String, _ action: PlayAction, artist: String? = "Kali Malone",
                      kind: AskPickKind = .album) -> AskPick {
        AskPick(kind: kind, title: title, artist: artist, action: action)
    }

    private func run(_ picks: [AskPick], replacing: Bool = false,
                     planTime: Duration = .seconds(30)) async -> [AskAction] {
        await AskPickRunner.run(picks, zone: "z1", hub: hub, planTime: planTime, replacing: replacing)
    }

    func test_queueNextPicksLandInModelOrder() async {
        let actions = await run([pick("A", .playNow), pick("B", .queueNext), pick("C", .queueNext)])
        XCTAssertEqual(hub.calls(.play), [
            "query=A action=play_now zone=z1",
            "query=C action=queue_next zone=z1",
            "query=B action=queue_next zone=z1",
        ])
        XCTAssertEqual(actions.map(\.line), [
            "Play “A” by Kali Malone", "Queue “B” by Kali Malone after the current track",
            "Queue “C” by Kali Malone after the current track",
        ])
        XCTAssertEqual(actions.map(\.state), [.ran, .ran, .ran])
    }

    func test_order() {
        XCTAssertEqual(AskPickRunner.order([pick("A", .playNow), pick("B", .queueNext), pick("C", .queueNext),
                                            pick("D", .addToQueue), pick("E", .queueNext), pick("F", .queueNext)]),
                       [0, 2, 1, 3, 5, 4])
        XCTAssertEqual(AskPickRunner.order([]), [])
    }

    func test_queryIsTitleAlone() async {
        _ = await run([pick("Burning Song", .playNow)])
        XCTAssertEqual(hub.calls(.play), ["query=Burning Song action=play_now zone=z1"])
    }

    func test_pickRunnerSendsKindAndArtist() async {
        _ = await run([
            pick("White Rabbit", .addToQueue, artist: "Jefferson Airplane", kind: .track),
            pick("Music Box", .addToQueue, artist: "Mariah Carey", kind: .album),
            pick("Juan Atkins", .addToQueue, artist: nil, kind: .artist),
            pick("Derrick May", .addToQueue, artist: "Derrick May", kind: .artist),
            pick("Detroit Techno", .addToQueue, artist: "Someone", kind: .playlist),
        ])
        XCTAssertEqual(hub.playRequests.map(\.query), ["White Rabbit", "Music Box", "Juan Atkins", "Derrick May", "Detroit Techno"])
        XCTAssertEqual(hub.playRequests.map(\.kind), [.track, .album, .artist, .artist, nil])
        XCTAssertEqual(hub.playRequests.map(\.artist), ["Jefferson Airplane", "Mariah Carey", nil, nil, nil],
                       "an artist or playlist pick sends no artist")
    }

    func test_noMatchingItemShowsHubMessage() async {
        hub.setPlayFailure("White Rabbit", HubError(.notFound, "No track “White Rabbit” by Jefferson Airplane in Roon"))
        let actions = await run([pick("White Rabbit", .playNow, artist: "Jefferson Airplane", kind: .track)])
        XCTAssertEqual(actions.map(\.state), [.failed])
        XCTAssertEqual(actions.map(\.detail), ["No track “White Rabbit” by Jefferson Airplane in Roon"])
    }

    func test_mismatchedArtistAddsDetail() async {
        hub.setPlayMatch("Burning Song", BrowseItemInfo(title: "Burning Song", subtitle: "Someone Else"))
        let actions = await run([pick("Burning Song", .playNow)])
        XCTAssertEqual(actions, [AskAction(state: .ran, line: "Play “Burning Song” by Kali Malone",
                                           detail: "Roon matched “Burning Song” by Someone Else",
                                           lead: "Played", subject: "“Burning Song” by Kali Malone",
                                           title: "Burning Song", artist: "Kali Malone")])
    }

    func test_mismatchDetailDropsRoonLinkMarkup() async {
        hub.setPlayMatch("Burning Song", BrowseItemInfo(title: "Burning Song", subtitle: "[[5601658|Someone Else]]"))
        let actions = await run([pick("Burning Song", .playNow)])
        XCTAssertEqual(actions[0].detail, "Roon matched “Burning Song” by Someone Else")
    }

    func test_matchingArtistInLinkMarkupHasNoDetail() async {
        hub.setPlayMatch("Burning Song", BrowseItemInfo(title: "Burning Song", subtitle: "[[42|Kali Malone]]"))
        let actions = await run([pick("Burning Song", .playNow)])
        XCTAssertNil(actions[0].detail)
    }

    /// The live bug: Roon's match for Mariah Carey's song was Jonas
    /// Kaufmann's recording, whose subtitle names her as a songwriter.
    func test_coverCreditingTheArtistAsSongwriterAddsDetail() async {
        hub.setPlayMatch("All I Want for Christmas Is You", BrowseItemInfo(
            title: "All I Want for Christmas Is You",
            subtitle: "Jonas Kaufmann, Cologne Studio Big Band, Mariah Carey, Walter Afanasieff"))
        let actions = await run([pick("All I Want for Christmas Is You", .playNow, artist: "Mariah Carey", kind: .track)])
        XCTAssertEqual(actions[0].detail,
                       "Roon matched “All I Want for Christmas Is You” by Jonas Kaufmann, Cologne Studio Big Band")
    }

    func test_artistsOwnRecordingHasNoDetail() async {
        hub.setPlayMatch("All I Want for Christmas Is You", BrowseItemInfo(
            title: "All I Want for Christmas Is You (Original Version)",
            subtitle: "[[77|Mariah Carey]], Walter Afanasieff"))
        let actions = await run([pick("All I Want for Christmas Is You", .playNow, artist: "Mariah Carey", kind: .track)])
        XCTAssertNil(actions[0].detail)
    }

    func test_mismatchNamesWholeSubtitleWhenTheArtistIsNotCredited() {
        let p = pick("All I Want for Christmas Is You", .playNow, artist: "Mariah Carey", kind: .track)
        XCTAssertEqual(AskPickRunner.mismatch(p, BrowseItemInfo(title: "All I Want for Christmas Is You",
                                                                subtitle: "Christmas Music Players, Studio Band")),
                       "Roon matched “All I Want for Christmas Is You” by Christmas Music Players, Studio Band")
    }

    func test_mismatchCutsAtTheArtistOnlyOnACreditBoundary() {
        let p = pick("Song", .playNow, artist: "Carey", kind: .track)
        // "Carey" is inside "Mariah Carey", not a credit of its own: the whole subtitle.
        XCTAssertEqual(AskPickRunner.mismatch(p, BrowseItemInfo(title: "Song", subtitle: "Mariah Carey, Walter Afanasieff")),
                       "Roon matched “Song” by Mariah Carey, Walter Afanasieff")
        let g = pick("Song", .playNow, artist: "Garfunkel", kind: .track)
        XCTAssertEqual(AskPickRunner.mismatch(g, BrowseItemInfo(title: "Song", subtitle: "Simon & Garfunkel")),
                       "Roon matched “Song” by Simon & Garfunkel")
        let m = pick("Song", .playNow, artist: "mariah carey", kind: .track)
        XCTAssertEqual(AskPickRunner.mismatch(m, BrowseItemInfo(title: "Song", subtitle: "Justin Bieber, [[9|Mariah Carey]]")),
                       "Roon matched “Song” by Justin Bieber")
    }

    /// An artist pick's match is the artist, whose subtitle is a count
    /// ("12 Albums"), not a credit: never a note, even with an artist set.
    func test_artistPickHasNoDetail() {
        let p = pick("Radiohead", .playNow, artist: "Radiohead", kind: .artist)
        XCTAssertNil(AskPickRunner.mismatch(p, BrowseItemInfo(title: "Radiohead", subtitle: "12 Albums")))
    }

    func test_albumPickLeadRuleWithSlashCredits() {
        let p = pick("Burning Song", .playNow, artist: "Kali Malone", kind: .album)
        XCTAssertNil(AskPickRunner.mismatch(p, BrowseItemInfo(title: "Burning Song",
                                                             subtitle: "Kali Malone / Stephen O'Malley")))
        XCTAssertEqual(AskPickRunner.mismatch(p, BrowseItemInfo(title: "Burning Song",
                                                               subtitle: "Stephen O'Malley / Kali Malone")),
                       "Roon matched “Burning Song” by Stephen O'Malley / Kali Malone")
    }

    func test_matchingArtistHasNoDetail() async {
        hub.setPlayMatch("Burning Song", BrowseItemInfo(title: "Burning Song", subtitle: "KALI MALONE, Stephen O'Malley"))
        let actions = await run([pick("Burning Song", .playNow)])
        XCTAssertNil(actions[0].detail)
    }

    func test_noArtistOrNoSubtitleHasNoDetail() async {
        let actions = await run([pick("Running", .playNow, artist: nil, kind: .playlist)])
        XCTAssertNil(actions[0].detail)
        let unknown = await run([pick("Kid A", .queueNext, artist: "Radiohead")])
        XCTAssertNil(unknown[0].detail, "Roon gave no subtitle, so there's nothing to compare")
    }

    func test_failedPickDoesNotStopRest() async {
        hub.setPlayFailure("A", HubError(.notFound, "no results"))
        let actions = await run([pick("A", .playNow), pick("B", .addToQueue)])
        XCTAssertEqual(actions.map(\.state), [.failed, .ran])
        XCTAssertEqual(actions[0].detail, "no results")
    }

    func test_zoneGoneFailsAll() async {
        hub.zonesResult = [FakeHub.kitchen]
        let actions = await run([pick("A", .playNow), pick("B", .queueNext)])
        XCTAssertEqual(actions.map(\.state), [.failed, .failed])
        XCTAssertEqual(actions.map(\.detail), ["zone is gone", "zone is gone"])
        XCTAssertEqual(hub.calls(.play), [])
    }

    func test_timeoutMarksInFlightAndDropped() async {
        let gate = Gate()
        hub.setPlayHook { await gate.pass() }
        let actions = await run([pick("A", .playNow), pick("B", .addToQueue)], planTime: .milliseconds(200))
        gate.open()
        XCTAssertEqual(actions.map(\.state), [.unsure, .dropped])
        XCTAssertEqual(actions.map(\.detail), [AskWording.noAnswerInTime, AskWording.outOfTime])
        XCTAssertEqual(hub.calls(.play).count, 1)
    }

    /// Cancelling the run (Stop) ends it at once: what ran stays `ran`, the
    /// pick whose call was sent is `failed` (it may still land), the rest are
    /// `dropped`, and no further pick is sent.
    func test_cancelKeepsRanPicksAndStopsTheRest() async {
        let gate = Gate()
        let count = OSAllocatedUnfairLock(initialState: 0)
        hub.setPlayHook {
            if count.withLock({ n -> Int in n += 1; return n }) == 2 { await gate.pass() }
        }
        let run = Task {
            await self.run([pick("A", .addToQueue), pick("B", .addToQueue), pick("C", .addToQueue)])
        }
        await gate.reached()
        run.cancel()
        let actions = await run.value
        XCTAssertEqual(actions.map(\.state), [.ran, .unsure, .dropped])
        XCTAssertEqual(actions.map(\.detail), [nil, AskWording.stoppedInFlight, AskWording.stopped])
        gate.open()
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(hub.calls(.play).count, 2, "nothing is sent after the stop")
    }

    /// Cancelled before it starts: nothing is sent.
    func test_cancelledBeforeStartSendsNothing() async {
        let run = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await self.run([pick("A", .addToQueue), pick("B", .addToQueue)])
        }
        let actions = await run.value
        XCTAssertEqual(actions.map(\.state), [.dropped, .dropped])
        XCTAssertEqual(actions.map(\.detail), [AskWording.stopped, AskWording.stopped])
        XCTAssertEqual(hub.calls(.play), [])
    }

    func test_stepCannotStartAfterTheRunFinished() {
        let progress = StepProgress(count: 3)
        XCTAssertTrue(progress.started(0))
        progress.set(0, AskAction(state: .ran, line: "a"))
        XCTAssertTrue(progress.started(1))
        XCTAssertTrue(progress.end(.outOfTime))
        XCTAssertFalse(progress.started(2))
        XCTAssertEqual(progress.actions(["a", "b", "c"]), [
            AskAction(state: .ran, line: "a"),
            AskAction(state: .unsure, line: "b", detail: AskWording.noAnswerInTime),
            AskAction(state: .dropped, line: "c", detail: AskWording.outOfTime),
        ])
    }

    func test_lineWording() {
        let line = AskActionLine.line
        XCTAssertEqual(line(pick("A", .playNow), true), "Play “A” by Kali Malone now, replacing what’s playing")
        XCTAssertEqual(line(pick("A", .playNow), false), "Play “A” by Kali Malone")
        XCTAssertEqual(line(pick("A", .queueNext), false), "Queue “A” by Kali Malone after the current track")
        XCTAssertEqual(line(pick("A", .addToQueue), false), "Add “A” by Kali Malone to the end of the queue")
        XCTAssertEqual(line(pick("A", .startRadio), true), "Start radio from “A” by Kali Malone")
        XCTAssertEqual(line(pick("Running", .playNow, artist: nil, kind: .playlist), false), "Play “Running”")
        XCTAssertEqual(line(pick("Kali Malone", .startRadio, artist: nil, kind: .artist), false),
                       "Start radio from “Kali Malone”")
    }

    // MARK: lead and subject (centipede-0h7)

    func test_leadAndSubjectBuilders() {
        typealias L = AskActionLine
        XCTAssertEqual(L.subject(pick("A", .playNow)), "“A” by Kali Malone")
        XCTAssertEqual(L.subject(pick("Running", .playNow, artist: nil, kind: .playlist)), "“Running”")
        // Pending, dropped and failed read as the plan; ran in the past tense.
        XCTAssertEqual(L.lead(.addToQueue, replacing: false, state: .pending), "Add to the end of the queue")
        XCTAssertEqual(L.lead(.addToQueue, replacing: false, state: .ran), "Added to the end of the queue")
        XCTAssertEqual(L.lead(.queueNext, replacing: false, state: .dropped), "Queue after the current track")
        XCTAssertEqual(L.lead(.queueNext, replacing: false, state: .ran), "Queued after the current track")
        XCTAssertEqual(L.lead(.playNow, replacing: false, state: .failed), "Play")
        XCTAssertEqual(L.lead(.playNow, replacing: false, state: .ran), "Played")
        XCTAssertEqual(L.lead(.playNow, replacing: true, state: .pending), "Play now, replacing what’s playing")
        XCTAssertEqual(L.lead(.playNow, replacing: true, state: .ran), "Played, replacing what was playing")
        XCTAssertEqual(L.lead(.startRadio, replacing: false, state: .pending), "Start radio from")
        XCTAssertEqual(L.lead(.startRadio, replacing: true, state: .ran), "Started radio from")

        let a = L.action(pick("A", .addToQueue), replacing: false, state: .ran, detail: "d")
        XCTAssertEqual(a, AskAction(state: .ran, line: "Add “A” by Kali Malone to the end of the queue", detail: "d",
                                    lead: "Added to the end of the queue", subject: "“A” by Kali Malone",
                                    title: "A", artist: "Kali Malone"))
        XCTAssertEqual(L.parts(pick("A", .playNow), replacing: true),
                       AskLineParts(lead: "Play now, replacing what’s playing", subject: "“A” by Kali Malone",
                                    title: "A", artist: "Kali Malone"))
        // No artist (a playlist): the title alone.
        let playlist = L.action(pick("Running", .playNow, artist: nil, kind: .playlist), replacing: false, state: .ran)
        XCTAssertEqual(playlist.title, "Running")
        XCTAssertNil(playlist.artist)
        XCTAssertNil(L.parts(pick("Running", .playNow, artist: nil, kind: .playlist), replacing: false).artist)
    }

    func test_ranPicksCarryLeadAndSubject() async {
        let actions = await run([pick("A", .addToQueue), pick("B", .addToQueue)])
        XCTAssertEqual(actions.map(\.lead), ["Added to the end of the queue", "Added to the end of the queue"])
        XCTAssertEqual(actions.map(\.subject), ["“A” by Kali Malone", "“B” by Kali Malone"])
        // `line` is unchanged, so the CLI and the API read as before.
        XCTAssertEqual(actions.map(\.line), ["Add “A” by Kali Malone to the end of the queue",
                                             "Add “B” by Kali Malone to the end of the queue"])
    }

    /// A pick Roon has no result for is a miss: lead "Not found"; other
    /// failures keep the plan's own lead.
    func test_failedPicksLead() async {
        hub.setPlayFailure("A", HubError(.notFound, "No results for query 'A'."))
        hub.setPlayFailure("B", HubError(.upstreamError, "Roon said no"))
        let actions = await run([pick("A", .addToQueue), pick("B", .addToQueue)])
        XCTAssertEqual(actions.map(\.state), [.failed, .failed])
        XCTAssertEqual(actions.map(\.lead), [AskActionLine.notFoundLead, "Add to the end of the queue"])
        XCTAssertEqual(actions.map(\.subject), ["“A” by Kali Malone", "“B” by Kali Malone"])
        XCTAssertEqual(actions.map(\.title), ["A", "B"])
        XCTAssertEqual(actions.map(\.artist), ["Kali Malone", "Kali Malone"])
        XCTAssertEqual(actions.map(\.detail), ["No results for query 'A'.", "Roon said no"])
    }

    func test_timedOutPicksCarryLeadAndSubject() async {
        let gate = Gate()
        hub.setPlayHook { await gate.pass() }
        let actions = await run([pick("A", .addToQueue), pick("B", .addToQueue)], planTime: .milliseconds(200))
        gate.open()
        XCTAssertEqual(actions.map(\.state), [.unsure, .dropped])
        XCTAssertEqual(actions.map(\.lead), ["Add to the end of the queue", "Add to the end of the queue"])
        XCTAssertEqual(actions.map(\.subject), ["“A” by Kali Malone", "“B” by Kali Malone"])
    }
}
