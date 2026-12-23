import Foundation
import CentipedeAsk
import CentipedeHub

/// How the popover lists an ask's actions (centipede-0h7): consecutive picks
/// with the same lead and state say the lead once, then one row per subject;
/// pick failures are gathered at the end; anything without a lead or subject
/// (older data, non-pick steps) is one line as before. A group's lead says
/// how many (centipede-8vl): "Added 2 to the end of the queue", "1 not found".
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
                // A held plan's leads are the plan's to word (a later pass).
                let lead = first.lead ?? ""
                out.append(.list(state: first.state,
                                 lead: first.state == .pending ? lead : AskActionLine.counted(lead, run.count),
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

    /// A lone action's text: "lead: subject" when it has both, so it reads
    /// in the same tense as a group; data without a lead shows `line`, in the
    /// past tense once it ran; a held plan's lines keep `line`.
    static func text(_ action: AskAction) -> String {
        guard action.state != .pending, let lead = action.lead, let subject = action.subject else {
            return action.state == .ran ? AskActionLine.ranLine(action.line) : action.line
        }
        return "\(lead): \(subject)"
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
