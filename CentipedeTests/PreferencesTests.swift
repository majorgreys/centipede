import XCTest
@testable import CentipedeUITestHost  // fixture host (same Centipede/ sources); see project.yml

/// Defaults of the popover settings, read from an empty store (the fixture
/// host's own defaults domain holds values written by fixture states).
@MainActor
final class PreferencesTests: XCTestCase {
    private var suiteName = ""
    private var store: UserDefaults!

    override func setUp() async throws {
        suiteName = "io.github.majorgreys.Centipede.tests.\(UUID().uuidString)"
        store = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDown() async throws {
        store.removePersistentDomain(forName: suiteName)
    }

    func test_showVolumeSlider_defaultsOff() {
        XCTAssertFalse(Preferences.Defaults.showVolumeSlider)
        XCTAssertFalse(Preferences(store: store).showVolumeSlider)
    }

    func test_otherPopoverElements_defaultOn() {
        let prefs = Preferences(store: store)
        XCTAssertTrue(prefs.showTrackList)
        XCTAssertTrue(prefs.showTrackLengths)
        XCTAssertTrue(prefs.showTrackPosition)
        XCTAssertTrue(prefs.needsQueue)
    }

    func test_showVolumeSlider_persistsWhenTurnedOn() {
        Preferences(store: store).showVolumeSlider = true
        XCTAssertTrue(Preferences(store: store).showVolumeSlider)
        XCTAssertEqual(store.object(forKey: PreferencesKey.showVolumeSlider.rawValue) as? Bool, true)
    }

    // MARK: Menu bar title (experimental)

    func test_menuBarTitle_defaults() {
        let prefs = Preferences(store: store)
        XCTAssertFalse(prefs.showMenuBarTitle)
        XCTAssertEqual(prefs.menuBarTitleContent, .titleAndArtist)
        XCTAssertEqual(prefs.menuBarTitleWidth, .fit)
        XCTAssertFalse(prefs.menuBarHideIcon)
        XCTAssertEqual(prefs.menuBarTitlePaused, .dim)
    }

    func test_menuBarTitle_persists() {
        let prefs = Preferences(store: store)
        prefs.showMenuBarTitle = true
        prefs.menuBarTitleContent = .artist
        prefs.menuBarTitleWidth = .fixed
        prefs.menuBarHideIcon = true
        prefs.menuBarTitlePaused = .clearAfter5Minutes
        let reread = Preferences(store: store)
        XCTAssertTrue(reread.menuBarHideIcon)
        XCTAssertEqual(reread.menuBarTitlePaused, .clearAfter5Minutes)
        XCTAssertEqual(store.string(forKey: PreferencesKey.menuBarTitlePaused.rawValue), "clear5m")
        XCTAssertEqual(reread.menuBarTitleOptions,
                       MenuBarTitleOptions(content: .artist, width: .fixed, hideIcon: true, paused: .clearAfter5Minutes))
        XCTAssertTrue(reread.showMenuBarTitle)
        XCTAssertEqual(reread.menuBarTitleContent, .artist)
        XCTAssertEqual(reread.menuBarTitleWidth, .fixed)
        XCTAssertEqual(store.string(forKey: PreferencesKey.menuBarTitleWidth.rawValue), "fixed")
    }

    func test_menuBarTitlePaused_delays() {
        XCTAssertNil(MenuBarTitlePaused.dim.clearAfter)
        XCTAssertEqual(MenuBarTitlePaused.clearAfter1Minute.clearAfter, .seconds(60))
        XCTAssertEqual(MenuBarTitlePaused.clearAfter5Minutes.clearAfter, .seconds(300))
        XCTAssertEqual(MenuBarTitlePaused.clearAfter15Minutes.clearAfter, .seconds(900))
    }

    func test_hotkeyPrefsDefaults() {
        let prefs = Preferences(store: store)
        XCTAssertFalse(prefs.askHotkeyEnabled)
        XCTAssertEqual(prefs.askHotkey, .controlOptionCommandSpace)
        prefs.askHotkeyEnabled = true
        prefs.askHotkey = .controlOptionCommandA
        let again = Preferences(store: store)
        XCTAssertTrue(again.askHotkeyEnabled)
        XCTAssertEqual(again.askHotkey, .controlOptionCommandA)
    }
}
