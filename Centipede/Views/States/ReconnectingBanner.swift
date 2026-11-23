import SwiftUI

// MARK: - ReconnectingBanner

/// A thin pill shown at the top of the popover when reconnecting.
/// Background: .thinMaterial in dark mode; `primary` 6% in light mode, where
/// the material turns mid-grey and the "Retry now" link loses contrast.
/// The pill is inset 6 pt and padded 8 pt, like the list's row highlight, so
/// its spinner and link sit on the popover's 14 pt grid.
/// Passed as the `banner:` parameter to PopoverShell — not a free-floating overlay.
struct ReconnectingBanner: View {
    var onRetry: () -> Void = {}

    @Environment(\.colorScheme) private var colorScheme

    private var fill: AnyShapeStyle {
        colorScheme == .dark ? AnyShapeStyle(.thinMaterial) : AnyShapeStyle(Color.primary.opacity(0.06))
    }

    var body: some View {
        HStack(spacing: 8) {
            // A small (16 pt) spinner scaled to the 14 pt frame, so its drawn
            // edge is the frame's edge, on the 14 pt grid.
            ProgressView()
                .progressViewStyle(.circular)
                .controlSize(.small)
                .scaleEffect(0.875)
                .frame(width: 14, height: 14)

            Text("Reconnecting…")
                .font(.system(size: 11.5))
                .foregroundStyle(.primary)

            Spacer()

            LinkButton(title: "Retry now", action: onRetry)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(fill)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
        .padding(.horizontal, 6)
        .padding(.top, 8)
    }
}

// MARK: - Preview

#Preview("ReconnectingBanner") {
    VStack(spacing: 0) {
        ReconnectingBanner(onRetry: {})
        Spacer()
    }
    .frame(width: 300, height: 120)
    .background(.regularMaterial)
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    .padding(20)
    .background(Color.purple.opacity(0.3))
}
