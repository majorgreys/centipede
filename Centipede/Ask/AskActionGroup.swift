import Foundation
import CentipedeAsk
import CentipedeHub

/// How the popover lists an ask's actions (centipede-0h7): consecutive picks
/// with the same lead and state say the lead once, then one row per subject;
/// pick failures are gathered at the end; anything without a lead or subject
/// (older data, non-pick steps) is one line as before. A group's lead says
/// how many (centipede-8vl): "Added 2 to the end of the queue", "1 not found",
/// "2 not added to the end of the queue" (dropped); a held plan's doesn't,
/// unless it names the artist. One artist across a list is said once, in
/// the lead (centipede-4a1): "Add 24 by John Coltrane to the end of the
/// queue", and the rows list titles only. Under a built first line
/// (`receipt`, centipede-ins) the receipt says it once: the group the line
/// describes is rows only, and the misses' lead is a plain caption.
enum AskActionGroup: Equatable {
    /// One action, shown from its `line`. `index` is its place in the list.
    case line(index: Int, AskAction)
    /// A lead line, then a row per action.
    case list(state: AskActionState, lead: String, rows: [Row])
    /// Rows with no lead: the picks the built first line already describes
    /// ("Added 2 of 3 to the end of the queue."), right under it.
    case rows(state: AskActionState, rows: [Row])
    /// The misses under a built first line: a plain caption, "Not found" or
    /// "Didn’t run", with no mark or count (one row each is the count).
    case misses(lead: String, rows: [Row])

    struct Row: Equatable {
        /// The action's place in the list it came from.
        let index: Int
        /// "“X” by Y": shown when there is no `title` (older data).
        let subject: String
        let detail: String?
        /// Set in two tones, title then artist (centipede-4a1). `artist` is
        /// nil when the group's lead names it, or the pick has none.
        var title: String? = nil
        var artist: String? = nil
    }

    /// The first line of a finished ask in which a pick failed, built from
    /// the results (centipede-8eu): the model's reply can't be trusted to
    /// admit the miss. "Added 2 of 3 to the end of the queue." when every
    /// pick that ran has the same lead, else "Done 2 of 3."; "None of the
    /// steps ran." when none ran, unless a pick may still land: then "Done 0
    /// of 3.", beside its "may still happen" line (centipede-2yy). Counted
    /// over picks only (actions with a lead and subject). Nil when no pick
    /// definitely failed: drops alone (Cancel, Queue instead dropping a
    /// radio pick) and picks that may still land (`unsure`) keep the reply
    /// or our own message.
    static func outcome(_ actions: [AskAction]) -> String? {
        let picks = actions.map(normalized).filter { $0.lead != nil && $0.subject != nil }
        guard picks.contains(where: { $0.state == .failed }) else { return nil }
        let ran = picks.filter { $0.state == .ran }
        guard !ran.isEmpty || picks.contains(where: { $0.state == .unsure }) else { return AskWording.noneRan }
        let counted = describedLead(actions).flatMap { AskActionLine.counted($0, ran.count, of: picks.count) }
        return counted.map { $0 + "." } ?? AskWording.done(ran.count, of: picks.count)
    }

    /// The lead every pick that ran shares, when the built line can say it
    /// with the count ("Added 2 of 3 …"); nil for mixed leads ("Done 2 of 3.").
    private static func describedLead(_ actions: [AskAction]) -> String? {
        let leads = Set(actions.filter { $0.state == .ran && $0.subject != nil }.compactMap(\.lead))
        guard leads.count == 1, let lead = leads.first, AskActionLine.takesCount(lead) else { return nil }
        return lead
    }

    /// The groups of a finished ask under its built first line (`outcome`),
    /// said once (centipede-ins): the ran picks the line describes lose
    /// their lead and mark when they come first, right under it (rows under
    /// another step would read as that step's), and keep their artists; the
    /// misses' lead is the plain "Not found" or "Didn’t run"; a pick that
    /// may still land is its own line after them. With no built line, `groups`.
    static func receipt(_ actions: [AskAction]) -> [AskActionGroup] {
        guard outcome(actions) != nil else { return groups(actions) }
        return groups(actions, receipt: true, described: describedLead(actions))
    }

    /// A pick whose call was sent but hadn't answered (stopped mid-call, or
    /// no answer in time): it may still happen, so it isn't a miss.
    static func mayStillLand(_ action: AskAction) -> Bool {
        normalized(action).state == .unsure
    }

    /// The action as this build reads it: an older hub sent a pick that may
    /// still land as `failed` with the in-flight wording; that is `unsure`
    /// (centipede-62j). The one place the wording is matched.
    static func normalized(_ action: AskAction) -> AskAction {
        guard action.state == .failed,
              action.detail == AskWording.stoppedInFlight || action.detail == AskWording.noAnswerInTime else {
            return action
        }
        return AskAction(state: .unsure, line: action.line, detail: action.detail, lead: action.lead,
                         subject: action.subject, title: action.title, artist: action.artist)
    }

    static let notFoundLead = AskActionLine.notFoundLead
    static let didntRunLead = "Didn’t run"

    static func groups(_ actions: [AskAction]) -> [AskActionGroup] {
        groups(actions, receipt: false, described: nil)
    }

    private static func groups(_ actions: [AskAction], receipt: Bool, described: String?) -> [AskActionGroup] {
        var out: [AskActionGroup] = []
        var run: [(Int, AskAction)] = []
        var misses: [(Int, AskAction)] = []
        // Picks that may still land aren't misses: each is its own line
        // with its detail, after the misses.
        var unsure: [(Int, AskAction)] = []

        func flush() {
            guard let (i, first) = run.first else { return }
            if out.isEmpty, first.state == .ran, let described, first.lead == described {
                out.append(.rows(state: .ran, rows: run.map { i, a in
                    row(i, a, detail: nonEmpty(a.detail), artistInLead: false)
                }))
            } else if run.count == 1 {
                out.append(.line(index: i, first))
            } else {
                let artist = sharedArtist(run.map(\.1), lead: first.lead ?? "")
                out.append(.list(state: first.state, lead: groupLead(first, count: run.count, artist: artist),
                                 rows: run.map { i, a in
                    row(i, a, detail: nonEmpty(a.detail), artistInLead: artist != nil)
                }))
            }
            run = []
        }

        for (i, action) in actions.map(normalized).enumerated() {
            guard action.lead != nil, action.subject != nil else {
                flush()
                out.append(.line(index: i, action))
                continue
            }
            if action.state == .unsure {
                unsure.append((i, action))
                continue
            }
            if action.state == .failed {
                misses.append((i, action))
                continue
            }
            if let last = run.last?.1, last.lead != action.lead || last.state != action.state { flush() }
            run.append((i, action))
        }
        flush()

        if !misses.isEmpty {
            let allNotFound = misses.allSatisfy { $0.1.lead == notFoundLead }
            let base = allNotFound ? notFoundLead : didntRunLead
            let artist = !receipt && misses.count > 1 ? sharedArtist(misses.map(\.1), lead: base) : nil
            let rows = misses.map { i, a in
                // Why it didn't run, unless the lead already says it.
                let reason = a.lead == notFoundLead ? notFoundLead : (nonEmpty(a.detail) ?? a.lead)
                return row(i, a, detail: reason == base ? nil : reason, artistInLead: artist != nil)
            }
            out.append(receipt ? .misses(lead: base, rows: rows)
                       : .list(state: .failed, lead: "\(misses.count)\(by(artist)) \(base.lowercased())", rows: rows))
        }
        out += unsure.map { .line(index: $0.0, $0.1) }
        return out
    }

    /// A group's lead: a held plan's as planned (its rows and "and N more"
    /// show how many), unless it names the artist ("Add 24 by
    /// John Coltrane to the end of the queue"); a dropped group's as not
    /// done, number first like "1 not found" ("2 by X not added to the end
    /// of the queue"); else counted after the verb ("Added 2 to the end of
    /// the queue"). The artist goes with the count, from the same builder.
    private static func groupLead(_ first: AskAction, count: Int, artist: String?) -> String {
        let lead = first.lead ?? ""
        switch first.state {
        case .pending: return artist == nil ? lead : AskActionLine.counted(lead, count, by: artist)
        case .dropped:
            guard let notDone = notDone(lead) else { return AskActionLine.counted(lead, count, by: artist) }
            return "\(count)\(by(artist)) " + notDone.prefix(1).lowercased() + notDone.dropFirst()
        case .ran, .failed, .unsure: return AskActionLine.counted(lead, count, by: artist)
        }
    }

    /// The one artist every action names, when the lead can take it (not
    /// "Start radio from"); nil for two artists or one missing.
    private static func sharedArtist(_ actions: [AskAction], lead: String) -> String? {
        guard AskActionLine.takesCount(lead), let artist = actions.first?.artist,
              actions.allSatisfy({ $0.title != nil && $0.artist == artist }) else { return nil }
        return artist
    }

    private static func by(_ artist: String?) -> String { artist.map { " by \($0)" } ?? "" }

    private static func row(_ index: Int, _ action: AskAction, detail: String?, artistInLead: Bool) -> Row {
        Row(index: index, subject: action.subject ?? action.line, detail: detail, title: action.title,
            artist: artistInLead ? nil : action.artist)
    }

    /// A planned lead as not done, for a dropped (cancelled) pick, so it
    /// never reads as an instruction: "Add to the end of the queue" → "Not
    /// added to the end of the queue". Nil for a lead it doesn't know.
    static func notDone(_ lead: String) -> String? {
        if lead.hasPrefix("Play") { return "Not played" }
        if lead.hasPrefix("Start radio from") { return "Radio not started from" }
        let past = AskActionLine.ranLine(lead)
        guard past != lead, lead.hasPrefix("Add ") || lead.hasPrefix("Queue ") else { return nil }
        return "Not " + past.prefix(1).lowercased() + past.dropFirst()
    }

    /// A lone action's text: "lead: subject" when it has both, so it reads
    /// in the same tense as a group (a dropped one as not done); data
    /// without a lead shows `line`, in the past tense once it ran; a held
    /// plan's lines keep `line`.
    static func text(_ action: AskAction) -> String {
        guard action.state != .pending, let lead = action.lead, let subject = action.subject else {
            return action.state == .ran ? AskActionLine.ranLine(action.line) : action.line
        }
        if action.state == .dropped, let notDone = notDone(lead) { return "\(notDone): \(subject)" }
        return "\(lead): \(subject)"
    }

    /// The groups with at most `cap` pick rows across them (a lone line is
    /// one row, a list's lead isn't one), for a long plan (centipede-4z0); a
    /// list cut at the cap keeps its lead and the rows that fit. `hidden`:
    /// the rows left out.
    static func capped(_ groups: [AskActionGroup], to cap: Int) -> (groups: [AskActionGroup], hidden: Int) {
        var out: [AskActionGroup] = []
        var shown = 0, hidden = 0
        for group in groups {
            switch group {
            case .line:
                if shown < cap { out.append(group); shown += 1 } else { hidden += 1 }
            case .list(_, _, let rows), .rows(_, let rows), .misses(_, let rows):
                let fit = min(rows.count, max(0, cap - shown))
                if fit > 0 { out.append(group.prefix(fit)) }
                shown += fit
                hidden += rows.count - fit
            }
        }
        return (out, hidden)
    }

    /// The group with its first `count` rows.
    private func prefix(_ count: Int) -> AskActionGroup {
        switch self {
        case .line: return self
        case .list(let state, let lead, let rows): return .list(state: state, lead: lead, rows: Array(rows.prefix(count)))
        case .rows(let state, let rows): return .rows(state: state, rows: Array(rows.prefix(count)))
        case .misses(let lead, let rows): return .misses(lead: lead, rows: Array(rows.prefix(count)))
        }
    }

    /// A held plan's lines as pending actions, split by `parts` when there
    /// is one per line (older builds send `lines` alone).
    static func planActions(_ plan: AskPending) -> [AskAction] {
        let parts = plan.parts.flatMap { $0.count == plan.lines.count ? $0 : nil }
        return plan.lines.enumerated().map { i, line in
            AskAction(state: .pending, line: line, lead: parts?[i].lead, subject: parts?[i].subject,
                      title: parts?[i].title, artist: parts?[i].artist)
        }
    }

    private static func nonEmpty(_ s: String?) -> String? {
        s.flatMap { $0.isEmpty ? nil : $0 }
    }
}
