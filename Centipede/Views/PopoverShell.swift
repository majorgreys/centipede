import SwiftUI
import AppKit

// MARK: - Popover sizing

/// The popover is a fixed 340pt wide in every state, so it doesn't change
/// width when the state changes. Every view that sets its own frame (rather
/// than going through `PopoverShell`) uses `.frame(width: PopoverSize.width)`.
enum PopoverSize {
    static let width: CGFloat = 340
    /// Horizontal padding for every block in the popover.
    static let padding: CGFloat = 14
}

// MARK: - PopoverBackground

/// The popover's backdrop: `.regularMaterial` under a mostly opaque tint.
///
/// The material alone takes its lightness from whatever is behind the popover:
/// in dark mode it goes from about 13% gray over a dark window to about 50%
/// gray over a white one, where 55% text drops to 2:1. The tint keeps the
/// backdrop within a narrow range, so the text opacities used in the popover
/// hold their contrast over any window.
struct PopoverBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    /// Share of the backdrop that is the solid tint, not the material.
    static let tintOpacity = 0.8

    var body: some View {
        Rectangle()
            .fill(.regularMaterial)
            .overlay((colorScheme == .dark ? Color(white: 0.11) : Color(white: 0.96))
                .opacity(Self.tintOpacity))
    }
}

// MARK: - PopoverShell

/// The shared popover container: `PopoverBackground`, 340pt wide,
/// optional banner at top, optional footer at bottom, main content in between.
struct PopoverShell<Content: View, Banner: View, Footer: View>: View {
    let banner: Banner
    let content: Content
    let footer: Footer

    init(
        @ViewBuilder content: () -> Content,
        @ViewBuilder banner: () -> Banner = { EmptyView() },
        @ViewBuilder footer: () -> Footer = { EmptyView() }
    ) {
        self.banner = banner()
        self.content = content()
        self.footer = footer()
    }

    var body: some View {
        VStack(spacing: 0) {
            banner
            content
            footer
        }
        .frame(width: PopoverSize.width)
        .background { PopoverBackground() }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - PopoverFooter

/// Slim bottom row (30pt + 0.5pt hairline): zone name on the left, the Ask
/// pill (when `DropdownView` sets one) and the gear menu (Settings…, Check
/// for Updates…, Quit Centipede) on the right. With no zone (searching, zone
/// unavailable, failed) the left side is empty.
struct PopoverFooter: View {
    var zoneName: String? = nil
    var dimmed: Bool = false
    var onPrefs: () -> Void = {}
    /// From `DropdownView`; disabled while the Core isn't reachable.
    @Environment(\.updateCheck) private var updateCheck
    /// From `DropdownView`: signed in, with a zone on screen.
    @Environment(\.askPill) private var askPill: AskPill?

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 0.5)

            HStack(spacing: 5) {
                if let zoneName {
                    Image(systemName: "hifispeaker")
                        .font(.system(size: 11, weight: .regular))
                    Text(zoneName)
                        .font(.system(size: 11.5))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 12)

                if let askPill {
                    AskPillButton(pill: askPill)
                        .padding(.trailing, 6)
                }

                // Gear menu — Settings… + Quit Centipede. Replaces the bare gear button
                // so users have a discoverable Quit affordance.
                Menu {
                    Button("Settings…", action: onPrefs)
                        .keyboardShortcut(",", modifiers: .command)
                    if let updateCheck {
                        Button("Check for Updates…", action: updateCheck.perform)
                            .disabled(!updateCheck.enabled)
                    }
                    Divider()
                    Button("Quit Centipede") {
                        NSApp.terminate(nil)
                    }
                    .keyboardShortcut("q", modifiers: .command)
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundStyle(Color.primary.opacity(0.55))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Settings and Quit")
                .accessibilityIdentifier("footer.gear")
            }
            .foregroundStyle(Color.primary.opacity(0.55))
            .padding(.horizontal, PopoverSize.padding)
            .frame(height: 30)
        }
        .opacity(dimmed ? 0.6 : 1)
    }
}

// MARK: - Preview

#Preview("PopoverShell + PopoverFooter") {
    PopoverShell {
        Text("Main content goes here")
            .font(.system(size: 13))
            .padding(24)
            .foregroundStyle(.primary)
    } footer: {
        PopoverFooter(zoneName: "Office")
    }
    .padding(20)
    .background(Color(nsColor: .windowBackgroundColor))
}
