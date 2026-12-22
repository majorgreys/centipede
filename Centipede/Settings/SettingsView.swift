import SwiftUI
import AppKit
import RoonKit

struct SettingsView: View {
    @ObservedObject var prefs: Preferences
    @ObservedObject var chatgpt: ChatGPTSettingsModel
    /// The global Ask shortcut's registration (for "in use" under the picker).
    var askHotkey: AskHotkeyController? = nil
    var availableZones: [Zone]
    var selectedZoneId: String?
    /// The saved Core address; empty while the Core is found automatically.
    var coreAddress: String = ""
    /// Saves the address and connects. Returns nil, or what to tell the user.
    var onConnectToCore: (String) -> String? = { _ in nil }
    var onSelectDefaultZone: (String?) -> Void
    var onResetPairing: () -> Void
    var onToggleLogin: (Bool) -> Void
    var onOpenLogs: () -> Void

    @State private var confirmingReset = false
    @State private var address = ""
    @State private var addressError: String?
    @State private var connectedTo: String?

    private var chatgptSignedIn: Bool {
        if case .signedIn = chatgpt.state { return true }
        return false
    }

    private var trimmedAddress: String {
        address.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func connect() {
        guard !trimmedAddress.isEmpty else { return }
        addressError = onConnectToCore(trimmedAddress)
        connectedTo = addressError == nil ? trimmedAddress : nil
    }

    private var pickerSelection: Binding<String?> {
        Binding(
            get: { selectedZoneId },
            set: { onSelectDefaultZone($0) }
        )
    }

    var body: some View {
        Form {
            Section {
                HStack {
                    TextField("Address", text: $address, prompt: Text("Found automatically"))
                        .onSubmit(connect)
                        .onChange(of: address) { addressError = nil; connectedTo = nil }
                        .accessibilityIdentifier("settings.coreAddress")
                    Button("Connect", action: connect)
                        .disabled(trimmedAddress.isEmpty || trimmedAddress == connectedTo)
                        .accessibilityIdentifier("settings.coreConnect")
                }
                if let addressError {
                    Text(addressError)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.red)
                } else if connectedTo != nil {
                    Text("Saved. Centipede is connecting; approve it in Roon under Settings → Extensions if it asks.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Roon Core")
            } footer: {
                Text("If Centipede doesn't find your Core, enter its IP address or host name, like 192.168.1.20.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            Section("Default Zone") {
                if availableZones.isEmpty {
                    Text("No zones discovered yet — connect to a Roon Core first.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Default zone", selection: pickerSelection) {
                        Text("None (use first available)")
                            .tag(String?.none)
                        ForEach(availableZones) { zone in
                            Text(zone.displayName).tag(Optional(zone.id.rawValue))
                        }
                    }
                    .pickerStyle(.menu)
                }
            }
            Section {
                Toggle("Show the playing track in the menu bar", isOn: $prefs.showMenuBarTitle)
                Picker("Show", selection: $prefs.menuBarTitleContent) {
                    ForEach(MenuBarTitleContent.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.menu)
                .disabled(!prefs.showMenuBarTitle)
                Picker("Width", selection: $prefs.menuBarTitleWidth) {
                    ForEach(MenuBarTitleWidth.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.menu)
                .disabled(!prefs.showMenuBarTitle)
                Picker("When paused", selection: $prefs.menuBarTitlePaused) {
                    ForEach(MenuBarTitlePaused.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.menu)
                .disabled(!prefs.showMenuBarTitle)
                Toggle("Hide the icon while the track shows", isOn: $prefs.menuBarHideIcon)
                    .disabled(!prefs.showMenuBarTitle)
            } header: {
                Text("Experimental")
            } footer: {
                Text("Shows the track beside the icon. The width changes with each track unless set to Fixed. A hidden icon comes back whenever there's no track to show.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            Section("Popover") {
                Toggle("Show track list or queue", isOn: $prefs.showTrackList)
                Toggle("Show track lengths", isOn: $prefs.showTrackLengths)
                    .disabled(!prefs.showTrackList)
                Toggle("Show \"Track N of M\"", isOn: $prefs.showTrackPosition)
                Toggle("Show volume slider", isOn: $prefs.showVolumeSlider)
            }
            Section("Behavior") {
                Toggle("Launch at login", isOn: Binding(
                    get: { prefs.launchAtLogin },
                    set: { v in prefs.launchAtLogin = v; onToggleLogin(v) }
                ))
            }
            ChatGPTSettingsSection(model: chatgpt,
                                   shortcut: AskShortcutRows(prefs: prefs, failed: askHotkey?.failed,
                                                             signedIn: chatgptSignedIn))
            Section {
                Button("Reset pairing", role: .destructive) {
                    confirmingReset = true
                }
                .confirmationDialog(
                    "Reset pairing with the Roon Core?",
                    isPresented: $confirmingReset,
                    titleVisibility: .visible
                ) {
                    Button("Reset Pairing", role: .destructive, action: onResetPairing)
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Centipede will forget its registration and you'll need to approve it again in Roon's extension list.")
                }
            }
            Section {
                LabeledContent("Version") {
                    Text("Centipede v\(AppVersion.display)").foregroundStyle(.secondary)
                }
                Button("Open logs", action: onOpenLogs).buttonStyle(.link)
            }
            Section {
                Button("Quit Centipede") { NSApp.terminate(nil) }
                    .keyboardShortcut("q", modifiers: .command)
            }
        }
        .formStyle(.grouped)
        .frame(width: 360)
        .padding()
        .onAppear {
            address = coreAddress
            connectedTo = coreAddress.isEmpty ? nil : coreAddress
        }
    }
}

#Preview {
    SettingsView(
        prefs: Preferences(),
        chatgpt: ChatGPTSettingsModel(service: nil),
        availableZones: [],
        selectedZoneId: nil,
        onSelectDefaultZone: { _ in },
        onResetPairing: {},
        onToggleLogin: { _ in },
        onOpenLogs: {}
    )
}
