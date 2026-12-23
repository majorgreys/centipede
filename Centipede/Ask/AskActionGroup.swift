import Foundation
import CentipedeAsk
import CentipedeHub

/// How the popover lists an ask's actions (centipede-0h7): consecutive picks
/// with the same lead and state say the lead once, then one row per subject;
/// pick failures are gathered at the end; anything without a lead or subject
/// (older data, non-pick steps) is one line as before. A group's lead says
/// how many (centipede-8vl): "Added 2 to the end of the queue", "1 not found",
/// "2 not added to the end of the queue" (dropped); a held plan's doesn't.
enum AskActionGroup: Equatable {
    /// One action, shown from its `line`. `index` is its place in the list.
    case line(index: Int, AskAction)
    /// A lead line, then a row per action.
    case list(state: AskActionState, lead: String, rows: [Row])

    struct Row: Equatable {
        /// The action's place in the list it came from.
        let index: Int
        let subject: String
        let detail: String?
    }

    static let notFoundLead = AskActionLine.notFoundLead
    static let didntRunLead = "Didn't run"

    static func groups(_ actions: [AskAction]) -> [AskActionGroup] {
        var out: [AskActionGroup] = []
        var run: [(Int, AskAction)] = []
        var misses: [(Int, AskAction)] = []

        func flush() {
            guard let (i, first) = run.first else { return }
            if run.count == 1 {
                out.append(.line(index: i, first))
            } else {
                out.append(.list(state: first.state, lead: groupLead(first, count: run.count),
                                 rows: run.map { i, a in
                    Row(index: i, subject: a.subject ?? a.line, detail: nonEmpty(a.detail))
                }))
            }
            run = []
        }

        for (i, action) in actions.enumerated() {
            guard action.lead != nil, action.subject != nil else {
                flush()
                out.append(.line(index: i, action))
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
            out.append(.list(state: .failed, lead: "\(misses.count) \(base.lowercased())", rows: misses.map { i, a in
                // Why it didn't run, unless the lead already says it.
                let reason = a.lead == notFoundLead ? notFoundLead : (nonEmpty(a.detail) ?? a.lead)
                return Row(index: i, subject: a.subject ?? a.line, detail: reason == base ? nil : reason)
            }))
        }
        return out
    }

    /// A group's lead: a held plan's as planned (the plan's lead and
    /// summary give the counts); a dropped group's as not done, number first
    /// like "1 not found" ("2 not added to the end of the queue"); else
    /// counted after the verb ("Added 2 to the end of the queue").
    private static func groupLead(_ first: AskAction, count: Int) -> String {
        let lead = first.lead ?? ""
        switch first.state {
        case .pending: return lead
        case .dropped:
            guard let notDone = notDone(lead) else { return AskActionLine.counted(lead, count) }
            return "\(count) " + notDone.prefix(1).lowercased() + notDone.dropFirst()
        case .ran, .failed: return AskActionLine.counted(lead, count)
        }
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
            case .list(let state, let lead, let rows):
                let fit = min(rows.count, max(0, cap - shown))
                if fit > 0 { out.append(.list(state: state, lead: lead, rows: Array(rows.prefix(fit)))) }
                shown += fit
                hidden += rows.count - fit
            }
        }
        return (out, hidden)
    }

    /// A held plan's lines as pending actions, split by `parts` when there
    /// is one per line (older builds send `lines` alone).
    static func planActions(_ plan: AskPending) -> [AskAction] {
        let parts = plan.parts.flatMap { $0.count == plan.lines.count ? $0 : nil }
        return plan.lines.enumerated().map { i, line in
            AskAction(state: .pending, line: line, lead: parts?[i].lead, subject: parts?[i].subject)
        }
    }

    private static func nonEmpty(_ s: String?) -> String? {
        s.flatMap { $0.isEmpty ? nil : $0 }
    }
}
