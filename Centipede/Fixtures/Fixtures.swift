#if CENTIPEDE_FIXTURES
import AppKit
import RoonKit

// MARK: - Fixture mode (CentipedeUITestHost only)
//
// Compiled only into the `CentipedeUITestHost` target (io.github.majorgreys.Centipede.uitest),
// which sets `CENTIPEDE_FIXTURES`. The real `Centipede` target excludes this
// directory in project.yml. In fixture mode the app never constructs a
// RoonClient, never runs SOOD, and never reads/writes ~/.config/centipede.
//
// Launch arguments (UserDefaults argument domain, so nothing persists):
//   -CentipedeFixture <FixtureState.rawValue>   which state to render; absent =
//                                             seed nothing (CentipedeTests host)
//   -CentipedeAppearance light|dark             forces NSApp.appearance
//
// To add a state for a later task: add a case + its `apply` branch. The UI
// tests iterate `FixtureState.allCases`-equivalent names, so also add the
// raw value to `CentipedeUITests/PopoverScreenshotTests.swift`.

enum FixtureState: String, CaseIterable {
    case nowPlaying
    case paused
    case longTitle
    case idle
    /// `nowPlaying` with "Show volume slider" off.
    case noVolume
    /// `idle` with "Show volume slider" off.
    case idleNoVolume
    case reconnecting
    case zoneUnavailable
    case searching
    case awaitingPairing
    /// Roon Core not reachable (laptop away from home): gray, one line.
    case away
    // List section. Queue, history and album go through Player's
    // real APIs, so `PlaybackList.resolve` picks the mode.
    /// 17-track album, track 7 playing, tracks 1–6 seen this session.
    case albumMidAlbum
    /// 3-track album, track 2 playing: the list shrinks to fit.
    case albumShort
    /// Two played, the current track, four upcoming, mixed albums.
    case queueMidQueue
    /// `albumMidAlbum` with "Show track lengths" off.
    case albumLengthsOff
    /// `albumMidAlbum` with a jump to track 10 in flight.
    case albumPendingRow
    /// `albumMidAlbum` after a failed jump: "Couldn't jump".
    case albumJumpFailed
    /// `albumMidAlbum` with the reconnecting banner: rows shown, disabled.
    case albumReconnecting
    /// `queueMidQueue` after the queue subscription ended: rows disabled.
    case queueNotLive
    /// Playing, queue not yet delivered: placeholder rows, held on screen.
    case listLoading
}

@MainActor
enum Fixtures {
    static let argumentKey = "CentipedeFixture"
    static let appearanceKey = "CentipedeAppearance"

    /// Reads the launch arguments, forces the appearance and seeds `player`
    /// and `prefs`.
    static func install(into player: Player, prefs: Preferences) {
        let defaults = UserDefaults.standard
        switch defaults.string(forKey: appearanceKey) {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: break
        }
        // No -CentipedeFixture argument = unit-test host mode (CentipedeTests):
        // seed nothing, leave the player in its initial .searching state.
        guard let name = defaults.string(forKey: argumentKey) else {
            appLog.info("fixture host: no -CentipedeFixture, seeding nothing")
            return
        }
        guard let state = FixtureState(rawValue: name) else {
            // Fail loudly: a silent fallback would let a typo produce
            // screenshots of the wrong state under the requested name.
            fatalError("unknown -CentipedeFixture '\(name)'; valid: \(FixtureState.allCases.map(\.rawValue))")
        }
        appLog.info("fixture mode: \(state.rawValue, privacy: .public)")
        applyPreferences(for: state, to: prefs)
        apply(state, to: player)
    }

    /// Every fixture state sets every popover preference, so a value written
    /// by one state (they persist in the fixture host's own defaults domain,
    /// io.github.majorgreys.Centipede.uitest) never leaks into the next launch.
    static func applyPreferences(for state: FixtureState, to prefs: Preferences) {
        prefs.showTrackList = true
        prefs.showTrackLengths = state != .albumLengthsOff
        prefs.showTrackPosition = true
        prefs.showVolumeSlider = !(state == .noVolume || state == .idleNoVolume)
    }

    static func apply(_ state: FixtureState, to player: Player) {
        switch state {
        case .nowPlaying:
            seed(player, zones: [office(.playing, track: Track.roygbiv)])
        case .paused:
            seed(player, zones: [office(.paused, track: Track.roygbiv)])
        case .longTitle:
            seed(player, zones: [office(.playing, track: Track.long)])
        case .noVolume:
            seed(player, zones: [office(.playing, track: Track.roygbiv)])
        case .idle, .idleNoVolume:
            seed(player, zones: [office(.stopped, track: nil)])
        case .reconnecting:
            seed(player, zones: [office(.playing, track: Track.roygbiv)])
            player.state = .reconnecting
        case .zoneUnavailable:
            let zones = [office(.playing, track: Track.roygbiv), kitchen]
            player.apply(zones, selectedZone: ZoneID(rawValue: "Living Room"))
        case .searching:
            player.state = .searching
        case .awaitingPairing:
            player.state = .awaitingPairing
        case .away:
            seed(player, zones: [office(.playing, track: Track.roygbiv)])
            player.enterAway()
        case .albumMidAlbum, .albumLengthsOff:
            seedAlbum(player)
        case .albumShort:
            seedShortAlbum(player)
        case .queueMidQueue:
            seedQueue(player)
        case .albumPendingRow:
            seedAlbum(player)
            _ = player.beginJump(rowID: "album-9")   // Roygbiv
        case .albumJumpFailed:
            seedAlbum(player)
            _ = player.beginJump(rowID: "album-9")
            player.endJump(failed: true)
        case .albumReconnecting:
            seedAlbum(player)
            player.markQueueNotLive()
            player.state = .reconnecting
        case .queueNotLive:
            seedQueue(player)
            player.markQueueNotLive()
        case .listLoading:
            // Never delivers a queue; hold the placeholder rows on screen
            // instead of the real 400 ms / 5 s window.
            TrackListLoading.current = .init(showAfter: .zero, giveUpAfter: nil)
            seed(player, zones: [office(.playing, track: Track.roygbiv)])
        }
    }

    // MARK: - List section seeding

    private static let officeID = ZoneID(rawValue: "office")

    private static let mhtrtc = "Music Has the Right to Children"
    private static let mhtrtcTracks: [(String, Int)] = [
        ("Wildlife Analysis", 77), ("An Eagle in Your Mind", 383), ("The Color of the Fire", 105),
        ("Telephasic Workshop", 395), ("Triangles & Rhombuses", 110), ("Sixtyten", 348),
        ("Turquoise Hexagon Sun", 307), ("Kaini Industries", 59), ("Bocuma", 95),
        ("Roygbiv", 151), ("Rue the Whirl", 399), ("Aquarius", 358), ("Olson", 91),
        ("Pete Standing Alone", 371), ("Smokes Quantity", 187), ("Open the Light", 425),
        ("One Very Important Thought", 74),
    ]

    /// Plays the album from track 1 to track 7, one queue snapshot per track,
    /// so the session history holds tracks 1–6 like a real listen would.
    private static func seedAlbum(_ player: Player) {
        let items = mhtrtcTracks.enumerated().map { i, t in
            queueItem(id: 1000 + i, title: t.0, artist: "Boards of Canada", album: mhtrtc,
                      length: t.1, image: artworkKey)
        }
        let current = 6   // 0-based: track 7
        let remaining = 38 * 60   // the mockup's "38 min left"
        seed(player, zones: [office(.playing, track: Track.turquoise,
                                    itemsRemaining: items.count - current - 1, timeRemaining: remaining)])
        for start in 0...current {
            player.applyQueue(Array(items[start...]), zone: officeID)
        }
        setAlbum(player, title: mhtrtc, titles: mhtrtcTracks.map(\.0))
    }

    private static func seedShortAlbum(_ player: Player) {
        let album = "Peel Session"
        let tracks: [(String, Int)] = [("Aquarius", 358), ("Happy Cycling", 466), ("Olson", 91)]
        let items = tracks.enumerated().map { i, t in
            queueItem(id: 2000 + i, title: t.0, artist: "Boards of Canada", album: album,
                      length: t.1, image: artworkKey)
        }
        let track = Track(title: "Happy Cycling", artist: "Boards of Canada", album: album, length: 466, seek: 140)
        seed(player, zones: [office(.playing, track: track, itemsRemaining: 1, timeRemaining: 466 - 140 + 91)])
        player.applyQueue(items, zone: officeID)
        player.applyQueue(Array(items[1...]), zone: officeID)
        setAlbum(player, title: album, titles: tracks.map(\.0))
    }

    /// Avril 14th and Kid A played, Teardrop playing, four upcoming.
    private static func seedQueue(_ player: Player) {
        let entries: [(String, String, String, Int, Double)] = [
            ("Avril 14th", "Aphex Twin", "Drukqs", 125, 0.08),
            ("Kid A", "Radiohead", "Kid A", 284, 0.60),
            ("Teardrop", "Massive Attack", "Mezzanine", 329, 0.33),
            ("Roygbiv", "Boards of Canada", mhtrtc, 151, 0.48),
            ("Windowlicker", "Aphex Twin", "Windowlicker", 367, 0.95),
            ("Glory Box", "Portishead", "Dummy", 308, 0.72),
            ("Unfinished Sympathy", "Massive Attack", "Blue Lines", 308, 0.15),
        ]
        let items = entries.enumerated().map { i, e -> QueueItem in
            // The current track's art is the header art; the rest get their own thumbnails.
            let key = i == 2 ? artworkKey : ImageKey(rawValue: "fixture-thumb-\(i)")
            if i != 2 { player.setArtwork(artwork(hue: e.4), for: key, scale: .small) }
            return queueItem(id: 201 + i, title: e.0, artist: e.1, album: e.2, length: e.3, image: key)
        }
        let current = 2
        let remaining = 22 * 60   // the mockup's "22 min"
        seed(player, zones: [office(.playing, track: Track.teardrop,
                                    itemsRemaining: items.count - current - 1, timeRemaining: remaining)])
        for start in 0...current {
            player.applyQueue(Array(items[start...]), zone: officeID)
        }
    }

    private static func setAlbum(_ player: Player, title: String, titles: [String]) {
        guard let key = player.currentAlbumKey else {
            fatalError("fixture album: no current album key after applyQueue")
        }
        let list = AlbumTrackList(
            title: title,
            tracks: titles.enumerated().map { AlbumTrack(position: $0.offset + 1, title: $0.element) }
        )
        player.setAlbum(list, forKey: key)
    }

    private static func queueItem(
        id: Int, title: String, artist: String, album: String, length: Int, image: ImageKey
    ) -> QueueItem {
        let body = """
        {"line1": \(json(title)), "line2": \(json(artist)), "line3": \(json(album))}
        """
        do {
            let threeLine = try RoonJSON.decoder.decode(NowPlaying.ThreeLine.self, from: Data(body.utf8))
            return QueueItem(queueItemId: id, length: length, imageKey: image, threeLine: threeLine)
        } catch {
            fatalError("fixture queue item \(title) failed to decode: \(error)")
        }
    }

    // MARK: - Data

    private struct Track {
        let title: String
        let artist: String
        let album: String
        let length: Int
        let seek: Int

        static let roygbiv = Track(
            title: "Roygbiv",
            artist: "Boards of Canada",
            album: "Music Has the Right to Children",
            length: 151, seek: 62
        )
        static let long = Track(
            title: "Concerto for Two Violins, Strings and Continuo in D Minor, BWV 1043: II. Largo ma non tanto",
            artist: "Hilary Hahn, Margaret Batjer, Los Angeles Chamber Orchestra, Jeffrey Kahane",
            album: "Bach: Violin Concertos (Deluxe Edition with Bonus Recordings)",
            length: 3725, seek: 1204
        )
        static let turquoise = Track(
            title: "Turquoise Hexagon Sun",
            artist: "Boards of Canada",
            album: "Music Has the Right to Children",
            length: 307, seek: 130
        )
        static let teardrop = Track(
            title: "Teardrop",
            artist: "Massive Attack",
            album: "Mezzanine",
            length: 329, seek: 108
        )
    }

    private static let artworkKey = ImageKey(rawValue: "fixture-artwork")

    private static func seed(_ player: Player, zones: [Zone]) {
        if zones.contains(where: { $0.nowPlaying?.imageKey != nil }) {
            player.setArtwork(artwork, for: artworkKey)
        }
        player.apply(zones, selectedZone: nil)
    }

    private static func office(
        _ state: Zone.State, track: Track?, itemsRemaining: Int? = nil, timeRemaining: Int? = nil
    ) -> Zone {
        var nowPlaying = "null"
        if let t = track {
            nowPlaying = """
            {
              "three_line": {"line1": \(json(t.title)), "line2": \(json(t.artist)), "line3": \(json(t.album))},
              "two_line": {"line1": \(json(t.title)), "line2": \(json(t.artist))},
              "one_line": {"line1": \(json(t.title))},
              "image_key": "\(artworkKey.rawValue)",
              "length": \(t.length),
              "seek_position": \(t.seek)
            }
            """
        }
        return zone(id: "office", name: "Office", state: state.rawValue, nowPlaying: nowPlaying, volume: -35,
                    itemsRemaining: itemsRemaining, timeRemaining: timeRemaining)
    }

    private static let kitchen = zone(id: "kitchen", name: "Kitchen", state: "stopped", nowPlaying: "null", volume: 40)

    /// Zones go through the same JSON decoder as the wire path, since
    /// `NowPlaying`/`Output` have no public memberwise init.
    private static func zone(
        id: String, name: String, state: String, nowPlaying: String, volume: Int,
        itemsRemaining: Int? = nil, timeRemaining: Int? = nil
    ) -> Zone {
        let (lo, hi) = volume < 0 ? (-80, -3) : (0, 100)
        var queueFields = ""
        if let itemsRemaining { queueFields += "\"queue_items_remaining\": \(itemsRemaining), " }
        if let timeRemaining { queueFields += "\"queue_time_remaining\": \(timeRemaining), " }
        let body = """
        {
          "zone_id": "\(id)", "display_name": "\(name)", "state": "\(state)",
          "now_playing": \(nowPlaying), \(queueFields)
          "is_seek_allowed": true, "is_pause_allowed": true, "is_play_allowed": true,
          "is_previous_allowed": true, "is_next_allowed": true,
          "outputs": [{"output_id": "\(id)-out", "display_name": "\(name)",
                       "volume": {"value": \(volume), "min": \(lo), "max": \(hi), "is_muted": false}}]
        }
        """
        do {
            return try RoonJSON.decoder.decode(Zone.self, from: Data(body.utf8))
        } catch {
            fatalError("fixture zone \(id) failed to decode: \(error)")
        }
    }

    private static func json(_ s: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: s, options: .fragmentsAllowed)
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
    }

    /// Generated cover art (no network, no asset): a diagonal two-tone
    /// gradient with a ring, rendered to PNG at 300x300 px.
    private static let artwork: Data = renderArtwork(
        NSColor(calibratedRed: 0.86, green: 0.36, blue: 0.42, alpha: 1),
        NSColor(calibratedRed: 0.22, green: 0.42, blue: 0.36, alpha: 1)
    )

    /// A row thumbnail in the given hue.
    private static func artwork(hue: Double) -> Data {
        renderArtwork(
            NSColor(calibratedHue: hue, saturation: 0.55, brightness: 0.85, alpha: 1),
            NSColor(calibratedHue: hue, saturation: 0.75, brightness: 0.40, alpha: 1)
        )
    }

    private static func renderArtwork(_ start: NSColor, _ end: NSColor) -> Data {
        let px = 300
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return Data() }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        let rect = NSRect(x: 0, y: 0, width: px, height: px)
        NSGradient(starting: start, ending: end)?.draw(in: rect, angle: -45)
        NSColor(white: 1, alpha: 0.55).setStroke()
        let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 70, dy: 70))
        ring.lineWidth = 14
        ring.stroke()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:]) ?? Data()
    }
}
#endif
