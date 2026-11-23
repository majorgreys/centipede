import SwiftUI

// MARK: - AwayView

/// Shown while the Roon Core isn't reachable (laptop off the home network).
/// Deliberately quiet: one gray line and "Check for Updates…", no warning
/// icon, no call to action.
///
/// The update item is a seam for Sparkle: it
/// stays disabled unless the caller passes `canCheckForUpdates: true`, and
/// Sparkle's gate keeps checks off while away anyway.
struct AwayView: View {
    var canCheckForUpdates: Bool = false
    var onCheckForUpdates: () -> Void = {}
    var onPrefs: () -> Void = {}

    var body: some View {
        PopoverShell {
            VStack(spacing: 10) {
                Text("Roon Core not reachable")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.primary.opacity(0.55))
                    .accessibilityIdentifier("away.message")

                Button("Check for Updates…", action: onCheckForUpdates)
                    .buttonStyle(.link)
                    .font(.system(size: 12))
                    .disabled(!canCheckForUpdates)
                    .accessibilityIdentifier("away.checkForUpdates")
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

#Preview("AwayView") {
    AwayView()
        .padding(20)
        .background(Color.gray.opacity(0.15))
}
