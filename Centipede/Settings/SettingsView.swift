import SwiftUI
import AppKit
import RoonKit

struct SettingsView: View {
    @ObservedObject var prefs: Preferences
    var availableZones: [Zone]
    var selectedZoneId: String?
    var onSelectDefaultZone: (String?) -> Void
    var onResetPairing: () -> Void
    var onToggleLogin: (Bool) -> Void
    var onOpenLogs: () -> Void

    @State private var confirmingReset = false

    private var pickerSelection: Binding<String?> {
        Binding(
            get: { selectedZoneId },
            set: { onSelectDefaultZone($0) }
        )
    }

    var body: some View {
        Form {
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
                    Text("Centipede v0.1.0").foregroundStyle(.secondary)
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
    }
}

#Preview {
    SettingsView(
        prefs: Preferences(),
        availableZones: [],
        selectedZoneId: nil,
        onSelectDefaultZone: { _ in },
        onResetPairing: {},
        onToggleLogin: { _ in },
        onOpenLogs: {}
    )
}
