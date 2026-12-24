import Foundation
import os
import CentipedeCore
import CentipedeHub
import RoonKit

private let log = Logger(subsystem: CentipedeLog.subsystem, category: "ask")

/// Plays picks through the hub's search-and-play, in a time budget. A pick
/// that fails is reported and the rest still run.
enum AskPickRunner {
    /// Run order: as given, except that each run of consecutive `queue_next`
    /// picks goes in reverse, so they end up in the queue in the given order.
    static func order(_ picks: [AskPick]) -> [Int] {
        var out: [Int] = []
        var group: [Int] = []
        for (i, pick) in picks.enumerated() {
            if pick.action == .queueNext {
                group.append(i)
            } else {
                out += group.reversed(); group = []
                out.append(i)
            }
        }
        return out + group.reversed()
    }

    /// Actions in the picks' own order. The query is the pick's exact title
    /// (the artist's name for an artist pick): RoonKit matches an exact title
    /// first, where "Artist Album" could play the artist. The kind and artist
    /// go along (see `request`). When Roon's match names an artist that isn't
    /// the pick's, the action says so.
    static func run(
        _ picks: [AskPick], zone: String, hub: any HubAPI, planTime: Duration, replacing: Bool
    ) async -> [AskAction] {
        await runReporting(picks, zone: zone, hub: hub, planTime: planTime, replacing: replacing).actions
    }

    /// As `run`, and whether a stop (cancelling the caller) cut the run
    /// short. A cancel that comes after the run ended isn't a stop.
    static func runReporting(
        _ picks: [AskPick], zone: String, hub: any HubAPI, planTime: Duration, replacing: Bool
    ) async -> (actions: [AskAction], stopped: Bool) {
        let make = { (i: Int, state: AskActionState, detail: String?) in
            AskActionLine.action(picks[i], replacing: replacing && i == 0, state: state, detail: detail)
        }
        let started = ContinuousClock.now
        defer {
            let ms = (ContinuousClock.now - started).milliseconds
            log.info("ask picks ran: count=\(picks.count, privacy: .public) ms=\(ms, privacy: .public)")
        }

        // Stopped before anything was sent: nothing runs.
        let stopped = { (picks.indices.map { make($0, .dropped, AskWording.stopped) }, true) }
        if Task.isCancelled { return stopped() }
        do {
            guard try await hub.zones().contains(where: { $0.id == zone }) else {
                log.info("ask picks: the zone is gone")
                return (picks.indices.map { make($0, .failed, "zone is gone") }, false)
            }
        } catch {
            if Task.isCancelled { return stopped() }
            log.error("ask picks: couldn't read the zones")
            return (picks.indices.map { make($0, .failed, "couldn't read the zones") }, false)
        }

        let progress = StepProgress(count: picks.count)
        // Raced in unstructured tasks, so a hub call that never returns can't
        // hold the result past the budget. Cancelling the caller (Stop) ends
        // the run at once the same way.
        await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                guard progress.onEnd(done) else { return }
                progress.setTimer(Task {
                    do { try await Task.sleep(for: planTime) } catch { return }
                    if progress.end(.outOfTime) { log.info("ask picks: out of time") }
                })
                progress.setWork(Task {
                    for i in order(picks) {
                        if Task.isCancelled { break }
                        let pick = picks[i]
                        // The run may have ended between picks: none may start after it.
                        guard progress.started(i) else { break }
                        do {
                            let result = try await hub.play(request(pick, zone: zone))
                            progress.set(i, make(i, .ran, mismatch(pick, result.search?.matched)))
                        } catch {
                            progress.set(i, AskActionLine.failed(pick, replacing: replacing && i == 0, error: error))
                            log.info("ask picks: a pick failed")
                        }
                    }
                    progress.end(.done)
                })
            }
        } onCancel: {
            if progress.end(.stopped) { log.info("ask picks: stopped") }
        }
        return (progress.actions(make), progress.endedBy == .stopped)
    }

    /// A track, album or artist pick asks Roon for only that kind, by the
    /// pick's artist: nothing plays rather than a row of another kind, or a
    /// cover or tribute. A playlist pick is a plain search-and-play.
    static func request(_ pick: AskPick, zone: String) -> PlayRequest {
        let kind: PlayKind?
        switch pick.kind {
        case .track: kind = .track
        case .album: kind = .album
        case .artist: kind = .artist
        case .playlist: kind = nil
        }
        return PlayRequest(query: pick.title, action: pick.action, zone: zone,
                           artist: kind == nil || kind == .artist ? nil : pick.artist,
                           kind: kind)
    }

    /// For a track or album pick, "Roon matched “T” by S" when Roon's match has a subtitle that doesn't
    /// lead with the pick's artist (RoonKit's `subtitleLeadsWithArtist`: a
    /// cover credits the song's writer after its performers, so containing
    /// the name isn't enough); nil otherwise. S is the subtitle with Roon's
    /// `[[id|Name]]` link markup reduced to the names, cut to the credits
    /// before the pick's artist when it is a later credit of its own. RoonKit's
    /// library match carries no subtitle, so a wrong match there goes unflagged.
    static func mismatch(_ pick: AskPick, _ matched: BrowseItemInfo?) -> String? {
        // Only a track's or album's subtitle credits artists; an artist row's
        // is a count ("12 Albums").
        guard pick.kind == .track || pick.kind == .album else { return nil }
        guard let artist = pick.artist, let matched, let raw = matched.subtitle else { return nil }
        let subtitle = AskOutputTrim.stripMarkup(raw)
        guard !subtitle.isEmpty, !BrowseService.subtitleLeadsWithArtist(raw, artist) else { return nil }
        return "Roon matched “\(AskOutputTrim.stripMarkup(matched.title))” by \(leadCredits(subtitle, before: artist))"
    }

    /// The comma-separated credits of `subtitle` before the first one that is
    /// `artist` (ignoring case), or the whole subtitle when none is or the
    /// first credit is.
    static func leadCredits(_ subtitle: String, before artist: String) -> String {
        let credits = subtitle.components(separatedBy: ", ")
        let wanted = artist.trimmingCharacters(in: .whitespaces)
        guard let i = credits.firstIndex(where: {
            $0.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(wanted) == .orderedSame
        }), i > 0 else { return subtitle }
        return credits[..<i].joined(separator: ", ")
    }
}

/// The plan run's per-step results, shared between the steps, the timer
/// and a stop.
final class StepProgress: @unchecked Sendable {
    /// Why the run ended.
    enum End: Sendable { case done, outOfTime, stopped }

    private struct State {
        var actions: [AskAction?]
        var end: End?
        var waiter: CheckedContinuation<Void, Never>?
        var work: Task<Void, Never>?
        var timer: Task<Void, Never>?
        /// The step whose hub call has been sent and not answered.
        var inFlight: Int?
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(count: Int) {
        lock = OSAllocatedUnfairLock(initialState: State(actions: Array(repeating: nil, count: count)))
    }

    /// How the run ended; nil while it runs.
    var endedBy: End? { lock.withLock { $0.end } }

    /// Marks step `i` as sent, unless the run has already ended (the budget
    /// ran out or it was stopped): then false, and the step must not be
    /// sent, since `actions` reports it dropped. Checked under the lock
    /// `end` takes.
    func started(_ i: Int) -> Bool {
        lock.withLock { s in
            guard s.end == nil else { return false }
            s.inFlight = i
            return true
        }
    }

    /// Ignored once the run has ended (a step that outlives the budget or a stop).
    func set(_ i: Int, _ action: AskAction) {
        lock.withLock { s in
            guard s.end == nil else { return }
            s.actions[i] = action
            if s.inFlight == i { s.inFlight = nil }
        }
    }

    /// `done` is resumed when the run ends. False when it has already ended
    /// (a stop before the run began): `done` was resumed now, and nothing
    /// may start.
    func onEnd(_ done: CheckedContinuation<Void, Never>) -> Bool {
        let ended = lock.withLock { s -> Bool in
            if s.end == nil { s.waiter = done }
            return s.end != nil
        }
        if ended { done.resume() }
        return !ended
    }

    func setWork(_ task: Task<Void, Never>) {
        let ended = lock.withLock { s -> Bool in s.work = task; return s.end != nil }
        if ended { task.cancel() }
    }

    func setTimer(_ task: Task<Void, Never>) {
        let ended = lock.withLock { s -> Bool in s.timer = task; return s.end != nil }
        if ended { task.cancel() }
    }

    /// The first call ends the run: later results are ignored, no step may
    /// start, the work and timer are cancelled and the waiter resumes. True
    /// for the first caller only.
    @discardableResult
    func end(_ why: End) -> Bool {
        let taken = lock.withLock { s -> (CheckedContinuation<Void, Never>?, Task<Void, Never>?, Task<Void, Never>?)? in
            guard s.end == nil else { return nil }
            s.end = why
            defer { s.waiter = nil }
            return (s.waiter, s.work, s.timer)
        }
        guard let taken else { return false }
        if why != .done { taken.1?.cancel() }
        taken.2?.cancel()
        taken.0?.resume()
        return true
    }

    /// After a timeout or a stop: the step whose call was sent is `unsure`
    /// (it may still land); steps never started are `dropped`.
    func actions(_ lines: [String]) -> [AskAction] {
        actions { i, state, detail in AskAction(state: state, line: lines[i], detail: detail) }
    }

    /// As `actions(_ lines:)`, building the missing steps with `make`.
    func actions(_ make: (Int, AskActionState, String?) -> AskAction) -> [AskAction] {
        let (done, inFlight, end) = lock.withLock { s in (s.actions, s.inFlight, s.end) }
        let stopped = end == .stopped
        return done.enumerated().map { i, a in
            if let a { return a }
            if i == inFlight {
                return make(i, .unsure, stopped ? AskWording.stoppedInFlight : AskWording.noAnswerInTime)
            }
            return make(i, .dropped, stopped ? AskWording.stopped : AskWording.outOfTime)
        }
    }
}
