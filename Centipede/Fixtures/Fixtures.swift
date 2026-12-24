#if CENTIPEDE_FIXTURES
import AppKit
import RoonKit
import CentipedeHub
import CentipedeAsk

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
    /// Connected, the Core has no zones ("first available" zone).
    case noZones
    case searching
    case awaitingPairing
    /// Roon Core not reachable (laptop away from home): gray, one line.
    case away
    // List section. Queue, history and album go through Player's
    // real APIs, so `PlaybackList.resolve` picks the mode.
    /// 11-track album, track 5 playing, tracks 1–4 seen this session.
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
    /// `albumMidAlbum` that plays: the position advances and the transport,
    /// volume and list rows respond. For the README animation
    /// (`make demo-gif`), not for screenshots.
    case demo
    // Ask states, all on the `nowPlaying` zone. They sign in (every other
    // state stays signed out, so no Ask pill). The phase is set directly:
    // fixture builds have no AskService, no credentials and no network.
    /// Ask mode with nothing asked yet.
    case askReady
    /// `askReady` with the field focused, so the focus ring shows (a click
    /// open clears focus; this state keeps it, see `opensWithFieldFocus`).
    case askReadyFocused
    /// An ask on its way: the ask, its finished steps and the current one.
    case askRunning
    /// A finished ask: the model's sentence and what ran.
    case askAnswered
    /// A plan held for Play now / Queue instead / Cancel, under "Waiting for
    /// your OK"; the field is hidden.
    case askPending
    /// An ask that hit the plan limit.
    case askFailed
    /// A finished 3-pick queue ask with one pick not found: "Added 2 of 3
    /// to the end of the queue." built from the results in place of the
    /// reply, the two that ran right under it (no lead of their own), the
    /// miss under a plain "Not found".
    case askQueueWithMiss
    /// A queue ask stopped while its second pick's call was out: the first
    /// added, the second may still land (the grey question mark, "Stopped;
    /// it may still happen."), the third not added; "Stopped." (centipede-62j).
    case askStoppedInFlight
    /// A held 25-pick plan: the lead alone, the play line and the queue's
    /// lead at one rank, the first 5 rows (titles only: "Add 24 by John Coltrane to the end of
    /// the queue" names the artist), "and 20 more" and the buttons.
    case askLongPlan
    /// `askPending` 96 s into its 120: "Cancel (0:24)" on the Cancel button.
    case askPlanExpiring
    /// The player with the Ask pill in the footer.
    case askPill
}

@MainActor
enum Fixtures {
    static let argumentKey = "CentipedeFixture"
    static let appearanceKey = "CentipedeAppearance"

    /// Reads the launch arguments, forces the appearance and seeds `player`,
    /// `prefs` and Ask mode's state.
    static func install(into player: Player, prefs: Preferences, ask: AskModel) {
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
        applyAsk(state, to: ask)
    }

    /// The states whose popover opens with the ask field focused, as the
    /// global shortcut opens it, though the UI test opens it with a click.
    static func opensWithFieldFocus(_ state: FixtureState) -> Bool {
        state == .askReadyFocused
    }

    /// `opensWithFieldFocus` for this launch's `-CentipedeFixture`.
    static var launchOpensWithFieldFocus: Bool {
        UserDefaults.standard.string(forKey: argumentKey).flatMap(FixtureState.init(rawValue:))
            .map(opensWithFieldFocus) ?? false
    }

    /// Sign-in, phase and Ask mode for the `ask*` states; signed out otherwise.
    static func applyAsk(_ state: FixtureState, to ask: AskModel) {
        let phase: AskModel.Phase
        switch state {
        case .askReady, .askReadyFocused, .askPill:
            phase = .ready
        case .askRunning:
            phase = .running(crescentExchange(finished: false))
        case .askAnswered:
            phase = .answered(AskResult(
                status: .done, message: "Queued “Crescent” after this track.",
                // The shape the hub sends today: lead and subject set.
                actions: [AskActionLine.action(
                    AskPick(kind: .album, title: "Crescent", artist: "John Coltrane", action: .queueNext),
                    replacing: false, state: .ran)]),
                crescentExchange(finished: true))
        case .askPending, .askPlanExpiring:
            var trail = AskTrail()
            trail.toolStarted("search")
            trail.toolEnded("search")
            trail.finish()
            // The shape the service holds: picks only, play-now first, with parts.
            let picks = [AskPick(kind: .album, title: "A Love Supreme", artist: "John Coltrane", action: .playNow),
                         AskPick(kind: .album, title: "Crescent", artist: "John Coltrane", action: .addToQueue)]
            phase = .pending(AskResult(
                status: .needsConfirmation,
                actions: picks.enumerated().map { i, p in AskActionLine.action(p, replacing: i == 0, state: .pending) },
                pending: AskPending(
                    id: "fixture-plan",
                    lines: picks.enumerated().map { i, p in AskActionLine.line(p, replacing: i == 0) },
                    canQueue: true, expiresInSec: 120, hasPlay: true,
                    parts: picks.enumerated().map { i, p in AskActionLine.parts(p, replacing: i == 0) })),
                AskExchange(text: "Play A Love Supreme, then Crescent", trail: trail, reply: nil))
        case .askQueueWithMiss:
            phase = .answered(AskResult(
                status: .done, message: "Added two calmer records to the end of the queue.",
                actions: queueWithMissActions), calmerExchange)
        case .askStoppedInFlight:
            phase = .answered(AskResult(status: .done, message: AskWording.stopped, actions: stoppedInFlightActions),
                              AskExchange(text: "Queue three calmer records", trail: searchedTrail,
                                          reply: AskWording.stopped))
        case .askLongPlan:
            let picks = longPlanPicks
            phase = .pending(AskResult(
                status: .needsConfirmation, message: "A long evening of Coltrane.",
                actions: picks.enumerated().map { i, p in AskActionLine.action(p, replacing: i == 0, state: .pending) },
                pending: AskPending(
                    id: "fixture-long-plan",
                    lines: picks.enumerated().map { i, p in AskActionLine.line(p, replacing: i == 0) },
                    canQueue: true, expiresInSec: 120, hasPlay: true,
                    parts: picks.enumerated().map { i, p in AskActionLine.parts(p, replacing: i == 0) })),
                AskExchange(text: "Play a long evening of Coltrane", trail: searchedTrail, reply: "A long evening of Coltrane."))
        case .askFailed:
            var exchange = crescentExchange(finished: true)
            exchange.reply = nil
            phase = .failed(AskWording.text(for: .planLimit), code: .planLimit, exchange: exchange)
        default:
            return
        }
        ask.signedIn = true
        if state == .askPlanExpiring {
            // The plan was shown 96 s ago; the clock is real from here on.
            let shown = Date().addingTimeInterval(-96)
            ask.now = { shown }
            ask.phase = phase
            ask.now = Date.init
        } else {
            ask.phase = phase
        }
        if state != .askPill { ask.enterAskMode() }
    }

    private static var searchedTrail: AskTrail {
        var trail = AskTrail()
        trail.toolStarted("search")
        trail.toolEnded("search")
        trail.finish()
        return trail
    }

    private static var calmerExchange: AskExchange {
        AskExchange(text: "Queue three calmer records", trail: searchedTrail,
                    reply: "Added two calmer records to the end of the queue.")
    }

    /// Three picks added to the end of the queue, the second not found.
    private static var queueWithMissActions: [AskAction] {
        let picks = [
            AskPick(kind: .album, title: "Ballads", artist: "John Coltrane", action: .addToQueue),
            AskPick(kind: .album, title: "Moonlight Sonatas", artist: "Nobody Real", action: .addToQueue),
            AskPick(kind: .album, title: "Kind of Blue", artist: "Miles Davis", action: .addToQueue),
        ]
        return picks.enumerated().map { i, p in
            i == 1
                ? AskActionLine.failed(p, replacing: false, error: HubError(.notFound, "No results for query '\(p.title)'."))
                : AskActionLine.action(p, replacing: false, state: .ran)
        }
    }

    /// `queueWithMissActions`' picks, stopped while the second's call was out.
    private static var stoppedInFlightActions: [AskAction] {
        let picks = [
            AskPick(kind: .album, title: "Ballads", artist: "John Coltrane", action: .addToQueue),
            AskPick(kind: .album, title: "Kind of Blue", artist: "Miles Davis", action: .addToQueue),
            AskPick(kind: .album, title: "Blue in Green", artist: "Bill Evans", action: .addToQueue),
        ]
        return [
            AskActionLine.action(picks[0], replacing: false, state: .ran),
            AskActionLine.action(picks[1], replacing: false, state: .unsure, detail: AskWording.stoppedInFlight),
            AskActionLine.action(picks[2], replacing: false, state: .dropped, detail: AskWording.stopped),
        ]
    }

    /// A play over what's playing, then 24 added to the end of the queue.
    private static var longPlanPicks: [AskPick] {
        let titles = ["A Love Supreme", "Ballads", "Blue Train", "Giant Steps", "My Favorite Things", "Crescent",
                      "Lush Life", "Soultrane", "Coltrane's Sound", "Olé Coltrane", "Africa/Brass", "Impressions",
                      "Live at Birdland", "Sun Ship", "Meditations", "Ascension", "Transition", "Stellar Regions",
                      "First Meditations", "Kulu Sé Mama", "Expression", "Interstellar Space", "Om", "Coltrane Jazz",
                      "Settin' the Pace"]
        return titles.enumerated().map { i, t in
            AskPick(kind: .album, title: t, artist: "John Coltrane", action: i == 0 ? .playNow : .addToQueue)
        }
    }

    /// "Put Crescent on after this one": still choosing, or finished with its reply.
    private static func crescentExchange(finished: Bool) -> AskExchange {
        var trail = AskTrail()
        for tool in ["search", "recent_history"] {
            trail.toolStarted(tool)
            trail.toolEnded(tool)
        }
        if finished { trail.finish() } else { trail.choosing() }
        return AskExchange(text: "Put Crescent on after this one", trail: trail,
                           reply: finished ? "Queued “Crescent” after this track." : nil)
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
        case .nowPlaying, .askReady, .askReadyFocused, .askRunning, .askAnswered, .askPending, .askFailed, .askPill,
             .askQueueWithMiss, .askStoppedInFlight, .askLongPlan, .askPlanExpiring:
            seed(player, zones: [office(.playing, track: Track.single)])
        case .paused:
            seed(player, zones: [office(.paused, track: Track.single)])
        case .longTitle:
            player.setArtwork(generatedArtwork, for: generatedKey)
            seed(player, zones: [office(.playing, track: Track.long, image: generatedKey)])
        case .noVolume:
            seed(player, zones: [office(.playing, track: Track.single)])
        case .idle, .idleNoVolume:
            seed(player, zones: [office(.stopped, track: nil)])
        case .reconnecting:
            seed(player, zones: [office(.playing, track: Track.single)])
            player.state = .reconnecting
        case .noZones:
            seed(player, zones: [office(.playing, track: Track.single)])
            player.apply([], selectedZone: nil)
        case .zoneUnavailable:
            let zones = [office(.playing, track: Track.single), kitchen]
            player.apply(zones, selectedZone: ZoneID(rawValue: "Living Room"))
        case .searching:
            player.state = .searching
        case .awaitingPairing:
            player.state = .awaitingPairing
        case .away:
            seed(player, zones: [office(.playing, track: Track.single)])
            player.enterAway()
        case .albumMidAlbum, .albumLengthsOff:
            seedAlbum(player)
        case .albumShort:
            seedShortAlbum(player)
        case .queueMidQueue:
            seedQueue(player)
        case .albumPendingRow:
            seedAlbum(player)
            _ = player.beginJump(rowID: "album-7")   // No Fate
        case .albumJumpFailed:
            seedAlbum(player)
            _ = player.beginJump(rowID: "album-7")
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
            seed(player, zones: [office(.playing, track: Track.single)])
        case .demo:
            let demo = Demo(player: player)
            Self.demo = demo
            demo.start()
        }
    }

    // MARK: - Demo

    /// Set in the `demo` state: `AppModel` sends the popover's controls here
    /// instead of to a hub.
    static var demo: Demo?

    /// A pretend zone playing the fixture album. Each change goes through
    /// `Player.apply` / `applyQueue`, like a zone update from Roon.
    @MainActor
    final class Demo {
        private let player: Player
        private let items: [QueueItem]
        private var index = albumStart
        private var seek = Track.current.seek
        private var playing = true
        private var volume = -35
        private var muted = false
        private var timer: Timer?
        private var backdrop: NSWindow?

        init(player: Player) {
            self.player = player
            items = albumTracks.enumerated().map { i, t in
                queueItem(id: 1000 + i, title: t.0, artist: albumArtist, album: albumTitle,
                          length: t.1, image: artworkKey)
            }
        }

        func start() {
            player.setArtwork(artwork, for: artworkKey)
            // One queue snapshot per earlier track, so they read as played.
            for start in 0..<index {
                player.applyQueue(Array(items[start...]), zone: officeID)
            }
            render()
            setAlbum(player, title: albumTitle, titles: albumTracks.map(\.0))
            let timer = Timer(timeInterval: 1, repeats: true) { _ in
                MainActor.assumeIsolated { Fixtures.demo?.tick() }
            }
            // Common modes: keeps ticking while a control tracks the mouse.
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
            showBackdrop()
        }

        func transport(_ action: TransportAction) {
            switch action {
            case .play: playing = true
            case .pause, .stop: playing = false
            case .playPause: playing.toggle()
            case .next: go(to: index + 1)
            case .previous: go(to: seek > 3 ? index : index - 1)
            }
            render()
        }

        func setVolume(_ value: Int) {
            volume = value
            render()
        }

        func setMute(_ value: Bool) {
            muted = value
            render()
        }

        /// A click on a list row: pending for a moment, as a real jump is.
        func jump(_ row: ListRow) {
            let target: Int
            switch row.jump {
            case .queueItem(let id): target = id - 1000
            case .albumRequeue(let position): target = position - 1
            case nil: return
            }
            guard player.beginJump(rowID: row.id) else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(500))
                go(to: target)
                playing = true
                render()
                player.endJump(failed: false)
            }
        }

        private func go(to target: Int) {
            index = min(max(target, 0), items.count - 1)
            seek = 0
        }

        private func tick() {
            guard playing else { return }
            seek += 1
            if seek >= albumTracks[index].1 {
                if index == items.count - 1 { playing = false; seek = 0 } else { go(to: index + 1) }
            }
            render()
        }

        private func render() {
            let t = albumTracks[index]
            let track = Track(title: t.0, artist: albumArtist, album: albumTitle, length: t.1, seek: seek)
            let left = albumTracks[index...].reduce(0) { $0 + $1.1 } - seek
            let zone = office(playing ? .playing : .paused, track: track,
                              itemsRemaining: items.count - index - 1, timeRemaining: left,
                              volume: volume, muted: muted)
            player.apply([zone], selectedZone: nil)
            player.applyQueue(Array(items[index...]), zone: officeID)
        }

        /// A plain window over the desktop, under the popover, so a
        /// recording shows nothing of what else is on screen.
        private func showBackdrop() {
            guard let screen = NSScreen.main else { return }
            let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.level = .floating
            window.ignoresMouseEvents = true
            window.isReleasedWhenClosed = false
            let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            window.backgroundColor = dark ? NSColor(white: 0.17, alpha: 1) : NSColor(white: 0.86, alpha: 1)
            window.orderFrontRegardless()
            backdrop = window
        }
    }

    // MARK: - List section seeding

    private static let officeID = ZoneID(rawValue: "office")

    // The album and the queue are real releases with their real covers
    // (Fixtures/Art). Two track lengths Roon didn't report are estimates:
    // "High-Tech Slow-Life" and "Alaiyah".
    private static let albumTitle = "High-Tech High-Life"
    private static let albumArtist = "1991"
    private static let albumTracks: [(String, Int)] = [
        ("High-Tech Low-Life", 145), ("High-Tech Cold-Life", 292), ("High-Tech Love-Life", 182),
        ("High-Tech Slow-Life", 216), ("Regulate", 260), ("No Hope", 210),
        ("Celebrated As Difficult", 199), ("No Fate", 168), ("Harm Autumn", 378),
        ("Alaiyah", 245), ("High-End", 84),
    ]
    /// 0-based index of the track the album fixtures start on (track 5).
    private static let albumStart = 4

    /// Plays the album from track 1 to track 5, one queue snapshot per track,
    /// so the session history holds tracks 1–4 like a real listen would.
    private static func seedAlbum(_ player: Player) {
        let items = albumTracks.enumerated().map { i, t in
            queueItem(id: 1000 + i, title: t.0, artist: albumArtist, album: albumTitle,
                      length: t.1, image: artworkKey)
        }
        let current = albumStart
        // The rest of track 5 plus tracks 6–11: 24 minutes.
        let remaining = albumTracks[current...].reduce(0) { $0 + $1.1 } - Track.current.seek
        seed(player, zones: [office(.playing, track: Track.current,
                                    itemsRemaining: items.count - current - 1, timeRemaining: remaining)])
        for start in 0...current {
            player.applyQueue(Array(items[start...]), zone: officeID)
        }
        setAlbum(player, title: albumTitle, titles: albumTracks.map(\.0))
    }

    private static func seedShortAlbum(_ player: Player) {
        let album = "18 1/2 Minute Gaps"
        let artist = "Turinn"
        let key = ImageKey(rawValue: "fixture-art-turinn")
        player.setArtwork(art("turinn"), for: key)
        let tracks: [(String, Int)] = [("Elba", 311), ("18 1/2 Minute Gaps", 456), ("Ovum", 228)]
        let items = tracks.enumerated().map { i, t in
            queueItem(id: 2000 + i, title: t.0, artist: artist, album: album, length: t.1, image: key)
        }
        let track = Track(title: "18 1/2 Minute Gaps", artist: artist, album: album, length: 456, seek: 140)
        seed(player, zones: [office(.playing, track: track, itemsRemaining: 1, timeRemaining: 456 - 140 + 228,
                                    image: key)])
        player.applyQueue(items, zone: officeID)
        player.applyQueue(Array(items[1...]), zone: officeID)
        setAlbum(player, title: album, titles: tracks.map(\.0))
    }

    /// Two played, "All Along" playing, four upcoming.
    private static func seedQueue(_ player: Player) {
        let entries: [(String, String, String, Int, String)] = [
            ("Heartbeat in the Brain", "VHS Head", "Trademark Ribbons of Gold", 115, "vhs-head"),
            ("Elba", "Turinn", "18 1/2 Minute Gaps", 311, "turinn"),
            (Track.queued.title, Track.queued.artist, Track.queued.album, Track.queued.length, "hildur"),
            ("No Hope", albumArtist, albumTitle, 210, "1991"),
            ("Galactic Cannibalism", "Volruptus", "Volruptus", 256, "volruptus"),
            ("Hunger", "Christoph de Babalon", "A Bond With Sorrow", 212, "de-babalon"),
            ("Hall of Mirrors", "Mumdance / Logos", "Proto", 213, "proto"),
        ]
        let current = 2
        let keys = entries.map { ImageKey(rawValue: "fixture-art-\($0.4)") }
        let items = entries.enumerated().map { i, e -> QueueItem in
            // The current track's cover is the header art; the rest are row thumbnails.
            if i == current {
                player.setArtwork(art(e.4), for: keys[i])
            } else {
                player.setArtwork(art(e.4), for: keys[i], scale: .small)
            }
            return queueItem(id: 201 + i, title: e.0, artist: e.1, album: e.2, length: e.3, image: keys[i])
        }
        let remaining = 18 * 60   // the rest of "All Along" plus the four upcoming
        seed(player, zones: [office(.playing, track: Track.queued,
                                    itemsRemaining: items.count - current - 1, timeRemaining: remaining,
                                    image: keys[current])])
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

        static let single = Track(
            title: "No Hope", artist: albumArtist, album: albumTitle,
            length: 210, seek: 62
        )
        static let long = Track(
            title: "Concerto for Two Violins, Strings and Continuo in D Minor, BWV 1043: II. Largo ma non tanto",
            artist: "Hilary Hahn, Margaret Batjer, Los Angeles Chamber Orchestra, Jeffrey Kahane",
            album: "Bach: Violin Concertos (Deluxe Edition with Bonus Recordings)",
            length: 3725, seek: 1204
        )
        static let current = Track(
            title: albumTracks[albumStart].0, artist: albumArtist, album: albumTitle,
            length: albumTracks[albumStart].1, seek: 104
        )
        static let queued = Track(
            title: "All Along", artist: "Hildur Guðnadóttir", album: "Where to From",
            length: 237, seek: 78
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
        _ state: Zone.State, track: Track?, itemsRemaining: Int? = nil, timeRemaining: Int? = nil,
        volume: Int = -35, muted: Bool = false, image: ImageKey? = nil
    ) -> Zone {
        var nowPlaying = "null"
        if let t = track {
            nowPlaying = """
            {
              "three_line": {"line1": \(json(t.title)), "line2": \(json(t.artist)), "line3": \(json(t.album))},
              "two_line": {"line1": \(json(t.title)), "line2": \(json(t.artist))},
              "one_line": {"line1": \(json(t.title))},
              "image_key": "\((image ?? artworkKey).rawValue)",
              "length": \(t.length),
              "seek_position": \(t.seek)
            }
            """
        }
        return zone(id: "office", name: "Office", state: state.rawValue, nowPlaying: nowPlaying, volume: volume,
                    muted: muted, itemsRemaining: itemsRemaining, timeRemaining: timeRemaining)
    }

    private static let kitchen = zone(id: "kitchen", name: "Kitchen", state: "stopped", nowPlaying: "null", volume: 40)

    /// Zones go through the same JSON decoder as the wire path, since
    /// `NowPlaying`/`Output` have no public memberwise init.
    private static func zone(
        id: String, name: String, state: String, nowPlaying: String, volume: Int, muted: Bool = false,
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
                       "volume": {"value": \(volume), "min": \(lo), "max": \(hi), "is_muted": \(muted)}}]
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

    /// The album's cover.
    private static let artwork: Data = art("1991")

    /// A cover from Fixtures/Art, bundled with the fixture host only.
    private static func art(_ name: String) -> Data {
        guard let url = Bundle.main.url(forResource: name, withExtension: "jpg"),
              let data = try? Data(contentsOf: url) else {
            fatalError("fixture art \(name).jpg is not in the bundle")
        }
        return data
    }

    /// Generated cover (a two-tone gradient with a ring) for the made-up
    /// long-title track.
    private static let generatedKey = ImageKey(rawValue: "fixture-generated")
    private static let generatedArtwork: Data = renderArtwork(
        NSColor(calibratedRed: 0.86, green: 0.36, blue: 0.42, alpha: 1),
        NSColor(calibratedRed: 0.22, green: 0.42, blue: 0.36, alpha: 1)
    )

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
