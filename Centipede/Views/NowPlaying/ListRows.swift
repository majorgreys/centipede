import SwiftUI
import RoonKit

// Rows of the popover's list section: album tracks (28 pt) and queue items
// (40 pt).

// MARK: - Layout

enum TrackListLayout {
    /// 8 album rows with a ninth peeking, or 5 queue rows with a sixth peeking.
    static let maxViewportHeight: CGFloat = 232
    /// 232 pt is 8 album rows plus 8 pt, and the top 8 pt of a 28 pt row is
    /// empty, so a top-aligned album list shows no partial row. Album mode
    /// therefore scrolls 10 pt further: the first and the ninth visible rows
    /// each show 18 pt, enough of their titles to read as "more this way".
    static let albumLeadingPeek: CGFloat = 10
    /// Height of the fade at the bottom edge when rows continue below it.
    static let edgeFade: CGFloat = 14
    /// The top fade when rows are scrolled out above: clear for the first
    /// `topFadeClear` points (breathing room under the section header, taken
    /// from the viewport, not added to the popover), opaque at `topFade`.
    static let topFade: CGFloat = 17
    static let topFadeClear: CGFloat = 5
    static let albumRowHeight: CGFloat = 28
    static let queueRowHeight: CGFloat = 40
    /// Rows shown above the current one after auto-scroll ("about one third
    /// from the top": the fourth visible album row, the third queue row).
    static let albumRowsAboveCurrent = 3
    static let queueRowsAboveCurrent = 2

    /// The list's viewport: every row when they fit, else capped at 232 pt.
    static func viewportHeight(rowCount: Int, rowHeight: CGFloat) -> CGFloat {
        min(CGFloat(max(rowCount, 0)) * rowHeight, maxViewportHeight)
    }

    /// Scroll anchor that leaves `rowsAbove` rows above the target in a full
    /// viewport, the first of them cut by `leadingPeek`. Scrolling lines up
    /// the row's anchor point with the viewport's, so the row's top lands at
    /// y·(viewport − rowHeight).
    static func scrollAnchor(rowsAbove: Int, rowHeight: CGFloat, leadingPeek: CGFloat = 0) -> UnitPoint {
        let travel = maxViewportHeight - rowHeight
        guard travel > 0 else { return .top }
        let top = max(0, CGFloat(rowsAbove) * rowHeight - leadingPeek)
        return UnitPoint(x: 0.5, y: min(1, top / travel))
    }

    /// The content offset a scroll to row `rowIndex` with `anchor` ends at:
    /// the row's top at anchor.y·(viewport − rowHeight), clamped to the ends
    /// of the list.
    static func scrollOffset(
        rowIndex: Int, rowCount: Int, rowHeight: CGFloat, viewportHeight: CGFloat, anchor: UnitPoint
    ) -> CGFloat {
        let wanted = CGFloat(rowIndex) * rowHeight - anchor.y * (viewportHeight - rowHeight)
        let maxOffset = max(0, CGFloat(rowCount) * rowHeight - viewportHeight)
        return min(max(0, wanted), maxOffset)
    }
}

// MARK: - Album row

/// Track number (20 pt column), title, optional duration.
struct AlbumRowView: View {
    let row: ListRow
    let showLengths: Bool
    /// A jump to this row is in flight: the play glyph pulses.
    let isPending: Bool
    var isPlaying: Bool = true
    /// `row.jump != nil` and the list is interactive (not reconnecting, queue live).
    var clickable: Bool = false
    var onJump: (ListRow) -> Void = { _ in }

    var body: some View {
        JumpableRow(row: row, height: TrackListLayout.albumRowHeight, isPending: isPending,
                    clickable: clickable, onJump: onJump) { showPlay in
            HStack(spacing: 8) {
                Group {
                    if row.phase == .current {
                        // Primary, not accent: the row's highlight is itself accent-tinted.
                        CurrentGlyph(isPlaying: isPlaying, size: 12, color: .primary)
                    } else if showPlay {
                        // Pending is accent-coloured so it reads as "working".
                        PlayGlyph(isPending: isPending, size: 9,
                                  color: isPending ? .accentColor : Color.primary.opacity(0.75))
                    } else if let number = row.number {
                        Text("\(number)")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(Color.primary.opacity(row.phase.secondaryOpacity))
                    }
                }
                .frame(width: 20, alignment: .trailing)

                RowTitle(row: row)

                Spacer(minLength: 8)

                RowDuration(row: row, show: showLengths)
            }
        }
    }
}

// MARK: - Row text opacity

extension ListRow.Phase {
    /// Opacity of a row's secondary text (track number, artist, duration).
    /// Played rows stay dimmer than upcoming ones but readable; the current
    /// row's is higher because it sits on the accent highlight.
    var secondaryOpacity: Double {
        switch self {
        case .current: 0.75
        case .played: 0.45
        case .upcoming: 0.55
        }
    }
}

// MARK: - Queue row

/// 30 pt thumbnail, title over artist, optional duration.
struct QueueRowView: View {
    let row: ListRow
    let showLengths: Bool
    let isPending: Bool
    var isPlaying: Bool = true
    var clickable: Bool = false
    var thumbnail: Data? = nil
    var onJump: (ListRow) -> Void = { _ in }

    var body: some View {
        JumpableRow(row: row, height: TrackListLayout.queueRowHeight, isPending: isPending,
                    clickable: clickable, onJump: onJump) { showPlay in
            HStack(spacing: 10) {
                ZStack {
                    AlbumArtView(data: thumbnail, size: 30, cornerRadius: 4)
                    if row.phase == .current {
                        scrim
                        CurrentGlyph(isPlaying: isPlaying, size: 12, color: .white)
                    } else if showPlay {
                        scrim
                        PlayGlyph(isPending: isPending, size: 11, color: .white)
                    }
                }
                .frame(width: 30, height: 30)
                .opacity(row.phase == .played ? 0.55 : 1)

                VStack(alignment: .leading, spacing: 1) {
                    RowTitle(row: row)
                    if let artist = row.subtitle, !artist.isEmpty {
                        Text(artist)
                            .font(.system(size: 11))
                            .foregroundStyle(Color.primary.opacity(row.phase.secondaryOpacity))
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                RowDuration(row: row, show: showLengths)
            }
        }
    }

    private var scrim: some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.black.opacity(0.45))
    }
}

// MARK: - Shared pieces

/// The play glyph is click feedback only: it never depends on hover.
enum RowPlayGlyph {
    static func isVisible(phase: ListRow.Phase, isPending: Bool) -> Bool {
        phase != .current && isPending
    }
}

/// Everything about a row's chrome that hover or pending decide. Hover only
/// lights the background of a clickable row; pending drives the play glyph
/// (and keeps the background lit). `JumpableRow` reads both from here, so a
/// test can pin that hover never reaches the glyph.
struct RowChrome: Equatable {
    enum Background: Equatable { case none, current, highlight }

    let showsPlayGlyph: Bool
    let background: Background

    init(phase: ListRow.Phase, isPending: Bool, clickable: Bool, hovered: Bool) {
        showsPlayGlyph = RowPlayGlyph.isVisible(phase: phase, isPending: isPending)
        if phase == .current {
            background = .current
        } else if isPending || (clickable && hovered) {
            background = .highlight
        } else {
            background = .none
        }
    }
}

/// Row chrome shared by both modes: insets, current-row highlight, hover
/// background, and click-to-jump. Only a clickable row is a button; any
/// other row has no hover state and takes no clicks. Buttons are
/// `.focusable(false)` so Space stays play/pause.
private struct JumpableRow<Content: View>: View {
    let row: ListRow
    let height: CGFloat
    let isPending: Bool
    let clickable: Bool
    let onJump: (ListRow) -> Void
    /// Receives whether to show the play glyph (pending only; hover is the
    /// background highlight, the number/thumbnail stays visible).
    @ViewBuilder let content: (Bool) -> Content

    @State private var hovered = false

    private var chromeState: RowChrome {
        RowChrome(phase: row.phase, isPending: isPending, clickable: clickable, hovered: hovered)
    }

    var body: some View {
        Group {
            if clickable {
                Button { onJump(row) } label: { chrome }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .onHover { hovered = $0 }
                    .help("Play from here")
                    .accessibilityLabel(row.title)
                    .accessibilityHint("Play from here")
            } else {
                chrome
                    .accessibilityElement(children: .contain)
            }
        }
        .accessibilityIdentifier("trackList.row.\(row.id)")
        .onChange(of: clickable) { _, _ in hovered = false }
        // The popover can close with the pointer still over the row.
        .onDisappear { hovered = false }
    }

    private var chrome: some View {
        content(chromeState.showsPlayGlyph)
            .padding(.horizontal, 8)
            .frame(height: height)
            .background { background }
            .contentShape(Rectangle())
            // Highlight is inset 6 pt from the popover edges.
            .padding(.horizontal, 6)
    }

    @ViewBuilder private var background: some View {
        switch chromeState.background {
        case .current:
            CurrentRowHighlight()
        case .highlight:
            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.07))
        case .none:
            EmptyView()
        }
    }
}

/// Accent at 14% (light) / 26% (dark), radius 6.
private struct CurrentRowHighlight: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color.accentColor.opacity(scheme == .dark ? 0.26 : 0.14))
    }
}

/// `waveform`, animated while playing, static while paused. The animated
/// symbol sits over a static copy at 70%, so the bars the variable-colour
/// effect dims never drop below that.
private struct CurrentGlyph: View {
    let isPlaying: Bool
    let size: CGFloat
    let color: Color
    var body: some View {
        ZStack {
            symbol.opacity(0.70)
            symbol.symbolEffect(.variableColor.cumulative.dimInactiveLayers.reversing,
                                options: .repeating, isActive: isPlaying)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isPlaying ? "Now playing" : "Paused")
    }

    private var symbol: some View {
        Image(systemName: "waveform")
            .font(.system(size: size, weight: .bold))
            .foregroundStyle(color)
    }
}

/// `play.fill` shown only while the row's jump is pending (pulses).
private struct PlayGlyph: View {
    let isPending: Bool
    let size: CGFloat
    let color: Color
    var body: some View {
        Image(systemName: "play.fill")
            .font(.system(size: size))
            .foregroundStyle(color)
            .symbolEffect(.pulse, options: .repeating, isActive: isPending)
    }
}

private struct RowTitle: View {
    let row: ListRow
    var body: some View {
        Text(row.title)
            .font(.system(size: 13, weight: row.phase == .current ? .semibold : .regular))
            .foregroundStyle(Color.primary.opacity(opacity))
            .lineLimit(1)
            .truncationMode(.tail)
    }

    private var opacity: Double {
        switch row.phase {
        case .current: 1
        case .played: 0.60
        case .upcoming: 0.88
        }
    }
}

/// m:ss, or nothing when the length is unknown or "Show track lengths" is off.
private struct RowDuration: View {
    let row: ListRow
    let show: Bool
    var body: some View {
        if show, let length = row.lengthSec {
            Text(ProgressRow.format(length))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(Color.primary.opacity(row.phase.secondaryOpacity))
                .accessibilityIdentifier("trackList.duration")
        }
    }
}
