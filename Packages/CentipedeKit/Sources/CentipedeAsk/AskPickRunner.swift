import Foundation
import os
import CentipedeCore
import CentipedeHub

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
        let make = { (i: Int, state: AskActionState, detail: String?) in
            AskActionLine.action(picks[i], replacing: replacing && i == 0, state: state, detail: detail)
        }
        let started = ContinuousClock.now
        defer {
            let ms = (ContinuousClock.now - started).milliseconds
            log.info("ask picks ran: count=\(picks.count, privacy: .public) ms=\(ms, privacy: .public)")
        }

        do {
            guard try await hub.zones().contains(where: { $0.id == zone }) else {
                log.info("ask picks: the zone is gone")
                return picks.indices.map { make($0, .failed, "zone is gone") }
            }
        } catch {
            log.error("ask picks: couldn't read the zones")
            return picks.indices.map { make($0, .failed, "couldn't read the zones") }
        }

        let progress = StepProgress(count: picks.count)
        // Raced in unstructured tasks, so a hub call that never returns can't
        // hold the result past the budget.
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let timer = Task {
                do { try await Task.sleep(for: planTime) } catch { return }
                if progress.finish() {
                    progress.cancelWork()
                    log.info("ask picks: out of time")
                    done.resume()
                }
            }
            progress.setWork(Task {
                for i in order(picks) {
                    if Task.isCancelled { break }
                    let pick = picks[i]
                    // The budget may have run out between picks: none may start after `finish()`.
                    guard progress.started(i) else { break }
                    do {
                        let result = try await hub.play(request(pick, zone: zone))
                        progress.set(i, make(i, .ran, mismatch(pick, result.search?.matched)))
                    } catch {
                        progress.set(i, AskActionLine.failed(pick, replacing: replacing && i == 0, error: error))
                        log.info("ask picks: a pick failed")
                    }
                }
                if progress.finish() {
                    timer.cancel()
                    done.resume()
                }
            })
        }
        return progress.actions(make)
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

    /// "Roon matched “T” by S" when Roon's match has a subtitle that doesn't
    /// name the pick's artist (ignoring case); nil otherwise. Roon's
    /// `[[id|Name]]` link markup is reduced to the name. RoonKit's library
    /// match carries no subtitle, so a wrong match there goes unflagged.
    static func mismatch(_ pick: AskPick, _ matched: BrowseItemInfo?) -> String? {
        guard let artist = pick.artist, let matched, let raw = matched.subtitle else { return nil }
        let subtitle = AskOutputTrim.stripMarkup(raw)
        guard !subtitle.isEmpty, subtitle.range(of: artist, options: .caseInsensitive) == nil else { return nil }
        return "Roon matched “\(AskOutputTrim.stripMarkup(matched.title))” by \(subtitle)"
    }
}

/// The plan run's per-step results, shared between the steps and the timer.
final class StepProgress: @unchecked Sendable {
    private struct State {
        var actions: [AskAction?]
        var finished = false
        var work: Task<Void, Never>?
        var cancelled = false
        /// The step whose hub call has been sent and not answered.
        var inFlight: Int?
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(count: Int) {
        lock = OSAllocatedUnfairLock(initialState: State(actions: Array(repeating: nil, count: count)))
    }

    /// Marks step `i` as sent, unless the run has already finished (the
    /// budget ran out): then false, and the step must not be sent, since
    /// `actions` reports it dropped. Checked under the lock `finish()` takes.
    func started(_ i: Int) -> Bool {
        lock.withLock { s in
            guard !s.finished else { return false }
            s.inFlight = i
            return true
        }
    }

    /// Ignored once the run has finished (a step that outlives the budget).
    func set(_ i: Int, _ action: AskAction) {
        lock.withLock { s in
            guard !s.finished else { return }
            s.actions[i] = action
            if s.inFlight == i { s.inFlight = nil }
        }
    }

    func setWork(_ task: Task<Void, Never>) {
        let cancel = lock.withLock { s -> Bool in s.work = task; return s.cancelled }
        if cancel { task.cancel() }
    }

    func cancelWork() {
        let task = lock.withLock { s -> Task<Void, Never>? in s.cancelled = true; return s.work }
        task?.cancel()
    }

    /// True for the first caller only.
    func finish() -> Bool {
        lock.withLock { s in
            if s.finished { return false }
            s.finished = true
            return true
        }
    }

    /// After a timeout: the step whose call was sent is `failed` (it may
    /// still land); steps never started are `dropped`.
    func actions(_ lines: [String]) -> [AskAction] {
        actions { i, state, detail in AskAction(state: state, line: lines[i], detail: detail) }
    }

    /// As `actions(_ lines:)`, building the missing steps with `make`.
    func actions(_ make: (Int, AskActionState, String?) -> AskAction) -> [AskAction] {
        let (done, inFlight) = lock.withLock { s in (s.actions, s.inFlight) }
        return done.enumerated().map { i, a in
            if let a { return a }
            if i == inFlight { return make(i, .failed, AskWording.noAnswerInTime) }
            return make(i, .dropped, AskWording.outOfTime)
        }
    }
}
