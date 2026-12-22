import XCTest
import AppKit
import SwiftUI
@testable import CentipedeUITestHost  // fixture host (same Centipede/ sources); see project.yml
import RoonKit

final class PlayerTests: XCTestCase {
    private func zone(_ id: String, _ state: Zone.State = .playing) -> Zone {
        Zone(
            id: ZoneID(rawValue: id),
            displayName: id,
            state: state,
            nowPlaying: nil,
            isSeekAllowed: true,
            isPauseAllowed: true,
            isPlayAllowed: true,
            isPreviousAllowed: true,
            isNextAllowed: true,
            outputs: []
        )
    }

    @MainActor
    func test_apply_picksSelectedZone_whenPresent() {
        let p = Player()
        p.apply([zone("a"), zone("b", .paused)], selectedZone: ZoneID(rawValue: "b"))
        if case .idle(let z) = p.state {
            XCTAssertEqual(z.id.rawValue, "b")
        } else {
            XCTFail("expected .idle(b), got \(p.state)")
        }
    }

    @MainActor
    func test_apply_marksUnavailable_whenSelectedMissing() {
        let p = Player()
        p.apply([zone("a")], selectedZone: ZoneID(rawValue: "x"))
        if case .zoneUnavailable(let name, let avail) = p.state {
            XCTAssertEqual(name, "x")
            XCTAssertEqual(avail.map(\.id.rawValue), ["a"])
        } else {
            XCTFail("expected .zoneUnavailable, got \(p.state)")
        }
    }

    @MainActor
    func test_apply_picksFirstZone_whenNoneSelected() {
        // Zones with nowPlaying == nil land in .idle (true empty-queue case),
        // even when zone.state == .playing. The view layer needs nowPlaying
        // metadata to render anything useful.
        let p = Player()
        p.apply([zone("a"), zone("b")], selectedZone: nil)
        if case .idle(let z) = p.state {
            XCTAssertEqual(z.id.rawValue, "a")
        } else {
            XCTFail("expected .idle(a), got \(p.state)")
        }
    }

    @MainActor
    func test_apply_pausedZone_withNowPlaying_landsInPlaying() throws {
        // Regression: a paused zone (state != .playing) must still
        // surface as .playing when there's a track loaded — view derives isPlaying
        // from zone.state. Otherwise the now-playing card disappears on pause.
        let json = #"""
        {
          "zone_id": "z1", "display_name": "z1", "state": "paused",
          "now_playing": { "two_line": { "line1": "T", "line2": "A" }, "length": 100, "seek_position": 30 },
          "is_seek_allowed": true, "is_pause_allowed": true, "is_play_allowed": true,
          "is_previous_allowed": true, "is_next_allowed": true, "outputs": []
        }
        """#
        let z = try RoonJSON.decoder.decode(Zone.self, from: Data(json.utf8))

        let p = Player()
        p.apply([z], selectedZone: nil)
        guard case .playing = p.state else {
            return XCTFail("expected .playing for paused-with-track zone, got \(p.state)")
        }
    }

    // MARK: - Queue, history, album, jumps

    private func item(_ id: Int, _ title: String, album: String = "LP", key: String = "art") -> QueueItem {
        QueueItem(
            queueItemId: id, length: 100, imageKey: ImageKey(rawValue: key),
            threeLine: try! RoonJSON.decoder.decode(
                NowPlaying.ThreeLine.self,
                from: JSONSerialization.data(withJSONObject: ["line1": title, "line2": "Artist", "line3": album])
            )
        )
    }

    @MainActor
    func test_applyQueue_sameItems_doesNotReassign() {
        let p = Player()
        let z = ZoneID(rawValue: "a")
        let items = [item(1, "One"), item(2, "Two")]
        p.applyQueue(items, zone: z)

        var notified = false
        withObservationTracking {
            _ = p.queue
            _ = p.history
            _ = p.queueLoaded
        } onChange: {
            notified = true
        }
        p.applyQueue(items, zone: z)
        XCTAssertFalse(notified, "re-applying an identical queue must not notify observers")
        XCTAssertEqual(p.queue, items)
        XCTAssertTrue(p.queueLoaded)
    }

    @MainActor
    func test_applyQueue_newZone_resetsQueueHistoryAndAlbum() {
        let p = Player()
        let a = ZoneID(rawValue: "a")
        p.applyQueue([item(1, "One"), item(2, "Two")], zone: a)
        p.applyQueue([item(2, "Two")], zone: a)              // "One" played
        XCTAssertEqual(p.history.items.map(\.queueItemId), [1])
        let key = Player.albumKey(for: item(2, "Two"))!
        p.setAlbum(AlbumTrackList(title: "LP", tracks: [.init(position: 1, title: "One"), .init(position: 2, title: "Two")]), forKey: key)
        XCTAssertNotNil(p.album)

        p.applyQueue([item(9, "Other", album: "Other LP", key: "other")], zone: ZoneID(rawValue: "b"))
        XCTAssertEqual(p.queue.map(\.queueItemId), [9])
        XCTAssertTrue(p.history.items.isEmpty, "the old zone's history must not carry over")
        XCTAssertNil(p.album, "the old zone's album must not carry over")
    }

    @MainActor
    func test_setAlbum_staleKey_isIgnored() {
        let p = Player()
        p.applyQueue([item(1, "One", album: "New LP", key: "new")], zone: ZoneID(rawValue: "a"))
        let list = AlbumTrackList(title: "Old LP", tracks: [.init(position: 1, title: "x")])
        p.setAlbum(list, forKey: Player.albumKey(for: item(0, "x", album: "Old LP", key: "old"))!)
        XCTAssertNil(p.album, "a lookup for an album that's no longer playing must be dropped")
    }

    @MainActor
    func test_beginJump_whilePending_returnsFalse() {
        let p = Player()
        XCTAssertTrue(p.beginJump(rowID: "q-1"))
        XCTAssertEqual(p.pendingJumpRowID, "q-1")
        XCTAssertFalse(p.beginJump(rowID: "q-2"))
        XCTAssertEqual(p.pendingJumpRowID, "q-1", "a second jump while one is pending is ignored")
        p.endJump(failed: false)
        XCTAssertNil(p.pendingJumpRowID)
        XCTAssertTrue(p.beginJump(rowID: "q-2"))
    }

    @MainActor
    func test_endJump_failed_setsFlag() {
        let p = Player()
        XCTAssertTrue(p.beginJump(rowID: "q-1"))
        p.endJump(failed: true)
        XCTAssertNil(p.pendingJumpRowID)
        XCTAssertTrue(p.jumpFailed)
        p.clearJumpFailed()
        XCTAssertFalse(p.jumpFailed)
    }

    @MainActor
    func test_artworkCache_evictsPast128() {
        XCTAssertEqual(Player.artworkCacheCapacity, 128)
        let p = Player()
        for i in 0...128 {
            p.setArtwork(Data([UInt8(i % 256)]), for: ImageKey(rawValue: "k\(i)"), scale: .small)
        }
        XCTAssertEqual(p.thumbnailCache.count, 128)
        XCTAssertNil(p.thumbnailCache[ImageKey(rawValue: "k0")], "oldest entry is evicted first")
        XCTAssertNotNil(p.thumbnailCache[ImageKey(rawValue: "k128")])
    }

    @MainActor
    func test_thumbnail_fallsBackToLargeArt() {
        let p = Player()
        let key = ImageKey(rawValue: "k")
        p.setArtwork(Data([1]), for: key)                    // header art (.large)
        XCTAssertEqual(p.thumbnail(for: key), Data([1]))
        XCTAssertNil(p.thumbnailCache[key])
    }

    @MainActor
    func test_playbackList_otherZone_isNone() {
        let p = Player()
        p.applyQueue([item(1, "One"), item(2, "Two")], zone: ZoneID(rawValue: "a"))
        XCTAssertEqual(p.playbackList(for: zone("b")), PlaybackList.none)
    }

    @MainActor
    func test_invalidateQueue_sameZone_keepsHistoryAndDropsQueue() {
        let p = Player()
        let a = ZoneID(rawValue: "a")
        p.applyQueue([item(1, "One"), item(2, "Two")], zone: a)
        p.applyQueue([item(2, "Two")], zone: a)
        p.invalidateQueue(for: a)
        XCTAssertTrue(p.queue.isEmpty, "a reconnect must not present the old queue as live")
        XCTAssertFalse(p.queueLoaded)
        XCTAssertEqual(p.history.items.map(\.queueItemId), [1])
    }

    // MARK: displayZone (the reconnecting banner's zone)

    @MainActor
    func test_displayZone_prefersSelected() {
        let p = Player()
        p.apply([zone("a"), zone("b")], selectedZone: ZoneID(rawValue: "b"))
        p.state = .reconnecting
        XCTAssertEqual(p.displayZone?.id.rawValue, "b")
    }

    @MainActor
    func test_displayZone_firstWhenNoneSelected() {
        let p = Player()
        p.apply([zone("a"), zone("b")], selectedZone: nil)
        XCTAssertEqual(p.displayZone?.id.rawValue, "a")
    }

    @MainActor
    func test_displayZone_firstWhenSelectedIsGone() {
        let p = Player()
        p.apply([zone("a"), zone("b")], selectedZone: ZoneID(rawValue: "b"))
        p.apply([zone("a")], selectedZone: ZoneID(rawValue: "b"))
        XCTAssertEqual(p.displayZone?.id.rawValue, "a")
    }

    @MainActor
    func test_displayZone_nilWithoutZones() {
        XCTAssertNil(Player().displayZone)
    }

    // MARK: Away

    @MainActor
    func testAwayClearsZones() {
        let p = Player()
        p.apply([zone("a"), zone("b")], selectedZone: ZoneID(rawValue: "b"))
        p.enterAway()
        XCTAssertEqual(p.state, .away)
        XCTAssertTrue(p.allZones.isEmpty)
        XCTAssertNil(p.displayZone, "no stale now-playing card while away")
    }

    @MainActor
    func testAwayTooltipAndColor() {
        let label = MenuBarLabel(state: .away)
        XCTAssertEqual(label.tooltipText, "Centipede — Roon Core not reachable")
        XCTAssertEqual(label.iconColor, MenuBarLabel.mutedGray.opacity(0.55))
        XCTAssertEqual(label.iconColor, MenuBarLabel(state: .searching).iconColor,
                       "away uses the same muted gray as searching")
    }

    /// A seek tick changes the playing zone (and so `state`) every second; the
    /// status item must not be redrawn for it (each redraw goes to
    /// MenuBarAgent on macOS 27). Only a track or zone change may move it.
    @MainActor
    func testMenuBarAppearanceIgnoresSeekTicks() throws {
        func playing(_ track: String, at seconds: Int) throws -> Zone {
            var z = zone("a")
            z.nowPlaying = try JSONDecoder().decode(NowPlaying.self, from: Data("""
                {"threeLine": {"line1": "\(track)"}, "length": 300, "seekPosition": \(seconds)}
                """.utf8))
            return z
        }
        let p = Player()
        p.apply([try playing("One", at: 1)], selectedZone: nil)
        let first = p.menuBarAppearance
        XCTAssertEqual(first.tooltip, "a — One")

        p.apply([try playing("One", at: 2)], selectedZone: nil)
        XCTAssertNotEqual(p.state, .playing(try playing("One", at: 1)), "state does tick")
        XCTAssertEqual(p.menuBarAppearance, first, "appearance does not")

        p.apply([try playing("Two", at: 0)], selectedZone: nil)
        XCTAssertEqual(p.menuBarAppearance.tooltip, "a — Two")
    }

    // MARK: Menu bar title (experimental)

    private func track(_ title: String, artist: String? = "Artist",
                       _ state: Zone.State = .playing, at seconds: Int = 0) throws -> Zone {
        var z = zone("a", state)
        let line2 = artist.map { #", "line2": "\#($0)""# } ?? ""
        z.nowPlaying = try JSONDecoder().decode(NowPlaying.self, from: Data("""
            {"twoLine": {"line1": "\(title)"\(line2)}, "length": 300, "seekPosition": \(seconds)}
            """.utf8))
        return z
    }

    private let titleOn = MenuBarTitleOptions(content: .titleAndArtist, width: .fit)

    private func alpha(_ a: MenuBarLabel.Appearance) -> CGFloat {
        NSColor(a.color).alphaComponent
    }

    @MainActor
    func testMenuBarTitleOffByDefault() throws {
        let p = Player()
        p.apply([try track("One")], selectedZone: nil)
        XCTAssertNil(p.menuBarAppearance.title)
        XCTAssertEqual(p.menuBarAppearance.tooltip, "a — One")
    }

    @MainActor
    func testMenuBarTitleWhilePlaying() throws {
        let p = Player()
        p.apply([try track("One")], selectedZone: nil)
        p.menuBarTitle = titleOn
        XCTAssertEqual(p.menuBarAppearance.title?.fullText, "One — Artist")
        XCTAssertEqual(p.menuBarAppearance.tooltip, "a — One — Artist")
        XCTAssertEqual(alpha(p.menuBarAppearance), 1, accuracy: 0.01)
    }

    @MainActor
    func testMenuBarTitlePausedOrStoppedDims() throws {
        for state in [Zone.State.paused, .stopped] {
            let on = MenuBarLabel.Appearance(state: .playing(try track("One", state)), title: titleOn)
            XCTAssertEqual(alpha(on), 0.55, accuracy: 0.01, "\(state) dims with the title on")
            let off = MenuBarLabel.Appearance(state: .playing(try track("One", state)))
            XCTAssertEqual(off.color, MenuBarLabel.mutedGray, "\(state) unchanged with the title off")
        }
        let loading = MenuBarLabel.Appearance(state: .playing(try track("One", .loading)), title: titleOn)
        XCTAssertEqual(alpha(loading), 1, accuracy: 0.01, "loading between tracks doesn't flash dim")
    }

    @MainActor
    func testMenuBarTitleIgnoresSeekTicks() throws {
        let p = Player()
        p.menuBarTitle = titleOn
        p.apply([try track("One", at: 1)], selectedZone: nil)
        let first = p.menuBarAppearance
        p.apply([try track("One", at: 2)], selectedZone: nil)
        XCTAssertEqual(p.menuBarAppearance, first)
        p.apply([try track("Two", at: 0)], selectedZone: nil)
        XCTAssertEqual(p.menuBarAppearance.title?.primary, "Two")
    }

    @MainActor
    func testMenuBarTitleOnlyWhileATrackIsLoaded() throws {
        let states: [Player.State] = [.away, .searching, .reconnecting, .idle(zone("a")), .noZones,
                                      .failed("x"), .awaitingPairing, .localNetworkBlocked]
        for state in states {
            let a = MenuBarLabel.Appearance(state: state, title: titleOn)
            XCTAssertNil(a.title, "\(state)")
            XCTAssertEqual(a, MenuBarLabel.Appearance(state: state), "\(state) as without the setting")
        }
    }

    /// Forum report on 0.2.0: with "first available" zone, quitting Roon on
    /// the only device with a zone left the last track in the menu bar.
    @MainActor
    func testNoZonesClearsTheCardAndTitle() throws {
        let p = Player()
        p.menuBarTitle = titleOn
        p.apply([try track("One")], selectedZone: nil)
        XCTAssertNotNil(p.menuBarAppearance.title)
        p.apply([], selectedZone: nil)
        XCTAssertEqual(p.state, .noZones)
        XCTAssertNil(p.menuBarAppearance.title)
        XCTAssertEqual(p.menuBarAppearance.tooltip, "Centipede — no Roon zones")
        p.apply([try track("Two")], selectedZone: nil)
        XCTAssertEqual(p.menuBarAppearance.title?.primary, "Two", "a zone coming back shows again")
    }

    /// With "first available", the zone that goes away hands over to the
    /// next one rather than leaving its last track.
    @MainActor
    func testFirstAvailableMovesToTheNextZone() throws {
        let p = Player()
        p.menuBarTitle = titleOn
        let other = zone("b", .stopped)
        p.apply([try track("One"), other], selectedZone: nil)
        p.apply([other], selectedZone: nil)
        XCTAssertEqual(p.state, .idle(other))
        XCTAssertNil(p.menuBarAppearance.title)
    }

    /// A selected zone that goes away with every other one still reads as
    /// unavailable, as before.
    @MainActor
    func testSelectedZoneWithNoZonesIsUnavailable() throws {
        let p = Player()
        p.apply([try track("One")], selectedZone: ZoneID(rawValue: "a"))
        p.apply([], selectedZone: ZoneID(rawValue: "a"))
        XCTAssertEqual(p.state, .zoneUnavailable(zoneName: "a", available: []))
    }

    @MainActor
    func testMenuBarTitleTurnedOffRestoresToday() throws {
        let p = Player()
        p.apply([try track("One", .paused)], selectedZone: nil)
        p.menuBarTitle = titleOn
        XCTAssertNotNil(p.menuBarAppearance.title)
        p.menuBarTitle = nil
        XCTAssertEqual(p.menuBarAppearance, MenuBarLabel.Appearance(state: p.state))
    }

    // MARK: Hide the icon (experimental)

    private let textOnly = MenuBarTitleOptions(content: .titleAndArtist, width: .fit, hideIcon: true)

    @MainActor
    func testHideIconOnlyWhileTheTitleShows() throws {
        XCTAssertFalse(MenuBarLabel.Appearance(state: .playing(try track("One")), title: textOnly).showsIcon)
        XCTAssertTrue(MenuBarLabel.Appearance(state: .playing(try track("One")), title: titleOn).showsIcon)
        XCTAssertTrue(MenuBarLabel.Appearance(state: .playing(try track("One"))).showsIcon)
        // No title, no hidden icon: the item must never go empty.
        let states: [Player.State] = [.away, .searching, .reconnecting, .idle(zone("a")),
                                      .failed("x"), .awaitingPairing, .localNetworkBlocked,
                                      .zoneUnavailable(zoneName: "x", available: [])]
        for state in states {
            XCTAssertTrue(MenuBarLabel.Appearance(state: state, title: textOnly).showsIcon, "\(state)")
        }
        let noText = try XCTUnwrap(MenuBarLabel.Appearance(state: .playing(zone("a")), title: textOnly))
        XCTAssertNil(noText.title)
        XCTAssertTrue(noText.showsIcon, "a zone with no now-playing text keeps the icon")
    }

    // MARK: Clear the title after a pause (experimental)

    private let clearAfter5 = MenuBarTitleOptions(content: .titleAndArtist, width: .fit,
                                                  hideIcon: true, paused: .clearAfter5Minutes)

    /// Lets the timer's task run until `done` or a bounded number of turns.
    @MainActor
    private func settle(until done: () -> Bool) async {
        for _ in 0..<100 where !done() { await Task.yield() }
    }

    @MainActor
    func testPausedTitleClearsAfterTheDelay() async throws {
        let p = Player()
        let delays = DelayLog()
        p.pausedTitleSleep = { delays.append($0) }
        p.menuBarTitle = clearAfter5
        p.apply([try track("One")], selectedZone: nil)
        XCTAssertTrue(delays.all.isEmpty, "no timer while playing")
        p.apply([try track("One", .paused)], selectedZone: nil)
        await settle { p.menuBarAppearance.title == nil }
        XCTAssertEqual(delays.all, [.seconds(300)])
        XCTAssertNil(p.menuBarAppearance.title)
        XCTAssertTrue(p.menuBarAppearance.showsIcon, "the hidden icon comes back with the text gone")
        XCTAssertEqual(p.menuBarAppearance.tooltip, "a — One", "tooltip as without the title")

        p.apply([try track("One")], selectedZone: nil)
        XCTAssertEqual(p.menuBarAppearance.title?.fullText, "One — Artist", "playing again shows it")
        XCTAssertFalse(p.menuBarAppearance.showsIcon)
    }

    @MainActor
    func testPausedTitleDimsWhileWaiting() throws {
        let p = Player()
        p.pausedTitleSleep = { _ in try await Task.sleep(for: .seconds(3600)) }
        p.menuBarTitle = clearAfter5
        p.apply([try track("One", .paused)], selectedZone: nil)
        XCTAssertNotNil(p.menuBarAppearance.title)
        XCTAssertEqual(alpha(p.menuBarAppearance), 0.55, accuracy: 0.01)
    }

    @MainActor
    func testPausedTitleTimerStopsWhenPlayResumes() async throws {
        let p = Player()
        let gate = Gate()
        p.pausedTitleSleep = { _ in await gate.wait() }
        p.menuBarTitle = clearAfter5
        p.apply([try track("One", .paused)], selectedZone: nil)
        p.apply([try track("One")], selectedZone: nil)
        await gate.open()
        await settle { false }
        XCTAssertEqual(p.menuBarAppearance.title?.fullText, "One — Artist")
        // Paused again: a fresh wait, not the old one's expiry.
        p.pausedTitleSleep = { _ in try await Task.sleep(for: .seconds(3600)) }
        p.apply([try track("One", .paused)], selectedZone: nil)
        await settle { false }
        XCTAssertNotNil(p.menuBarAppearance.title, "the new pause waits its own delay")
    }

    @MainActor
    func testDimSettingNeverClears() async throws {
        let p = Player()
        let delays = DelayLog()
        p.pausedTitleSleep = { delays.append($0) }
        p.menuBarTitle = titleOn
        p.apply([try track("One", .paused)], selectedZone: nil)
        await settle { false }
        XCTAssertTrue(delays.all.isEmpty)
        XCTAssertNotNil(p.menuBarAppearance.title)
    }

    @MainActor
    func testPreferencesMenuBarTitleOptions() throws {
        let store = try XCTUnwrap(UserDefaults(suiteName: "title-\(UUID().uuidString)"))
        let prefs = Preferences(store: store)
        XCTAssertNil(prefs.menuBarTitleOptions)
        prefs.showMenuBarTitle = true
        prefs.menuBarTitleWidth = .fixed
        XCTAssertEqual(prefs.menuBarTitleOptions, MenuBarTitleOptions(content: .titleAndArtist, width: .fixed))
    }
}

/// Records the delays the paused-title timer asks for.
private final class DelayLog: @unchecked Sendable {
    private let lock = NSLock()
    private var delays: [Duration] = []
    func append(_ d: Duration) { lock.withLock { delays.append(d) } }
    var all: [Duration] { lock.withLock { delays } }
}

/// Holds sleepers until opened.
private actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }
}
