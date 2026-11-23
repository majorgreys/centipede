import SwiftUI
import RoonKit

// MARK: - TrackListSection

/// The list section below the controls: hairline, section header ("Tracks" /
/// "Queue" + position summary) and the scrolling album track list or queue.
///
/// `.none` renders nothing, except while `awaitingData` (the queue
/// subscription hasn't delivered yet): nothing for 400 ms, then three
/// placeholder rows until data arrives or 5 s pass, then nothing.
struct TrackListSection: View {
    let list: PlaybackList
    let isPlaying: Bool
    let showLengths: Bool
    /// Right-hand header text, from `detail(for:zone:)`.
    let detail: String
    let pendingRowID: String?
    let jumpFailed: Bool
    /// False while reconnecting or while the queue isn't live: the last rows
    /// stay visible at full contrast, but are unhoverable and unclickable.
    let interactive: Bool
    /// `!player.queueLoaded`: drives the loading placeholder when `list` is `.none`.
    var awaitingData: Bool = false
    let thumbnail: (ImageKey) -> Data?
    var onJump: (ListRow) -> Void = { _ in }

    var body: some View {
        switch list {
        case .none:
            if awaitingData {
                LoadingPlaceholder()
            }
        case .album(let rows, _, _):
            section(title: "Tracks", rows: rows, rowHeight: TrackListLayout.albumRowHeight,
                    rowsAbove: TrackListLayout.albumRowsAboveCurrent, peek: TrackListLayout.albumLeadingPeek)
        case .queue(let rows):
            section(title: "Queue", rows: rows, rowHeight: TrackListLayout.queueRowHeight,
                    rowsAbove: TrackListLayout.queueRowsAboveCurrent, peek: 0)
        }
    }

    private func section(
        title: String, rows: [ListRow], rowHeight: CGFloat, rowsAbove: Int, peek: CGFloat
    ) -> some View {
        VStack(spacing: 0) {
            Hairline()
            SectionHeader(
                title: title,
                detail: jumpFailed ? "Couldn't jump" : detail
            )
            ScrollingRows(
                rows: rows,
                rowHeight: rowHeight,
                viewportHeight: TrackListLayout.viewportHeight(rowCount: rows.count, rowHeight: rowHeight),
                anchor: TrackListLayout.scrollAnchor(rowsAbove: rowsAbove, rowHeight: rowHeight, leadingPeek: peek)
            ) { row in
                rowView(row)
            }
            .padding(.bottom, 4)
        }
    }

    @ViewBuilder
    private func rowView(_ row: ListRow) -> some View {
        let clickable = interactive && row.jump != nil
        let isPending = pendingRowID == row.id
        switch list {
        case .queue:
            QueueRowView(
                row: row, showLengths: showLengths, isPending: isPending, isPlaying: isPlaying,
                clickable: clickable, thumbnail: row.imageKey.flatMap(thumbnail), onJump: jump
            )
        default:
            AlbumRowView(
                row: row, showLengths: showLengths, isPending: isPending, isPlaying: isPlaying,
                clickable: clickable, onJump: jump
            )
        }
    }

    /// Clicks are ignored while any row's jump is pending (Player also guards).
    private func jump(_ row: ListRow) {
        guard interactive, pendingRowID == nil, row.jump != nil else { return }
        onJump(row)
    }

    // MARK: Header detail

    /// Album: "7 of 17 · 38 min left". Queue: "4 left · 22 min". Parts the
    /// zone doesn't report are omitted.
    static func detail(for list: PlaybackList, zone: Zone) -> String {
        let time = zone.queueTimeRemaining.flatMap(formatMinutes)
        var parts: [String] = []
        switch list {
        case .none:
            return ""
        case .album(_, let current, let total):
            parts.append("\(current) of \(total)")
            if let time { parts.append("\(time) left") }
        case .queue:
            if let items = zone.queueItemsRemaining { parts.append("\(items) left") }
            if let time { parts.append(time) }
        }
        return parts.joined(separator: " · ")
    }

    /// "38 min", "1 h 12 min", "2 h". nil for zero or negative.
    static func formatMinutes(_ seconds: Int) -> String? {
        guard seconds > 0 else { return nil }
        let minutes = max(1, Int((Double(seconds) / 60).rounded()))
        guard minutes >= 60 else { return "\(minutes) min" }
        let (h, m) = (minutes / 60, minutes % 60)
        return m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }
}

// MARK: - Loading timings

/// "Queue not yet arrived" timings. `current` is a constant in the real app;
/// only the fixture host can override it, to hold the placeholder on screen.
@MainActor
enum TrackListLoading {
    struct Timings: Equatable {
        /// No section at all before this.
        var showAfter: Duration
        /// Placeholders give way to "no list" after this (from appearance); nil = never.
        var giveUpAfter: Duration?
    }

    static let standard = Timings(showAfter: .milliseconds(400), giveUpAfter: .seconds(5))
    #if CENTIPEDE_FIXTURES
    static var current = standard
    #else
    static let current = standard
    #endif
}

// MARK: - Pieces

private struct Hairline: View {
    var body: some View {
        Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5)
    }
}

private struct SectionHeader: View {
    let title: String
    let detail: String

    var body: some View {
        HStack {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.75))
                .accessibilityIdentifier("trackList.title")
            Spacer()
            Text(detail)
                .font(.system(size: 11).monospacedDigit())
                // "Couldn't jump" has the summary's weight: system `.secondary`
                // turns near-black over the light material.
                .foregroundStyle(Color.primary.opacity(0.55))
                .lineLimit(1)
                .accessibilityIdentifier("trackList.detail")
        }
        .padding(.horizontal, PopoverSize.padding)
        .frame(height: 28)
    }
}

/// The scrolling viewport. On appear and when the current row changes, it
/// scrolls the current row to about a third from the top, unless the pointer
/// is over the list. Rows cut by the viewport's edge fade out instead of
/// being clipped hard.
private struct ScrollingRows<RowContent: View>: View {
    let rows: [ListRow]
    let rowHeight: CGFloat
    let viewportHeight: CGFloat
    let anchor: UnitPoint
    let rowContent: (ListRow) -> RowContent

    @State private var pointerInList = false
    @State private var hidden: HiddenEdges
    /// The live scroll offset. A reference, not view state: it changes on
    /// every scroll frame and nothing is drawn from it.
    @State private var offset = ScrollOffset()

    private static var space: String { "trackList.viewport" }

    init(
        rows: [ListRow], rowHeight: CGFloat, viewportHeight: CGFloat, anchor: UnitPoint,
        @ViewBuilder rowContent: @escaping (ListRow) -> RowContent
    ) {
        self.rows = rows
        self.rowHeight = rowHeight
        self.viewportHeight = viewportHeight
        self.anchor = anchor
        self.rowContent = rowContent
        // Until the first layout reports: nothing above, and rows below if
        // they don't all fit.
        _hidden = State(initialValue: HiddenEdges(
            top: false, bottom: CGFloat(rows.count) * rowHeight > viewportHeight + 0.5
        ))
    }

    private var currentRowID: String? {
        rows.first(where: { $0.phase == .current })?.id
    }

    /// Where `scrollToCurrent` should leave the list, or nil with no current row.
    private var targetOffset: CGFloat? {
        guard let index = rows.firstIndex(where: { $0.phase == .current }) else { return nil }
        return TrackListLayout.scrollOffset(
            rowIndex: index, rowCount: rows.count, rowHeight: rowHeight,
            viewportHeight: viewportHeight, anchor: anchor
        )
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { row in
                        rowContent(row).id(row.id)
                    }
                }
                .background {
                    GeometryReader { geo in
                        Color.clear.preference(key: ContentFrameKey.self, value: geo.frame(in: .named(Self.space)))
                    }
                }
            }
            .coordinateSpace(name: Self.space)
            .scrollIndicators(.automatic)
            .frame(height: viewportHeight)
            .mask { EdgeFade(top: hidden.top, bottom: hidden.bottom) }
            .onPreferenceChange(ContentFrameKey.self) { frame in
                guard let frame else { return }
                offset.y = -frame.minY
                let edges = HiddenEdges(top: frame.minY < -0.5, bottom: frame.maxY > viewportHeight + 0.5)
                if edges != hidden { hidden = edges }
            }
            .onHover { pointerInList = $0 }
            .onDisappear { pointerInList = false }
            .task {
                // Each time the popover opens. A scroll issued before the lazy
                // stack's first layout is lost, so this checks where the list
                // ended up and repeats, instead of trusting one deferred call.
                guard let target = targetOffset else { return }
                for _ in 0..<20 {
                    scrollToCurrent(proxy)
                    try? await Task.sleep(for: .milliseconds(16))
                    if Task.isCancelled || abs(offset.y - target) < 1 { return }
                }
            }
            .onChange(of: currentRowID) { _, _ in
                guard !pointerInList else { return }
                withAnimation(.easeInOut(duration: 0.25)) { scrollToCurrent(proxy) }
            }
        }
        .accessibilityIdentifier("trackList.rows")
    }

    private func scrollToCurrent(_ proxy: ScrollViewProxy) {
        guard let id = currentRowID else { return }
        proxy.scrollTo(id, anchor: anchor)
    }
}

@MainActor
private final class ScrollOffset {
    var y: CGFloat = 0
}

/// The rows' frame in the viewport's coordinate space. Optional, and the
/// first value wins: SwiftUI also reduces in the default of every sibling
/// that sets nothing, which must not replace the real frame.
private struct ContentFrameKey: PreferenceKey {
    static let defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        value = value ?? nextValue()
    }
}

/// Which ends of the list have rows scrolled out of the viewport.
private struct HiddenEdges: Equatable {
    var top = false
    var bottom = false
}

/// The viewport's mask: opaque, fading to clear at each end that has more
/// rows beyond it (`TrackListLayout.topFade` / `.edgeFade`).
private struct EdgeFade: View {
    let top: Bool
    let bottom: Bool

    var body: some View {
        VStack(spacing: 0) {
            if top {
                // Fully clear for the first few points, so a row cut by the
                // top edge vanishes before it reaches the section header.
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .clear, location: TrackListLayout.topFadeClear / TrackListLayout.topFade),
                        .init(color: .black, location: 1),
                    ],
                    startPoint: .top, endPoint: .bottom
                )
                .frame(height: TrackListLayout.topFade)
            }
            Color.black
            if bottom {
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: TrackListLayout.edgeFade)
            }
        }
    }
}

/// Three redacted album-style rows under a redacted header.
private struct LoadingPlaceholder: View {
    private enum Phase { case waiting, showing, gaveUp }
    @State private var phase: Phase = .waiting

    var body: some View {
        // A VStack, not a Group, so `.task` runs while it is still empty.
        VStack(spacing: 0) {
            if phase == .showing {
                Hairline()
                SectionHeader(title: "Tracks", detail: "")
                VStack(spacing: 0) {
                    ForEach(0..<3, id: \.self) { index in
                        AlbumRowView(
                            row: ListRow(id: "placeholder-\(index)", number: index + 1,
                                         title: ["Loading the track list", "Loading tracks", "Loading the queue"][index],
                                         subtitle: nil, lengthSec: 200, imageKey: nil, phase: .upcoming, jump: nil),
                            showLengths: true, isPending: false
                        )
                    }
                }
                .padding(.bottom, 4)   // once, below the list
            }
        }
        .redacted(reason: .placeholder)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(phase == .showing ? "trackList.placeholder" : "trackList.loading")
        .task {
            let timings = TrackListLoading.current
            do {
                try await Task.sleep(for: timings.showAfter)
                phase = .showing
                guard let giveUp = timings.giveUpAfter else { return }
                try await Task.sleep(for: giveUp - timings.showAfter)
                phase = .gaveUp
            } catch {
                // Cancelled: the view went away.
            }
        }
    }
}

// MARK: - Previews

private enum PreviewData {
    static let albumTitles = [
        "Wildlife Analysis", "An Eagle in Your Mind", "The Color of the Fire", "Telephasic Workshop",
        "Triangles & Rhombuses", "Sixtyten", "Turquoise Hexagon Sun", "Kaini Industries", "Bocuma",
        "Roygbiv", "Rue the Whirl", "Aquarius", "Olson", "Pete Standing Alone", "Smokes Quantity",
        "Open the Light", "One Very Important Thought",
    ]
    static let albumLengths = [77, 387, 285, 395, 110, 348, 307, 59, 95, 151, 399, 358, 91, 371, 187, 425, 74]

    static func album(count: Int = 17, current: Int = 7) -> PlaybackList {
        let rows = (0..<count).map { i -> ListRow in
            let phase: ListRow.Phase = i + 1 < current ? .played : (i + 1 == current ? .current : .upcoming)
            return ListRow(id: "album-\(i)", number: i + 1, title: albumTitles[i], subtitle: nil,
                           lengthSec: albumLengths[i], imageKey: nil, phase: phase,
                           jump: phase == .current ? nil : .queueItem(100 + i))
        }
        return .album(rows: rows, current: current, total: count)
    }

    static let queue: PlaybackList = {
        let items: [(String, String, Int, ListRow.Phase)] = [
            ("Avril 14th", "Aphex Twin", 125, .played), ("Kid A", "Radiohead", 284, .played),
            ("Teardrop", "Massive Attack", 329, .current), ("Roygbiv", "Boards of Canada", 151, .upcoming),
            ("Windowlicker", "Aphex Twin", 367, .upcoming), ("Glory Box", "Portishead", 308, .upcoming),
            ("Unfinished Sympathy", "Massive Attack", 308, .upcoming),
        ]
        return .queue(rows: items.enumerated().map { i, item in
            ListRow(id: "q-\(i)", number: nil, title: item.0, subtitle: item.1, lengthSec: item.2,
                    imageKey: nil, phase: item.3, jump: item.3 == .upcoming ? .queueItem(i) : nil)
        })
    }()
}

private struct SectionPreview: View {
    var list: PlaybackList = PreviewData.album()
    var detail = "7 of 17 · 38 min left"
    var showLengths = true
    var pendingRowID: String?
    var jumpFailed = false
    var interactive = true
    var awaitingData = false

    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            ForEach([ColorScheme.light, .dark], id: \.self) { scheme in
                TrackListSection(
                    list: list, isPlaying: true, showLengths: showLengths, detail: detail,
                    pendingRowID: pendingRowID, jumpFailed: jumpFailed, interactive: interactive,
                    awaitingData: awaitingData, thumbnail: { _ in nil }
                )
                .frame(width: PopoverSize.width)
                .background(.regularMaterial)
                .environment(\.colorScheme, scheme)
            }
        }
        .padding(20)
    }
}

#Preview("Album, mid-album") { SectionPreview() }
#Preview("Queue, mid-queue") { SectionPreview(list: PreviewData.queue, detail: "4 left · 22 min") }
#Preview("Short album") { SectionPreview(list: PreviewData.album(count: 3, current: 2), detail: "2 of 3 · 6 min left") }
#Preview("Lengths off") { SectionPreview(showLengths: false) }
#Preview("Pending row") { SectionPreview(pendingRowID: "album-9") }
#Preview("Couldn't jump") { SectionPreview(jumpFailed: true) }
#Preview("Not interactive") { SectionPreview(interactive: false) }
#Preview("Loading") { SectionPreview(list: .none, awaitingData: true) }
