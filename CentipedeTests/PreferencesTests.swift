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
}
