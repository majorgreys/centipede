import XCTest
import SwiftUI
import ViewInspector
@testable import CentipedeUITestHost  // fixture host (same Centipede/ sources); see project.yml
import RoonKit

/// Fast content/state checks on SwiftUI views via ViewInspector. For pixel
/// fidelity use `make ui-shots` (real popover screenshots).
@MainActor
final class ViewInspectionTests: XCTestCase {
    private func playingZone() throws -> Zone {
        let json = """
        {
          "zone_id": "office", "display_name": "Office", "state": "playing",
          "now_playing": {
            "three_line": {"line1": "Roygbiv", "line2": "Boards of Canada", "line3": "Music Has the Right to Children"},
            "length": 151, "seek_position": 62
          },
          "is_seek_allowed": true, "is_pause_allowed": true, "is_play_allowed": true,
          "is_previous_allowed": true, "is_next_allowed": true, "outputs": []
        }
        """
        return try RoonJSON.decoder.decode(Zone.self, from: Data(json.utf8))
    }

    private func nowPlaying(
        isPlaying: Bool, volume: Zone.Volume? = nil, caption: String? = nil
    ) throws -> NowPlayingView {
        NowPlayingView(
            zone: try playingZone(),
            isPlaying: isPlaying,
            artwork: nil,
            elapsedSec: 62,
            totalSec: 151,
            volume: volume,
            withReconnectingBanner: false,
            caption: caption
        )
    }

    private let someVolume = Zone.Volume(value: -35, min: -80, max: -3, isMuted: false)

    func test_searchingView_showsHeadline() throws {
        XCTAssertNoThrow(try SearchingView().inspect().find(text: "Looking for Roon Core…"))
    }

    func test_nowPlaying_showsTrackMetadata() throws {
        let view = try nowPlaying(isPlaying: true)
        XCTAssertNoThrow(try view.inspect().find(text: "Roygbiv"))
        XCTAssertNoThrow(try view.inspect().find(text: "Boards of Canada"))
        XCTAssertNoThrow(try view.inspect().find(text: "Office"))
    }

    func test_nowPlaying_playPauseLabelTracksState() throws {
        let playing = try nowPlaying(isPlaying: true).inspect()
            .find(viewWithAccessibilityIdentifier: "transport.playPause")
        XCTAssertEqual(try playing.accessibilityLabel().string(), "Pause")

        let paused = try nowPlaying(isPlaying: false).inspect()
            .find(viewWithAccessibilityIdentifier: "transport.playPause")
        XCTAssertEqual(try paused.accessibilityLabel().string(), "Play")
    }

    func test_nowPlaying_volumeSliderFollowsVolume() throws {
        XCTAssertNoThrow(try nowPlaying(isPlaying: true, volume: someVolume).inspect()
            .find(viewWithAccessibilityIdentifier: "volume.slider"))
        XCTAssertThrowsError(try nowPlaying(isPlaying: true, volume: nil).inspect()
            .find(viewWithAccessibilityIdentifier: "volume.slider"))
        XCTAssertThrowsError(try nowPlaying(isPlaying: true, volume: nil).inspect()
            .find(viewWithAccessibilityIdentifier: "volume.mute"))
    }

    func test_nowPlaying_captionOnlyWhenGiven() throws {
        XCTAssertNoThrow(try nowPlaying(isPlaying: true, caption: "Track 7 of 17").inspect()
            .find(text: "Track 7 of 17"))
        XCTAssertThrowsError(try nowPlaying(isPlaying: true).inspect()
            .find(viewWithAccessibilityIdentifier: "header.caption"))
    }

    func test_settings_versionComesFromTheBundle() throws {
        let plist = Bundle.main.infoDictionary
        let short = try XCTUnwrap(plist?["CFBundleShortVersionString"] as? String)
        let build = try XCTUnwrap(plist?["CFBundleVersion"] as? String)
        XCTAssertEqual(AppVersion.short, short)
        XCTAssertEqual(AppVersion.display, "\(short) (\(build))")
        let view = SettingsView(
            prefs: Preferences(), chatgpt: ChatGPTSettingsModel(service: nil), availableZones: [], selectedZoneId: nil,
            onSelectDefaultZone: { _ in }, onResetPairing: {}, onToggleLogin: { _ in }, onOpenLogs: {}
        )
        XCTAssertNoThrow(try view.inspect().find(text: "Centipede v\(short) (\(build))"))
    }

    func test_footer_hasNoOpenRoon() throws {
        XCTAssertThrowsError(try nowPlaying(isPlaying: true).inspect().find(text: "Open Roon"))
    }

    func test_idle_showsNothingPlayingCard() throws {
        let zone = Zone(
            id: ZoneID(rawValue: "office"), displayName: "Office", state: .stopped, nowPlaying: nil,
            isSeekAllowed: false, isPauseAllowed: false, isPlayAllowed: true,
            isPreviousAllowed: false, isNextAllowed: false, outputs: []
        )
        let view = IdleView(zone: zone, volume: someVolume)
        XCTAssertNoThrow(try view.inspect().find(text: "Nothing playing"))
        XCTAssertNoThrow(try view.inspect().find(text: "Office"))
        XCTAssertNoThrow(try view.inspect().find(viewWithAccessibilityIdentifier: "volume.slider"))
        XCTAssertThrowsError(try IdleView(zone: zone, volume: nil).inspect()
            .find(viewWithAccessibilityIdentifier: "volume.slider"))
    }

    // MARK: Ask

    func test_nowPlayingAndIdleShowAskSection() throws {
        let ask = AskSection(phase: .field, draft: .constant(""))
        let zone = try playingZone()

        var withAsk = try nowPlaying(isPlaying: true)
        withAsk.ask = ask
        XCTAssertNoThrow(try withAsk.inspect().find(viewWithAccessibilityIdentifier: "ask.field"))
        XCTAssertThrowsError(try nowPlaying(isPlaying: true).inspect()
            .find(viewWithAccessibilityIdentifier: "ask.field"))

        XCTAssertNoThrow(try IdleView(zone: zone, volume: nil, ask: ask).inspect()
            .find(viewWithAccessibilityIdentifier: "ask.field"))
        XCTAssertThrowsError(try IdleView(zone: zone, volume: nil).inspect()
            .find(viewWithAccessibilityIdentifier: "ask.field"))
    }

    // MARK: zone selection

    /// The reconnecting banner sits over the selected zone, not the first one.
    func test_dropdown_reconnecting_showsSelectedZone() throws {
        func zone(_ id: String, _ name: String) -> Zone {
            Zone(id: ZoneID(rawValue: id), displayName: name, state: .paused, nowPlaying: nil,
                 isSeekAllowed: false, isPauseAllowed: false, isPlayAllowed: true,
                 isPreviousAllowed: false, isNextAllowed: false, outputs: [])
        }
        let player = Player()
        player.apply([zone("a", "Kitchen"), zone("b", "Office")], selectedZone: ZoneID(rawValue: "b"))
        player.state = .reconnecting
        let prefs = Preferences(store: UserDefaults(suiteName: "zone-selection-\(UUID().uuidString)")!)
        let view = DropdownView(
            player: player, prefs: prefs,
            onTransport: { _, _ in }, onVolumeChange: { _, _ in }, onMuteToggle: { _, _ in },
            onPickZone: { _ in }, onCancel: {}, onResetPairing: {}, onJump: { _, _ in }
        )
        XCTAssertNoThrow(try view.inspect().find(text: "Office"))
        XCTAssertThrowsError(try view.inspect().find(text: "Kitchen"))
    }

    // MARK: Away

    func test_awayView_oneLineAndDisabledUpdateCheck() throws {
        let view = AwayView()
        XCTAssertNoThrow(try view.inspect().find(text: "Roon Core not reachable"))
        let button = try view.inspect().find(button: "Check for Updates…")
        XCTAssertTrue(button.isDisabled(), "disabled unless the caller enables update checks")
    }

    func test_dropdown_away_showsAwayView() throws {
        let player = Player()
        player.enterAway()
        let prefs = Preferences(store: UserDefaults(suiteName: "away-\(UUID().uuidString)")!)
        let view = DropdownView(
            player: player, prefs: prefs,
            onTransport: { _, _ in }, onVolumeChange: { _, _ in }, onMuteToggle: { _, _ in },
            onPickZone: { _ in }, onCancel: {}, onResetPairing: {}, onJump: { _, _ in }
        )
        XCTAssertNoThrow(try view.inspect().find(text: "Roon Core not reachable"))
        XCTAssertThrowsError(try view.inspect().find(text: "Local Network access required"))
    }

    // MARK: No zones

    func test_dropdown_noZones_showsNoZonesView() throws {
        let player = Player()
        player.apply([], selectedZone: nil)
        let prefs = Preferences(store: UserDefaults(suiteName: "nozones-\(UUID().uuidString)")!)
        let view = DropdownView(
            player: player, prefs: prefs,
            onTransport: { _, _ in }, onVolumeChange: { _, _ in }, onMuteToggle: { _, _ in },
            onPickZone: { _ in }, onCancel: {}, onResetPairing: {}, onJump: { _, _ in }
        )
        XCTAssertNoThrow(try view.inspect().find(text: "No Roon zones"))
    }

    // MARK: Settings

    private func settings(_ prefs: Preferences) -> SettingsView {
        SettingsView(
            prefs: prefs, chatgpt: ChatGPTSettingsModel(service: nil), availableZones: [], selectedZoneId: nil,
            onSelectDefaultZone: { _ in }, onResetPairing: {},
            onToggleLogin: { _ in }, onOpenLogs: {}
        )
    }

    func test_settings_experimentalMenuBarTitle() throws {
        let prefs = Preferences(store: UserDefaults(suiteName: "settings-\(UUID().uuidString)")!)
        let off = try settings(prefs).inspect()
        XCTAssertNoThrow(try off.find(ViewType.Toggle.self) {
            try $0.labelView().text().string() == "Show the playing track in the menu bar"
        })
        for label in ["Show", "Width", "When paused"] {
            let picker = try off.find(ViewType.Picker.self) { try $0.labelView().text().string() == label }
            XCTAssertTrue(picker.isDisabled(), "\(label) is disabled while the setting is off")
        }
        let hideIcon = try off.find(ViewType.Toggle.self) {
            try $0.labelView().text().string() == "Hide the icon while the track shows"
        }
        XCTAssertTrue(hideIcon.isDisabled())

        prefs.showMenuBarTitle = true
        let on = try settings(prefs).inspect()
        for label in ["Show", "Width", "When paused"] {
            let picker = try on.find(ViewType.Picker.self) { try $0.labelView().text().string() == label }
            XCTAssertFalse(picker.isDisabled())
        }
        XCTAssertFalse(try on.find(ViewType.Toggle.self) {
            try $0.labelView().text().string() == "Hide the icon while the track shows"
        }.isDisabled())
    }
}
