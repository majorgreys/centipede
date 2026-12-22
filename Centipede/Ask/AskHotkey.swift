import Carbon.HIToolbox
import Foundation

/// The shortcuts Settings → Ask offers for opening Ask from any app. Not
/// ⌃⌥Space: macOS uses it to switch input sources, and `RegisterEventHotKey`
/// doesn't fail on macOS's own shortcuts, so it would look set and do nothing.
enum AskHotkey: String, CaseIterable {
    case controlOptionCommandSpace, controlOptionCommandK, controlOptionCommandA

    static let `default` = AskHotkey.controlOptionCommandSpace

    var label: String {
        switch self {
        case .controlOptionCommandSpace: "⌃⌥⌘Space"
        case .controlOptionCommandK: "⌃⌥⌘K"
        case .controlOptionCommandA: "⌃⌥⌘A"
        }
    }

    /// The virtual key code (`kVK_*`).
    var keyCode: UInt32 {
        switch self {
        case .controlOptionCommandSpace: UInt32(kVK_Space)
        case .controlOptionCommandK: UInt32(kVK_ANSI_K)
        case .controlOptionCommandA: UInt32(kVK_ANSI_A)
        }
    }

    /// Carbon modifier flags: ⌃⌥⌘ for every preset.
    var carbonModifiers: UInt32 { UInt32(controlKey | optionKey | cmdKey) }
}
