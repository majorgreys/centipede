import SwiftUI

// MARK: - AwaitingPairingView

/// Shown after the user's Roon Core has been found but the extension hasn't been approved yet.
/// Layout: orange badge + title → body copy → spinner + microcopy. Footer-row: Cancel link.
struct AwaitingPairingView: View {
    var onCancel: () -> Void = {}

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        PopoverShell {
            VStack(alignment: .leading, spacing: 0) {
                // Badge + title row
                HStack(spacing: 8) {
                    // 28×28 orange-tinted rounded-rect badge
                    ZStack {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.orange.opacity(colorScheme == .dark ? 0.14 : 0.24))
                        Image(systemName: "puzzlepiece.extension")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.orange)
                    }
                    .frame(width: 28, height: 28)

                    Text("Waiting for pairing")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                }
                .padding(.bottom, 14)

                // Body copy
                (Text("Open Roon → ")
                    + Text("Settings → Extensions").fontWeight(.semibold)
                    + Text(" and approve ")
                    + Text("centipede").bold()
                    + Text("."))
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.primary.opacity(0.60))
                    .lineSpacing(2)
                    // The one step the user must take: wrap, never truncate.
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 14)

                // Spinner + microcopy
                HStack(spacing: 8) {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .controlSize(.small)
                        .scaleEffect(0.875)
                        .frame(width: 14, height: 14)

                    Text("Listening for approval…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.primary.opacity(0.55))
                }
            }
            // Tile, copy and spinner share the popover's 14 pt leading edge.
            .padding(.horizontal, PopoverSize.padding)
            .padding(.top, 20)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, alignment: .leading)

            // Separator + cancel row
            Divider()
                .opacity(0.5)

            HStack {
                Spacer()
                LinkButton(title: "Cancel", action: onCancel)
            }
            .padding(.horizontal, PopoverSize.padding)
            .padding(.vertical, 9)
        }
    }
}

// MARK: - Preview

#Preview("AwaitingPairingView") {
    AwaitingPairingView(onCancel: {})
        .padding(20)
        .background(Color.indigo.opacity(0.2))
}
