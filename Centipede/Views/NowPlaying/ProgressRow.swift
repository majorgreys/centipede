import SwiftUI

// MARK: - ProgressRow

/// One 14pt line: elapsed, a 4pt capsule bar, remaining. The labels have
/// minimum widths sized for "00:00" and "−00:00", so the bar's ends don't
/// move between tracks or when the elapsed time passes 9:59.
struct ProgressRow: View {
    let elapsedSec: Int
    let totalSec: Int

    @Environment(\.colorScheme) private var colorScheme

    private var fraction: Double {
        guard totalSec > 0 else { return 0 }
        return min(1, max(0, Double(elapsedSec) / Double(totalSec)))
    }

    /// Monochrome fill: white 80% in dark mode, black 62% in light mode.
    private var fillColor: Color {
        colorScheme == .dark ? Color.white.opacity(0.80) : Color.black.opacity(0.62)
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(Self.format(elapsedSec))
                .frame(minWidth: 34, alignment: .leading)
                .fixedSize()
                .accessibilityIdentifier("progress.elapsed")

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.12))
                    Capsule()
                        .fill(fillColor)
                        .frame(width: geo.size.width * fraction)
                }
            }
            .frame(height: 4)
            .accessibilityHidden(true)

            Text("−\(Self.format(max(0, totalSec - elapsedSec)))")
                .frame(minWidth: 41, alignment: .trailing)
                .fixedSize()
                .accessibilityIdentifier("progress.remaining")
        }
        .font(.system(size: 11).monospacedDigit())
        .foregroundStyle(Color.primary.opacity(0.55))
        .frame(height: 14)
    }

    static func format(_ sec: Int) -> String {
        let safe = max(0, sec)
        let h = safe / 3600
        let m = (safe % 3600) / 60
        let s = safe % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }
}

// MARK: - Preview

#Preview("ProgressRow") {
    VStack(spacing: 12) {
        ProgressRow(elapsedSec: 130, totalSec: 307)
        ProgressRow(elapsedSec: 1204, totalSec: 3725)
        ProgressRow(elapsedSec: 0, totalSec: 0)
    }
    .padding(14)
    .frame(width: 340)
    .background(.regularMaterial)
}
