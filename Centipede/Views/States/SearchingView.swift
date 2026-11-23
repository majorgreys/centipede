import SwiftUI

// MARK: - SearchingView

/// Shown while RoonKit is discovering a Roon Core on the local network.
/// Layout: centered spinner → headline → sub-copy → "Enter host manually" link.
struct SearchingView: View {
    var onManualHost: () -> Void = {}

    var body: some View {
        PopoverShell {
            VStack(spacing: 0) {
                // Spinner
                ProgressView()
                    .progressViewStyle(.circular)
                    .scaleEffect(1.4)
                    .padding(.bottom, 14)

                // Headline
                Text("Looking for Roon Core…")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .padding(.bottom, 4)

                // Sub-copy
                Text("Searching the local network.")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.primary.opacity(0.60))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.bottom, 14)

                // Manual host entry link
                LinkButton(title: "Enter host manually", action: onManualHost)
            }
            .padding(.horizontal, 20)
            .padding(.top, 26)
            .padding(.bottom, 18)
            .frame(maxWidth: .infinity)
        } footer: {
            PopoverFooter(dimmed: true)
        }
    }
}

// MARK: - Preview

#Preview("SearchingView") {
    SearchingView(onManualHost: {})
        .padding(20)
        .background(Color.purple.opacity(0.2))
}
