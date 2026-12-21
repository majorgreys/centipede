import SwiftUI

// MARK: - NoZonesView

/// Shown while connected to a Core that has no zones and no zone is
/// selected ("first available"): typically Roon was quit on the only device
/// with a zone. Quiet, like `AwayView`: the zone comes back by itself.
struct NoZonesView: View {
    var onPrefs: () -> Void = {}

    var body: some View {
        PopoverShell {
            VStack(spacing: 4) {
                Text("No Roon zones")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(0.7))
                    .accessibilityIdentifier("noZones.message")

                Text("A zone shows up here when a Roon device or output is on.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.primary.opacity(0.55))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 20)
            .padding(.top, 22)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity)
        } footer: {
            PopoverFooter(dimmed: true, onPrefs: onPrefs)
        }
    }
}

// MARK: - Preview

#Preview("NoZonesView") {
    NoZonesView()
        .padding(20)
        .background(Color.gray.opacity(0.15))
}
