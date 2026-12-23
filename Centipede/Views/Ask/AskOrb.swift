import SwiftUI

// MARK: - AskOrb

/// Ask's mark: a small purple orb. Pulsing (scale 0.85↔1.1 with a glow,
/// about 1.4 s) while Centipede's agent works; still with Reduce Motion.
struct AskOrb: View {
    let size: CGFloat
    var pulsing: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Core `#7c4dff`, highlight `#e3d0ff`.
    static let core = Color(red: 0x7c / 255, green: 0x4d / 255, blue: 0xff / 255)
    static let highlight = Color(red: 0xe3 / 255, green: 0xd0 / 255, blue: 0xff / 255)
    static let period: Double = 1.4

    var body: some View {
        let animating = pulsing && !reduceMotion
        TimelineView(.animation(paused: !animating)) { context in
            let wave = animating ? Self.wave(at: context.date) : 0.5
            orb(wave: wave)
        }
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel(pulsing ? "Working" : "Ask")
    }

    /// 0…1…0 over one period.
    private static func wave(at date: Date) -> Double {
        let t = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
        return (1 - cos(2 * .pi * t)) / 2
    }

    private func orb(wave: Double) -> some View {
        Circle()
            .fill(RadialGradient(colors: [Self.highlight, Self.core],
                                 center: UnitPoint(x: 0.35, y: 0.3),
                                 startRadius: 0, endRadius: size * 0.65))
            .shadow(color: Self.core.opacity(0.35 + 0.45 * wave), radius: size * (0.2 + 0.4 * wave))
            .scaleEffect(pulsing && !reduceMotion ? 0.85 + 0.25 * wave : 1)
    }
}

// MARK: - ShimmerText

/// The current step's line, in the primary colour: a lighter band sweeps
/// across the text while it shows. Plain text with Reduce Motion.
struct ShimmerText: View {
    let text: String
    let font: Font

    init(_ text: String, font: Font = .system(size: 13, weight: .medium)) {
        self.text = text
        self.font = font
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let period: Double = 1.6

    var body: some View {
        Text(text)
            .font(font)
            .foregroundStyle(.primary)
            .overlay {
                if !reduceMotion {
                    TimelineView(.animation) { context in
                        sweep(at: context.date)
                            .mask(Text(text).font(font))
                    }
                    .accessibilityHidden(true)
                }
            }
    }

    private func sweep(at date: Date) -> some View {
        let t = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.period) / Self.period
        // The band runs from just off the left edge to just off the right.
        let x = -0.3 + 1.6 * t
        return LinearGradient(
            stops: [
                .init(color: .clear, location: 0),
                // The window's own colour, so the band lightens the text in
                // light mode and darkens it in dark.
                .init(color: Color(nsColor: .windowBackgroundColor).opacity(0.55), location: 0.5),
                .init(color: .clear, location: 1),
            ],
            startPoint: UnitPoint(x: x - 0.3, y: 0.5),
            endPoint: UnitPoint(x: x + 0.3, y: 0.5)
        )
    }
}

// MARK: - Previews

#Preview("Orb and shimmer") {
    VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 8) {
            AskOrb(size: 12, pulsing: true)
            ShimmerText("Searching Roon")
        }
        AskOrb(size: 10, pulsing: false)
    }
    .padding(20)
}
