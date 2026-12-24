import SwiftUI
import CentipedeAsk
import CentipedeHub

// MARK: - AskExchangeView

/// Ask mode's exchange: the ready prompt, or the last ask as a chat bubble
/// with its finished steps and the current step (orb and shimmering line)
/// while it runs; once it has finished, the reply and what it did (no step
/// log), the plan waiting for the user's OK (capped at `AskPlan.rowCap`
/// rows until expanded), or a failure.
/// The plan's buttons are `AskPlanButtons`, which `AskModeView` keeps
/// outside the scrolling exchange.
struct AskExchangeView: View {
    let phase: AskModel.Phase
    /// The playing artist, for the second example.
    var artist: String? = nil
    /// An example row was clicked (`AskModel.submitExample`).
    var onExample: (String) -> Void = { _ in }
    var onOpenSettings: () -> Void = {}
    /// Tests set it; else the environment's Reduce Motion.
    private let reduceMotionOverride: Bool?

    @Environment(\.accessibilityReduceMotion) private var reduceMotionSetting
    private var reduceMotion: Bool { reduceMotionOverride ?? reduceMotionSetting }

    /// The id of the plan whose every row shows ("and N more" clicked); a
    /// new plan starts capped.
    @State private var expandedPlan: String?

    init(phase: AskModel.Phase, artist: String? = nil, onExample: @escaping (String) -> Void = { _ in },
         onOpenSettings: @escaping () -> Void = {}, expandedPlan: String? = nil, reduceMotion: Bool? = nil) {
        self.phase = phase
        self.artist = artist
        self.onExample = onExample
        self.onOpenSettings = onOpenSettings
        self.reduceMotionOverride = reduceMotion
        _expandedPlan = State(initialValue: expandedPlan)
    }

    /// 8 pt down to the field (no rule there) in every phase that shows
    /// it but ready (10, matching its top), and above a waiting plan's
    /// buttons, whose own `AskPlanButtons.verticalPadding` makes about 16
    /// from the last plan row: the buttons belong to the plan.
    static func bottomPadding(for phase: AskModel.Phase) -> CGFloat {
        if case .ready = phase { return 10 }
        return 8
    }

    /// Under the hairline: 10 above the ready screen's examples (as below
    /// them), 12 above the bubble.
    static func topPadding(for phase: AskModel.Phase) -> CGFloat {
        if case .ready = phase { return 10 }
        return 12
    }

    /// Scrolled to the plan top, the lead keeps the exchange's 8 pt below
    /// the edge (see `planLead`).
    static let planTopInset: CGFloat = 8

    static let usageURL = URL(string: "https://chatgpt.com/settings/usage")!

    /// The ready screen's examples: the second names the playing artist
    /// (the first credited one; Roon joins several with " / ").
    static func examples(artist: String?) -> [String] {
        let first = artist?.components(separatedBy: " / ").first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ["Queue something calmer",
                "Play another record by \(first.isEmpty ? "this artist" : first)"]
    }

    /// Neutral: purple means the agent (the orb, the pill), not the user.
    static let bubbleFill = Color.primary.opacity(0.07)
    /// The sent bubble's shape, which the examples share as an outline.
    static let bubbleCornerRadius: CGFloat = 12
    static let bubblePadding = EdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
    /// The examples' outline: something you could say, not yet said.
    static let exampleStroke = Color.primary.opacity(0.12)
    static let exampleStrokeWidth: CGFloat = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, PopoverSize.padding)
        .padding(.top, Self.topPadding(for: phase))
        .padding(.bottom, Self.bottomPadding(for: phase))
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .ready:
            ready
        case .running(let exchange):
            bubble(exchange.text)
            steps(exchange.trail.done)
            // After Play / Queue instead the reply stays above "Playing…"
            // (unless it only echoed the ask: the plan hid it too).
            if let reply = exchange.reply, !reply.isEmpty, !AskPlan.replyEchoesAsk(reply, ask: exchange.text) {
                replyText(reply)
            }
            if let current = exchange.trail.current {
                // The live line wins: 13 pt medium primary, and the only moving orb.
                HStack(spacing: AskActionStyle.gap) {
                    liveMark
                        .askGutter()
                        .accessibilityIdentifier("ask.orb")
                    ShimmerText(current, font: .system(size: 13, weight: .medium))
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("ask.current")
            }
        case .answered(let result, let exchange):
            // Finished: the steps were progress, and progress is over (centipede-yv5).
            bubble(exchange.text)
            let lone = Self.loneRan(result, exchange: exchange)
            if let outcome = Self.outcome(result) {
                // A pick failed: the first line says so, from the results,
                // in place of the model's reply (centipede-8eu); our own
                // message stays under it. The receipt says it once
                // (centipede-ins): picks the line describes sit right under
                // it, at the rows' spacing, and our note ("Stopped.") comes
                // after them, so they don't read as the note's.
                let groups = AskActionGroup.receipt(result.actions)
                if case .rows = groups.first {
                    VStack(alignment: .leading, spacing: AskActionStyle.rowSpacing) {
                        outcomeLine(outcome)
                        groupRows(groups, prefix: "ask.action")
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("ask.receipt")
                    if let note = Self.ownNote(result, outcome: outcome) {
                        noteText(note, onAxis: true)
                    }
                } else {
                    // Here too the note comes after the groups (centipede-62j).
                    outcomeLine(outcome)
                    groupRows(groups, prefix: "ask.action")
                    if let note = Self.ownNote(result, outcome: outcome) {
                        noteText(note, onAxis: true)
                    }
                }
            } else {
                replyAndNote(result: result, exchange: exchange, done: lone, onAxis: true)
                if !lone {
                    actions(result.actions, prefix: "ask.action")
                }
            }
        case .pending(let result, let exchange):
            // No process while it waits (centipede-ini): the search is over,
            // so no step ticks, and no reply that only echoes the ask.
            bubble(exchange.text)
            replyAndNote(result: result, exchange: exchange, hideEcho: true)
            pending(result)
        case .failed(let message, let code, let exchange, let ran):
            // No ticked steps: they would read as partial success (centipede-tbe).
            if let exchange {
                bubble(exchange.text)
            }
            failure(message)
            // What ran before it (a refused Play), past tense as elsewhere.
            if !ran.isEmpty {
                actions(ran, prefix: "ask.action")
            }
            if code == .planLimit {
                Link(Self.usageLinkTitle, destination: Self.usageURL)
                    .font(.system(size: 12))
                    .padding(.leading, AskActionStyle.indent)
            }
            if let code, Self.fixIsInSettings(code) {
                Button("Settings…", action: onOpenSettings)
                    .buttonStyle(.link)
                    .font(.system(size: 12))
                    .padding(.leading, AskActionStyle.indent)
                    .accessibilityIdentifier("ask.settings")
            }
        }
    }

    static let usageLinkTitle = "View ChatGPT usage"

    /// The reply: the exchange's, else the result's message when nothing was published.
    static func reply(_ result: AskResult, _ exchange: AskExchange) -> String? {
        exchange.reply.flatMap { $0.isEmpty ? nil : $0 } ?? result.message.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// One action, it ran, with nothing more to say (no detail, no note), and
    /// a reply to say it: the reply carries the green check and the row goes,
    /// so the same fact isn't on screen twice.
    static func loneRan(_ result: AskResult, exchange: AskExchange) -> Bool {
        guard result.actions.count == 1, let action = result.actions.first, action.state == .ran,
              action.detail?.isEmpty ?? true, let reply = reply(result, exchange) else { return false }
        let message = result.message.flatMap { $0.isEmpty ? nil : $0 }
        // A stopped ask lists what ran: a check on "Stopped." would read as done.
        guard message != AskWording.stopped else { return false }
        return message == nil || message == reply
    }

    /// The built first line when a pick failed (`AskActionGroup.outcome`);
    /// nil otherwise, and the reply shows.
    static func outcome(_ result: AskResult) -> String? {
        AskActionGroup.outcome(result.actions)
    }

    /// Our own result messages, never hidden by the built line.
    static let ownMessages: Set<String> = [AskWording.noneRan, AskWording.stopped]

    /// The result's message under the built line: ours (`ownMessages`) and
    /// not what the line already says; the model's never. Never "None of
    /// the steps ran." beside a pick that may still land (centipede-2yy):
    /// the confirm's message says it whenever one definitely failed.
    static func ownNote(_ result: AskResult, outcome: String) -> String? {
        guard let message = result.message, ownMessages.contains(message), message != outcome else { return nil }
        if message == AskWording.noneRan, result.actions.contains(where: AskActionGroup.mayStillLand) { return nil }
        return message
    }

    /// A failure's heading: its reason, or a generic line when it has none.
    static func failureHeading(_ message: String) -> String {
        message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? genericFailure : message
    }

    static let genericFailure = "Centipede couldn’t run that ask"

    /// Failures the user fixes in Settings → Ask (the ChatGPT account).
    static func fixIsInSettings(_ code: AskErrorCode) -> Bool {
        code == .notSignedIn || code == .notEligible
    }

    // MARK: Pieces

    /// The pulsing orb, or a small spinner under Reduce Motion (a still orb
    /// gives no sign of life).
    @ViewBuilder
    private var liveMark: some View {
        if reduceMotion {
            ProgressView()
                .controlSize(.mini)
                .accessibilityLabel("Working")
        } else {
            AskOrb(size: 9, pulsing: true)
        }
    }

    /// The question is the field's placeholder; these send at once.
    private var ready: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(Self.examples(artist: artist).enumerated()), id: \.offset) { i, example in
                ExampleRow(text: example, id: "ask.example.\(i)") { onExample(example) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ask.ready")
    }

    private func bubble(_ text: String) -> some View {
        HStack {
            Spacer(minLength: 40)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(Self.bubblePadding)
                .background(RoundedRectangle(cornerRadius: Self.bubbleCornerRadius, style: .continuous)
                    .fill(Self.bubbleFill))
                .accessibilityIdentifier("ask.bubble")
        }
    }

    @ViewBuilder
    private func steps(_ lines: [String]) -> some View {
        ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
            HStack(alignment: .firstTextBaseline, spacing: AskActionStyle.gap) {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .askGutter()
                    .accessibilityHidden(true)
                Text(line)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("ask.step.\(i)")
        }
    }

    /// The reply (the exchange's, else the result's message when nothing was
    /// published), then a result message that says something else (e.g.
    /// "None of the steps ran.").
    /// `done`: the reply leads with the ran check (see `loneRan`).
    /// `hideEcho`: a reply that only echoes the ask goes (`AskPlan.replyEchoesAsk`).
    /// `onAxis`: an answered reply, whose text starts on the 20 pt axis with
    /// an empty gutter when it carries no check; its note at the indent.
    @ViewBuilder
    private func replyAndNote(result: AskResult, exchange: AskExchange, done: Bool = false,
                              hideEcho: Bool = false, onAxis: Bool = false) -> some View {
        let message = result.message.flatMap { $0.isEmpty ? nil : $0 }
        let reply = Self.reply(result, exchange)
        let shown = reply.flatMap { hideEcho && AskPlan.replyEchoesAsk($0, ask: exchange.text) ? nil : $0 }
        if let reply = shown {
            if done {
                HStack(alignment: .firstTextBaseline, spacing: AskActionStyle.gap) {
                    Image(systemName: AskActionStyle.ranSymbol)
                        .font(.system(size: 11))
                        .foregroundStyle(AskActionStyle.tint(.ran))
                        .askGutter()
                        .accessibilityLabel(AskActionStyle.label(.ran))
                        .accessibilityIdentifier("ask.replyCheck")
                    replyText(reply)
                }
            } else if onAxis {
                HStack(alignment: .firstTextBaseline, spacing: AskActionStyle.gap) {
                    Color.clear
                        .frame(width: AskActionStyle.gutter, height: 1)
                        .accessibilityHidden(true)
                        .accessibilityIdentifier("ask.replyGutter")
                    replyText(reply)
                }
                .accessibilityIdentifier("ask.replyLine")
            } else {
                replyText(reply)
            }
        }
        if let message, message != reply {
            noteText(message, onAxis: onAxis)
        }
    }

    private func noteText(_ message: String, onAxis: Bool) -> some View {
        Text(message)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, onAxis ? AskActionStyle.indent : 0)
            .accessibilityIdentifier("ask.note")
    }

    /// The reply outranks the action rows under it: 13 pt against 12.
    private func replyText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("ask.reply")
    }

    /// A failure: the filled orange mark and the reason as the heading
    /// (centipede-8eu); the reason is the news, so there is no generic line.
    private func failure(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AskActionStyle.gap) {
            Image(systemName: AskActionStyle.failedSymbol)
                .font(.system(size: 11))
                .foregroundStyle(AskActionStyle.tint(.failed))
                .askGutter()
                .accessibilityLabel(AskActionStyle.label(.failed))
            Text(Self.failureHeading(message))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("ask.failed")
    }

    /// The built first line (`outcome`): its mark in the gutter and its text
    /// on the 20 pt axis, like the reply with its check.
    private func outcomeLine(_ outcome: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AskActionStyle.gap) {
            StateMark(state: .failed)
                .accessibilityIdentifier("ask.outcomeMark")
            Text(outcome)
                .font(.system(size: 13))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("ask.outcome")
    }

    /// The actions in groups (`AskActionGroup`): a shared lead said once,
    /// pick failures gathered at the end. Rows keep `<prefix>.<index>`.
    private func actions(_ list: [AskAction], prefix: String) -> some View {
        groupRows(AskActionGroup.groups(list), prefix: prefix)
    }

    private func groupRows(_ groups: [AskActionGroup], prefix: String) -> some View {
        VStack(alignment: .leading, spacing: AskActionStyle.groupSpacing) {
            ForEach(Array(groups.enumerated()), id: \.offset) { g, group in
                switch group {
                case .line(let i, let action):
                    ActionRow(action: action)
                        .accessibilityIdentifier("\(prefix).\(i)")
                case .list(let state, let lead, let rows):
                    ActionList(state: state, lead: lead, rows: rows, prefix: prefix)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("\(prefix).group.\(g)")
                case .rows(let state, let rows):
                    ActionList(state: state, lead: nil, rows: rows, prefix: prefix)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("\(prefix).group.\(g)")
                case .misses(let lead, let rows):
                    // 8 pt above, against the rows' 2: the two groups part.
                    ActionList(state: .failed, lead: lead, rows: rows, prefix: prefix, plain: true)
                        .padding(.top, g > 0 ? AskActionStyle.missGap - AskActionStyle.groupSpacing : 0)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("\(prefix).group.\(g)")
                }
            }
        }
    }

    @ViewBuilder
    private func pending(_ result: AskResult) -> some View {
        // What already ran (or failed) before the hold, so the user sees it while deciding.
        let done = result.actions.filter { $0.state != .pending }
        if !done.isEmpty {
            actions(done, prefix: "ask.planDone")
        }
        if let plan = result.pending {
            planLead
            let groups = AskActionGroup.groups(AskActionGroup.planActions(plan))
            let expanded = expandedPlan == plan.id
            let capped = AskActionGroup.capped(groups, to: AskPlan.rowCap)
            // "and N more" is one more row: the rows' spacing, not a group 8 pt below.
            VStack(alignment: .leading, spacing: AskActionStyle.rowSpacing) {
                groupRows(expanded ? groups : capped.groups, prefix: "ask.action")
                if capped.hidden > 0 {
                    moreRow(hidden: capped.hidden, expanded: expanded, planID: plan.id)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("ask.plan.rows")
        }
    }

    /// "Waiting for your OK", and nothing under it: the plan's lines say
    /// the counts (centipede-sgj). `AskModeView` scrolls to it (`planTopID`),
    /// so the plan starts at the top; it is the anchor itself, so there is
    /// no second gap above it.
    private var planLead: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(AskPlan.lead)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .accessibilityIdentifier(AskModeView.planTopID)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ask.plan.lead")
        // The anchor reaches `planTopInset` above the lead, so a scroll to
        // it leaves that gap; the negative padding gives the space back to
        // the stack's spacing, so the unscrolled layout is unchanged.
        .padding(.top, Self.planTopInset)
        .id(AskModeView.planTopID)
        .padding(.top, -Self.planTopInset)
    }

    /// "and N more" under a capped plan; "Show less" once expanded.
    private func moreRow(hidden: Int, expanded: Bool, planID: String) -> some View {
        Button {
            expandedPlan = expanded ? nil : planID
        } label: {
            HStack(spacing: 4) {
                Text(expanded ? "Show less" : "and \(hidden) more")
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.leading, AskActionStyle.indent)
        .accessibilityIdentifier("ask.plan.more")
    }

    /// Decision 20: **Play now** when the plan has a play call, else **Go ahead**.
    static func primaryLabel(hasPlay: Bool) -> String {
        hasPlay ? "Play now" : "Go ahead"
    }
}

// MARK: - ActionRow

/// One line of a finished ask (or of the steps that ran before a plan was
/// held): what ran, failed (with why), or was dropped; or a waiting plan's
/// line, which is an action like its list leads: 13 pt (centipede-sgj).
private struct ActionRow: View {
    let action: AskAction

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: AskActionStyle.gap) {
            StateMark(state: action.state)
            VStack(alignment: .leading, spacing: 1) {
                Text(AskActionGroup.text(action))
                    .font(action.state == .pending ? .system(size: 13) : .system(size: 12))
                    .foregroundStyle(AskActionStyle.textStyle(action.state))
                    .strikethrough(action.state == .dropped)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = action.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - StateMark

/// A row's state icon in the shared gutter, or, for a waiting row, the
/// empty gutter (an outlined circle reads as a radio button; the tick
/// arrives here once the row runs).
private struct StateMark: View {
    let state: AskActionState

    var body: some View {
        if let symbol = AskActionStyle.symbol(state) {
            Image(systemName: symbol)
                .font(.system(size: 11))
                .foregroundStyle(AskActionStyle.tint(state))
                .askGutter()
                .accessibilityLabel(AskActionStyle.label(state))
        } else {
            // An element of its own, so the combined row reads
            // "Waiting, Play …" like the other states.
            Color.clear
                .frame(width: AskActionStyle.gutter, height: 1)
                .accessibilityElement()
                .accessibilityLabel(AskActionStyle.label(state))
                .accessibilityIdentifier("ask.mark.empty")
        }
    }
}

// MARK: - ActionList

/// A group of actions sharing a lead: the lead once with the state's icon,
/// then one indented row per subject (with its detail, if any). No lead:
/// the rows the built first line describes (centipede-ins). `plain`: the
/// misses under that line, whose lead is a caption with no mark and whose
/// titles are secondary, so what landed and what didn't differ in tone.
private struct ActionList: View {
    let state: AskActionState
    let lead: String?
    let rows: [AskActionGroup.Row]
    let prefix: String
    var plain = false

    var body: some View {
        VStack(alignment: .leading, spacing: AskActionStyle.rowSpacing) {
            // Done, the lead is a caption (centipede-8eu): the rows are the
            // news. Waiting, it is the action, ranked with the plan's other
            // lines, and the rows are its detail (centipede-sgj). Plain: the
            // misses' caption under the built first line, no mark
            // (centipede-ins).
            if let lead, plain {
                // Each row says it to VoiceOver (`spoken`): hidden, so it isn't heard twice.
                caption(lead)
                    .padding(.leading, AskActionStyle.indent)
                    .accessibilityHidden(true)
            } else if let lead {
                HStack(alignment: .firstTextBaseline, spacing: AskActionStyle.gap) {
                    StateMark(state: state)
                    Text(lead)
                        .font(state == .pending ? .system(size: 13) : .system(size: 11))
                        .foregroundStyle(AskActionStyle.leadTone(state).style)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            ForEach(rows, id: \.index) { row in
                VStack(alignment: .leading, spacing: 1) {
                    rowText(row)
                    if let detail = row.detail {
                        Text(detail)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.leading, AskActionStyle.indent)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(spoken(row))
                .accessibilityIdentifier("\(prefix).\(row.index)")
            }
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// What VoiceOver reads for a row: its texts in order, after the plain
    /// lead when no reason says it, so a miss still reads as not found.
    private func spoken(_ row: AskActionGroup.Row) -> String {
        let said = plain && row.detail == nil ? lead : nil
        return [said, row.title ?? row.subject, row.title == nil ? nil : row.artist, row.detail]
            .compactMap { $0 }.joined(separator: ", ")
    }

    /// Two tones (centipede-4a1): the title, then the artist
    /// `AskActionStyle.artistGap` on, no quotes or "by", as the queue reads
    /// in player mode; older data shows its subject.
    @ViewBuilder
    private func rowText(_ row: AskActionGroup.Row) -> some View {
        if let title = row.title {
            HStack(alignment: .firstTextBaseline, spacing: AskActionStyle.artistGap) {
                Text(title)
                    .font(.system(size: 12))
                    .foregroundStyle(AskActionStyle.titleTone(state, missed: plain).style)
                    .strikethrough(state == .dropped)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                if let artist = row.artist {
                    Text(artist)
                        .font(.system(size: 12))
                        .foregroundStyle(AskActionStyle.artistTone(state, missed: plain).style)
                        .strikethrough(state == .dropped)
                        .lineLimit(1)
                }
            }
        } else {
            Text(row.subject)
                .font(.system(size: 12))
                .foregroundStyle(AskActionStyle.titleTone(state, missed: plain).style)
                .strikethrough(state == .dropped)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - AskActionStyle

/// An action state's icon, tint and accessibility label, and the one icon
/// gutter every Ask row with a leading icon shares.
enum AskActionStyle {
    /// Every leading icon (steps, the live orb, actions, groups, the
    /// failure) sits in a frame this wide…
    static let gutter: CGFloat = 14
    /// …this far from its text…
    static let gap: CGFloat = 6
    /// …so all row text starts here, and rows without an icon (list
    /// subjects, the failure's message, links) are indented to it.
    static let indent: CGFloat = gutter + gap
    /// Between a list's rows (and a plan's "and N more").
    static let rowSpacing: CGFloat = 2
    /// Between groups of rows…
    static let groupSpacing: CGFloat = 3
    /// …and above the misses under a built first line (centipede-ins).
    static let missGap: CGFloat = 8
    /// From a row's title to its artist.
    static let artistGap: CGFloat = 6

    /// A dropped row's text is dimmed (`textStyle`).
    static func isDimmed(_ state: AskActionState) -> Bool { state == .dropped }

    /// A row's text: primary, tertiary once dropped.
    static func textStyle(_ state: AskActionState) -> HierarchicalShapeStyle {
        isDimmed(state) ? .tertiary : .primary
    }

    /// A semantic grey, comparable in tests (a `HierarchicalShapeStyle` isn't).
    enum Tone: Equatable {
        case primary, secondary, tertiary

        var style: HierarchicalShapeStyle {
            switch self {
            case .primary: return .primary
            case .secondary: return .secondary
            case .tertiary: return .tertiary
            }
        }
    }

    /// A list's lead: the action while the plan waits (primary), a caption
    /// once it ran (secondary) (centipede-sgj).
    static func leadTone(_ state: AskActionState) -> Tone {
        state == .pending ? .primary : .secondary
    }

    /// A list row's title: detail while the plan waits (secondary), a fact
    /// once it ran (primary), tertiary once dropped.
    /// Secondary for a miss under the built first line (centipede-ins), so
    /// what landed and what didn't differ in tone as well as place.
    static func titleTone(_ state: AskActionState, missed: Bool = false) -> Tone {
        if missed { return .secondary }
        switch state {
        case .pending: return .secondary
        case .dropped: return .tertiary
        case .ran, .failed, .unsure: return .primary
        }
    }

    /// A row's artist: secondary, tertiary once dropped. While the plan
    /// waits it shares the title's secondary. `missed`: under a secondary
    /// missed title, tertiary, so the row stays two-tone (centipede-ins).
    static func artistTone(_ state: AskActionState, missed: Bool = false) -> Tone {
        state == .dropped || missed ? .tertiary : .secondary
    }

    static let ranSymbol = "checkmark.circle.fill"
    /// Filled like ran (centipede-8eu): ran and failed are filled, waiting
    /// has no mark and dropped stays outlined.
    static let failedSymbol = "exclamationmark.circle.fill"
    /// May still land (centipede-62j): outlined and grey, unknown rather
    /// than failed.
    static let unsureSymbol = "questionmark.circle"

    /// Nil for a waiting row: no mark at all (centipede-ejc), just the gutter.
    static func symbol(_ state: AskActionState) -> String? {
        switch state {
        case .ran: return ranSymbol
        case .pending: return nil
        case .failed: return failedSymbol
        case .dropped: return "minus.circle"
        case .unsure: return unsureSymbol
        }
    }


    static func tint(_ state: AskActionState) -> Color {
        switch state {
        case .ran: return .green
        case .failed: return .orange
        // The semantic grey, which follows Increase Contrast.
        case .pending, .dropped: return Color(nsColor: .tertiaryLabelColor)
        case .unsure: return .secondary
        }
    }

    static func label(_ state: AskActionState) -> String {
        switch state {
        case .ran: return "Done"
        case .pending: return "Waiting"
        case .failed: return "Failed"
        case .dropped: return "Not run"
        case .unsure: return "May still happen"
        }
    }
}

// MARK: - Gutter

extension View {
    /// The shared leading-icon frame (`AskActionStyle.gutter`).
    func askGutter() -> some View {
        frame(width: AskActionStyle.gutter)
    }

    /// The pointing hand over something clickable that doesn't look like a button.
    @ViewBuilder
    func askPointingHand() -> some View {
        if #available(macOS 15.0, *) {
            pointerStyle(.link)
        } else {
            modifier(HandCursorModifier())
        }
    }
}

/// The hand cursor's push/pop on macOS 14, balanced: one push on entry,
/// one pop on exit, and a pop when the view goes while it holds one (a
/// clicked example is removed under the pointer and never sees the exit).
struct HandCursor {
    var push: () -> Void = { NSCursor.pointingHand.push() }
    var pop: () -> Void = { NSCursor.pop() }
    private(set) var pushed = false

    mutating func hover(_ inside: Bool) {
        guard inside != pushed else { return }
        pushed = inside
        if inside { push() } else { pop() }
    }

    mutating func disappear() { hover(false) }
}

/// `HandCursor` held in view state.
private struct HandCursorModifier: ViewModifier {
    @State private var hand = HandCursor()

    func body(content: Content) -> some View {
        content
            .onHover { hand.hover($0) }
            .onDisappear { hand.disappear() }
    }
}

// MARK: - ExampleRow

/// A ready-screen example: the sent bubble's shape as an outline,
/// leading-aligned (centipede-kuq), that fills on hover and sends that ask
/// when clicked; on click it becomes the filled bubble on the right.
private struct ExampleRow: View {
    let text: String
    let id: String
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AskExchangeView.bubbleCornerRadius, style: .continuous)
        Button(action: action) {
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(AskExchangeView.bubblePadding)
                .background(shape.fill(Color.primary.opacity(hovered ? 0.06 : 0)))
                .overlay(shape.strokeBorder(AskExchangeView.exampleStroke,
                                            lineWidth: AskExchangeView.exampleStrokeWidth))
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        // Hover and the hand on the bubble only, not the empty row beside it.
        .onHover { hovered = $0 }
        .onDisappear { hovered = false }
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(id)
        .askPointingHand()
    }
}

// MARK: - AskPlanButtons

/// Cancel / Queue instead / Play now (or Go ahead) for a held plan, in the
/// macOS order, all trailing; in the last 30 s Cancel carries the expiry
/// countdown ("Cancel (0:24)") and at 0 "Expired" shows at the leading edge, and the note after a refused confirm. Outside the
/// exchange's scroll, so a long plan never pushes them out of view. Escape
/// is Cancel (`AskModel.handleEscape` too); Return is the primary only once
/// the plan is armed (`AskModel.planArmed`), and goes through `onReturn`.
struct AskPlanButtons: View {
    /// Above and below the buttons (see `AskExchangeView.bottomPadding`).
    static let verticalPadding: CGFloat = 8
    let plan: AskPending?
    /// A confirm is in flight: the buttons are disabled.
    var confirming: Bool = false
    var confirmNote: String? = nil
    /// When the plan was first shown (`AskModel.planShownAt`); nil: no countdown.
    var shownAt: Date? = nil
    /// Return may confirm (`AskModel.planArmed`): the default-action shortcut is on.
    var armed: Bool = false
    var onConfirm: (AskChoice) -> Void = { _ in }
    /// Return on the primary (`AskModel.confirmViaReturn`, which checks it is armed).
    var onReturn: () -> Void = {}

    /// The buttons' labels, shared with VoiceOver's "Plan ready" line
    /// (`AskAnnouncement`); the primary is `AskExchangeView.primaryLabel`.
    static let cancelLabel = "Cancel"
    static let queueLabel = "Queue instead"

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if let shownAt, let plan {
                    TimelineView(.periodic(from: shownAt, by: 1)) { context in
                        buttonRow(secondsLeft: AskPlan.secondsLeft(shownAt: shownAt, expiresInSec: plan.expiresInSec,
                                                                   now: context.date))
                    }
                } else {
                    buttonRow(secondsLeft: nil)
                }
            }
            .disabled(confirming)
            if let confirmNote {
                Text(confirmNote)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("ask.confirmNote")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, PopoverSize.padding)
        .padding(.vertical, Self.verticalPadding)
    }

    /// "Expired" at the leading edge once the clock is at 0, then the
    /// buttons; Cancel carries the countdown in the last 30 s
    /// (`AskPlan.cancelLabel`).
    private func buttonRow(secondsLeft: Int?) -> some View {
        HStack(spacing: 8) {
            if AskPlan.isExpired(secondsLeft: secondsLeft) {
                Text(AskPlan.expiredText)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityIdentifier("ask.expires")
            }
            Spacer(minLength: 0)
            Group {
                Button(action: { onConfirm(.cancel) }) { cancelText(secondsLeft: secondsLeft) }
                    .keyboardShortcut(.cancelAction)
                    // A stable label, the time as its value (centipede-mmq).
                    .accessibilityLabel(Self.cancelLabel)
                    .accessibilityValue(AskPlan.cancelAccessibilityValue(secondsLeft: secondsLeft) ?? "")
                    .accessibilityIdentifier("ask.cancel")
                if let plan, plan.canQueue {
                    // What it does, with no new line on screen (centipede-am1).
                    let does = AskPlan.queueInsteadHelp(plan)
                    Button(action: { onConfirm(.queue) }) { Text(Self.queueLabel) }
                        .help(does)
                        .accessibilityHint(does)
                        .accessibilityIdentifier("ask.queueInstead")
                }
                Button(action: primary) {
                    Text(AskExchangeView.primaryLabel(hasPlay: plan?.hasPlay ?? false))
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(armed ? .defaultAction : nil)
                .accessibilityIdentifier("ask.play")
            }
            .controlSize(.small)
            // The buttons keep their labels whole.
            .fixedSize()
        }
    }

    /// Cancel's label: monospaced digits, and while it counts a hidden
    /// "Cancel (0:00)" under it holds the width, so it never shifts tick to
    /// tick (centipede-mmq).
    @ViewBuilder
    private func cancelText(secondsLeft: Int?) -> some View {
        let label = Text(AskPlan.cancelLabel(secondsLeft: secondsLeft)).monospacedDigit()
        if let reserve = AskPlan.cancelWidthReserve(secondsLeft: secondsLeft) {
            ZStack {
                Text(reserve).monospacedDigit().hidden()
                label
            }
        } else {
            label
        }
    }

    /// A click confirms at once; the Return shortcut goes through `onReturn`.
    private func primary() {
        if NSApp?.currentEvent?.type == .keyDown { onReturn() } else { onConfirm(.run) }
    }
}

// MARK: - Previews

private let previewExchange: AskExchange = {
    var trail = AskTrail()
    trail.toolStarted("search")
    trail.toolEnded("search")
    return AskExchange(text: "put Crescent on after this", trail: trail, reply: nil)
}()

#Preview("Ask exchange states") {
    ScrollView {
        VStack(spacing: 12) {
            AskExchangeView(phase: .ready)
            AskExchangeView(phase: .running(previewExchange))
            AskExchangeView(phase: .answered(AskResult(status: .done, message: "Queued “Crescent”.",
                                                       actions: [AskAction(state: .ran, line: "Queue “Crescent” after the current track",
                                                                          lead: "Queued after the current track",
                                                                          subject: "“Crescent”")]),
                                             previewExchange))
            AskExchangeView(phase: .pending(AskResult(status: .needsConfirmation, pending: AskPending(
                id: "p", lines: ["Play “A Love Supreme” now, replacing what’s playing"], canQueue: true, expiresInSec: 120,
                hasPlay: true)), previewExchange))
            AskExchangeView(phase: .failed(AskWording.text(for: .planLimit), code: .planLimit, exchange: previewExchange))
        }
    }
    .frame(width: PopoverSize.width, height: 700)
}
