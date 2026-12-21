import Foundation
import SwiftUI

enum PreferencesKey: String {
    case launchAtLogin
    case showTrackList
    case showTrackLengths
    case showTrackPosition
    case showVolumeSlider
    case showMenuBarTitle
    case menuBarTitleContent
    case menuBarTitleWidth
}

/// What the experimental menu bar title shows.
enum MenuBarTitleContent: String, CaseIterable {
    case titleAndArtist, title, artist

    var label: String {
        switch self {
        case .titleAndArtist: "Title and artist"
        case .title: "Title"
        case .artist: "Artist"
        }
    }
}

/// How wide the status item is while the menu bar title shows: as wide as
/// the text (neighbours shift on each track), or always the full cap.
enum MenuBarTitleWidth: String, CaseIterable {
    case fit, fixed

    var label: String {
        switch self {
        case .fit: "Fit the text"
        case .fixed: "Fixed"
        }
    }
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
        /// Experimental: the playing track beside the menu bar icon.
        static let showMenuBarTitle = false
        static let menuBarTitleContent = MenuBarTitleContent.titleAndArtist
        static let menuBarTitleWidth = MenuBarTitleWidth.fit
    }

    @AppStorage var launchAtLogin: Bool
    @AppStorage var showTrackList: Bool
    @AppStorage var showTrackLengths: Bool
    @AppStorage var showTrackPosition: Bool
    @AppStorage var showVolumeSlider: Bool
    @AppStorage var showMenuBarTitle: Bool
    @AppStorage var menuBarTitleContent: MenuBarTitleContent
    @AppStorage var menuBarTitleWidth: MenuBarTitleWidth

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
        _showMenuBarTitle = storage(.showMenuBarTitle, Defaults.showMenuBarTitle)
        _menuBarTitleContent = AppStorage(
            wrappedValue: Defaults.menuBarTitleContent, PreferencesKey.menuBarTitleContent.rawValue, store: store)
        _menuBarTitleWidth = AppStorage(
            wrappedValue: Defaults.menuBarTitleWidth, PreferencesKey.menuBarTitleWidth.rawValue, store: store)
    }

    /// The queue subscription (and the album lookup it drives) is needed only
    /// when the list or the "Track N of M" caption is shown.
    var needsQueue: Bool { showTrackList || showTrackPosition }

    /// The menu bar title settings for `Player`; nil while the setting is off.
    var menuBarTitleOptions: MenuBarTitleOptions? {
        showMenuBarTitle ? MenuBarTitleOptions(content: menuBarTitleContent, width: menuBarTitleWidth) : nil
    }
}
