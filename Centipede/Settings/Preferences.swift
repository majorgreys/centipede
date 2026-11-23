import Foundation
import SwiftUI

enum PreferencesKey: String {
    case launchAtLogin
    case showTrackList
    case showTrackLengths
    case showTrackPosition
    case showVolumeSlider
}

@MainActor
final class Preferences: ObservableObject {
    /// Values used until the user changes a setting. The volume slider is the
    /// only popover element that starts off (fixed-volume outputs such as
    /// HQPlayer have no use for it); with it off, the M shortcut and
    /// scroll-wheel volume are off too.
    enum Defaults {
        static let launchAtLogin = false
        static let showTrackList = true
        static let showTrackLengths = true
        static let showTrackPosition = true
        static let showVolumeSlider = false
    }

    @AppStorage var launchAtLogin: Bool
    @AppStorage var showTrackList: Bool
    @AppStorage var showTrackLengths: Bool
    @AppStorage var showTrackPosition: Bool
    @AppStorage var showVolumeSlider: Bool

    /// `store`: nil = `UserDefaults.standard`; tests pass their own suite.
    init(store: UserDefaults? = nil) {
        func storage(_ key: PreferencesKey, _ value: Bool) -> AppStorage<Bool> {
            AppStorage(wrappedValue: value, key.rawValue, store: store)
        }
        _launchAtLogin = storage(.launchAtLogin, Defaults.launchAtLogin)
        _showTrackList = storage(.showTrackList, Defaults.showTrackList)
        _showTrackLengths = storage(.showTrackLengths, Defaults.showTrackLengths)
        _showTrackPosition = storage(.showTrackPosition, Defaults.showTrackPosition)
        _showVolumeSlider = storage(.showVolumeSlider, Defaults.showVolumeSlider)
    }

    /// The queue subscription (and the album lookup it drives) is needed only
    /// when the list or the "Track N of M" caption is shown.
    var needsQueue: Bool { showTrackList || showTrackPosition }
}
