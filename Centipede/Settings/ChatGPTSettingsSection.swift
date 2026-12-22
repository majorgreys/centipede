import SwiftUI
import CentipedeAsk

/// The "Ask" section of Settings: sign in with ChatGPT, pick a model, sign out.
struct ChatGPTSettingsSection: View {
    @ObservedObject var model: ChatGPTSettingsModel
    /// The global shortcut rows, shown in every sign-in state.
    var shortcut: AskShortcutRows? = nil

    private static let usageURL = URL(string: "https://chatgpt.com/settings/usage")!

    var body: some View {
        Section {
            switch model.state {
            case .unavailable:
                Text("Sign-in isn't available in this build.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            case .signedOut:
                signInButton
                if model.canUseDifferentAccount { differentAccountButton }
            case .signingIn:
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Waiting for your browser…")
                    Spacer()
                    Button("Cancel", action: model.cancelSignIn)
                        .accessibilityIdentifier("settings.chatgptCancel")
                }
            case let .signedIn(email, plan, planUsageEnabled, chosen):
                if let email {
                    LabeledContent("Account") { Text(email).foregroundStyle(.secondary) }
                }
                if let plan, !plan.isEmpty {
                    LabeledContent("Plan") { Text(plan.capitalized).foregroundStyle(.secondary) }
                }
                if planUsageEnabled {
                    modelPicker(chosen: chosen)
                } else {
                    Text("ChatGPT plan use isn't enabled for Centipede")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    signInButton
                }
                Button(model.signingOut ? "Signing out…" : "Sign out", action: model.signOut)
                    .disabled(model.signingOut)
                    .accessibilityIdentifier("settings.chatgptSignOut")
                differentAccountButton
            }
            if let message = model.message {
                Text(message)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.red)
            }
            if let shortcut { shortcut }
        } header: {
            Text("Ask")
        } footer: {
            VStack(alignment: .leading, spacing: 2) {
                Text("Asks send what you type, today's date, the zone's name and state, what's playing, the next few queued tracks, your mood names, and the results of the lookups ChatGPT makes (search, library, playlists and history, plus listening stats when set up) to OpenAI. They count toward your ChatGPT plan's limits.")
                Link("Usage", destination: Self.usageURL)
            }
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
        }
        // The status is read here, not at app launch.
        .onAppear(perform: model.appear)
    }

    private var signInButton: some View {
        Button("Continue with ChatGPT", action: model.signIn)
            .accessibilityIdentifier("settings.chatgptSignIn")
    }

    private var differentAccountButton: some View {
        Button("Use a different account…", action: model.useDifferentAccount)
            .accessibilityIdentifier("settings.chatgptOtherAccount")
    }

    private func modelPicker(chosen: String?) -> some View {
        let selection = Binding<String>(
            get: { chosen ?? "" },
            set: { model.selectModel($0) }
        )
        return Picker("Model", selection: selection) {
            if chosen == nil || !model.models.contains(where: { $0.slug == chosen }) {
                Text(chosen ?? "Default").tag(chosen ?? "")
            }
            ForEach(model.models, id: \.slug) { Text($0.displayName).tag($0.slug) }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("settings.chatgptModel")
    }
}

/// Settings → Ask: a global shortcut that opens the popover in Ask mode.
/// Off by default; the picker follows the toggle, and both need sign-in.
struct AskShortcutRows: View {
    @ObservedObject var prefs: Preferences
    /// The preset macOS refused, if any.
    var failed: AskHotkey?
    /// Signed in with ChatGPT: the shortcut works only then.
    var signedIn: Bool

    var body: some View {
        Toggle("Open Ask with a shortcut", isOn: $prefs.askHotkeyEnabled)
            .disabled(!signedIn)
        Picker("Shortcut", selection: $prefs.askHotkey) {
            ForEach(AskHotkey.allCases, id: \.self) { Text($0.label).tag($0) }
        }
        .disabled(!signedIn || !prefs.askHotkeyEnabled)
        if !signedIn {
            Text("Sign in to use a shortcut.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        if let failed {
            Text("\(failed.label) is in use by another app. Pick another shortcut.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
    }
}
