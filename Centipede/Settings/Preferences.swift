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
    case menuBarHideIcon
    case menuBarTitlePaused
    case askHotkeyEnabled
    case askHotkey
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

/// What the menu bar title does while the track is paused or stopped:
/// dims (as in 0.2.0), or dims and then goes after a while.
enum MenuBarTitlePaused: String, CaseIterable {
    case dim
    case clearAfter1Minute = "clear1m"
    case clearAfter5Minutes = "clear5m"
    case clearAfter15Minutes = "clear15m"

    var label: String {
        switch self {
        case .dim: "Dim the text"
        case .clearAfter1Minute: "Clear after 1 minute"
        case .clearAfter5Minutes: "Clear after 5 minutes"
        case .clearAfter15Minutes: "Clear after 15 minutes"
        }
    }

    /// How long the dimmed text stays; nil = for as long as it's paused.
    var clearAfter: Duration? {
        switch self {
        case .dim: nil
        case .clearAfter1Minute: .seconds(60)
        case .clearAfter5Minutes: .seconds(5 * 60)
        case .clearAfter15Minutes: .seconds(15 * 60)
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
        static let menuBarHideIcon = false
        static let menuBarTitlePaused = MenuBarTitlePaused.dim
        /// A global shortcut that opens Ask; off until turned on.
        static let askHotkeyEnabled = false
        static let askHotkey = AskHotkey.default
    }

    @AppStorage var launchAtLogin: Bool
    @AppStorage var showTrackList: Bool
    @AppStorage var showTrackLengths: Bool
    @AppStorage var showTrackPosition: Bool
    @AppStorage var showVolumeSlider: Bool
    @AppStorage var showMenuBarTitle: Bool
    @AppStorage var menuBarTitleContent: MenuBarTitleContent
    @AppStorage var menuBarTitleWidth: MenuBarTitleWidth
    @AppStorage var menuBarHideIcon: Bool
    @AppStorage var menuBarTitlePaused: MenuBarTitlePaused
    @AppStorage var askHotkeyEnabled: Bool
    @AppStorage var askHotkey: AskHotkey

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
        _menuBarHideIcon = storage(.menuBarHideIcon, Defaults.menuBarHideIcon)
        _menuBarTitlePaused = AppStorage(
            wrappedValue: Defaults.menuBarTitlePaused, PreferencesKey.menuBarTitlePaused.rawValue, store: store)
        _askHotkeyEnabled = storage(.askHotkeyEnabled, Defaults.askHotkeyEnabled)
        _askHotkey = AppStorage(wrappedValue: Defaults.askHotkey, PreferencesKey.askHotkey.rawValue, store: store)
    }

    /// The queue subscription (and the album lookup it drives) is needed only
    /// when the list or the "Track N of M" caption is shown.
    var needsQueue: Bool { showTrackList || showTrackPosition }

    /// The menu bar title settings for `Player`; nil while the setting is off.
    var menuBarTitleOptions: MenuBarTitleOptions? {
        guard showMenuBarTitle else { return nil }
        return MenuBarTitleOptions(content: menuBarTitleContent, width: menuBarTitleWidth,
                                   hideIcon: menuBarHideIcon, paused: menuBarTitlePaused)
    }
}
