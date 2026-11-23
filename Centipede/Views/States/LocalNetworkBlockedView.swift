import SwiftUI
import AppKit

// MARK: - LocalNetworkBlockedView

/// Shown when macOS denies the app Local Network access (URLError -1009).
/// Re-pairing won't help — the user has to grant in System Settings.
struct LocalNetworkBlockedView: View {
    var onPrefs: () -> Void = {}

    private func openLocalNetworkSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") {
            NSWorkspace.shared.open(url)
        }
    }

    var body: some View {
        PopoverShell {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 9) {
                    Image(systemName: "lock.shield")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(.orange)

                    Text("Local Network access required")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                }
                .padding(.bottom, 6)

                Text("macOS is blocking Centipede from reaching your Roon Core. Allow it in System Settings → Privacy & Security → Local Network.")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.primary.opacity(0.60))
                    .lineSpacing(2)
                    .padding(.leading, 23)
                    .padding(.bottom, 14)

                Button(action: openLocalNetworkSettings) {
                    Text("Open Local Network Settings")
                        .font(.system(size: 12.5, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
                .tint(.accentColor)
            }
            .padding(.horizontal, 18)
            .padding(.top, 20)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity)
        } footer: {
            PopoverFooter(dimmed: true, onPrefs: onPrefs)
        }
    }
}

// MARK: - Preview

#Preview("LocalNetworkBlockedView") {
    LocalNetworkBlockedView()
        .padding(20)
        .background(Color.orange.opacity(0.15))
}
