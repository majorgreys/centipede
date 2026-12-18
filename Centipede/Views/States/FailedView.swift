import SwiftUI

// MARK: - FailedView

/// Shown when the connection to Roon Core has fatally failed (e.g. token revoked).
/// Layout: red warning icon + headline → reason body → full-width destructive CTA → dimmed footer.
struct FailedView: View {
    let reason: String
    var onReset: () -> Void = {}
    var onPrefs: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                // Warning icon + headline
                HStack(spacing: 9) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(.red)

                    Text("Something's wrong")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                }
                .padding(.bottom, 6)

                // Reason body
                Text("\(reason). Re-pair to restore the connection.")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.primary.opacity(0.60))
                    .lineSpacing(2)
                    .padding(.leading, 23)
                    .padding(.bottom, 14)

                // Full-width destructive CTA
                Button(action: onReset) {
                    Text("Reset and re-pair")
                        .font(.system(size: 12.5, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(DestructiveButtonStyle())
            }
            .padding(.horizontal, 18)
            .padding(.top, 20)
            .padding(.bottom, 14)

            // Footer (draws its own hairline), dimmed in failed state
            PopoverFooter(
                dimmed: true,
                onPrefs: onPrefs
            )
        }
        .frame(width: PopoverSize.width)
        .background { PopoverBackground() }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - DestructiveButtonStyle

/// Full-width CTA: red-tinted bg, red text, subtle red border. Matches design spec.
private struct DestructiveButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Color.red)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.red.opacity(colorScheme == .dark ? 0.16 : 0.10))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                        Color.red.opacity(colorScheme == .dark ? 0.35 : 0.25),
                        lineWidth: 0.5
                    )
            )
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

// MARK: - Preview

#Preview("FailedView — token revoked") {
    FailedView(reason: "Token revoked")
        .padding(20)
        .background(Color.red.opacity(0.15))
}

#Preview("FailedView — network error") {
    FailedView(reason: "Network connection lost")
        .padding(20)
        .background(Color.red.opacity(0.15))
}
