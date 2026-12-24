import Foundation
import os
import CentipedeCore
import ListenBrainz
import RoonKit

private let log = Logger(subsystem: CentipedeLog.subsystem, category: "hub")

/// The one Roon client on this Mac and everything built on it: live zones,
/// the shared selected zone, transport, queue, images, browse, library,
/// history, HQPlayer, listening stats (ListenBrainz/Last.fm) and the connection lifecycle (`HubConnection.swift`).
///
/// Two faces: `HubAPI` (Codable models, served over HTTP by `HubServer`) and
/// an in-process surface for the app (`subscribe()`, `subscribeZones()`,
/// `state()`, `EmbeddedHub`).
///
/// Every file lives under the injected `configDir`; the hub never touches a
/// default home path.
public actor Hub: HubAPI, EmbeddedHub {
    /// Every delay the hub uses, so tests can shrink them.
    public struct Timing: Sendable {
        /// How long a reachability probe of the Core may take. The hub does
        /// not enforce it: whoever builds the injected `CoreProbing` passes it
        /// on (`LiveCoreProbe(timeout:)`).
        public var probeBudget: Duration
        /// How often the reachability monitor re-probes (it also probes on
        /// every network path change); what brings the hub back from away.
        public var awayReprobe: Duration
        /// Pause before the second look at an `.away` that hit a connected
        /// session with no recent path change (`AwayPolicy`).
        public var confirm: Duration
        /// An `.away` this soon after a network path change is put down to it
        /// and acted on at once (`AwayPolicy`).
        public var pathChangeWindow: Duration
        /// How long `.reconnecting` must last before it is reported.
        public var reconnectingDebounce: Duration
        /// Delay between connect attempts after a failure.
        public var connectRetry: Duration
        /// Pause between SOOD rounds when no `coreHost` is configured.
        public var discoveryRetry: Duration
        /// Minimum spacing of `now_playing` events that only move the position.
        public var nowPlayingTick: Duration
        /// How long to wait before re-opening a queue subscription that failed
        /// before delivering anything.
        public var queueRetry: Duration
        /// The hub's clock; tests inject a manual one. It stamps times only
        /// (now-playing throttle, queue-retry window, path changes); every
        /// delay above is a real `Task.sleep` of that duration.
        public var now: @Sendable () -> ContinuousClock.Instant
        /// Wall-clock time for library walks: a walk's start (the prune
        /// cutoff) and the age of the last completed walk.
        public var wallClock: @Sendable () -> Date
        /// A cache whose last completed walk is older than this is walked
        /// again when the hub connects (never-walked caches always are).
        public var autoWalkAfter: TimeInterval
        /// The most one HQPlayer call (connect and the command) may take.
        public var hqplayerDeadline: Duration
        public static let defaultHQPlayerDeadline: Duration = .seconds(3)

        public init(
            probeBudget: Duration = .seconds(2),
            awayReprobe: Duration = .seconds(60),
            confirm: Duration = .seconds(5),
            pathChangeWindow: Duration = .seconds(5),
            reconnectingDebounce: Duration = .seconds(2),
            connectRetry: Duration = .seconds(10),
            nowPlayingTick: Duration = .seconds(1),
            queueRetry: Duration = .seconds(10),
            discoveryRetry: Duration = .seconds(60),
            now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
            wallClock: @escaping @Sendable () -> Date = { Date() },
            autoWalkAfter: TimeInterval = 7 * 24 * 3600,
            hqplayerDeadline: Duration = Timing.defaultHQPlayerDeadline
        ) {
            self.probeBudget = probeBudget
            self.awayReprobe = awayReprobe
            self.confirm = confirm
            self.pathChangeWindow = pathChangeWindow
            self.reconnectingDebounce = reconnectingDebounce
            self.connectRetry = connectRetry
            self.nowPlayingTick = nowPlayingTick
            self.queueRetry = queueRetry
            self.discoveryRetry = discoveryRetry
            self.now = now
            self.wallClock = wallClock
            self.autoWalkAfter = autoWalkAfter
            self.hqplayerDeadline = hqplayerDeadline
        }
    }

    public typealias MakeRoon = @Sendable (ExtensionInfo, any PairingPersistence, (any LibraryLookup)?) -> any RoonControlling

    // MARK: configuration

    let configDir: URL
    let configFile: URL
    let imagesDir: URL
    let extensionInfo: ExtensionInfo
    let persistence: any PairingPersistence
    let makeRoon: MakeRoon
    let probe: any CoreProbing
    /// Network path updates (`true` while satisfied); called once per
    /// reachability monitor. Re-published raw by `pathChanges()`.
    let pathChangeSource: @Sendable () -> AsyncStream<Bool>
    let timing: Timing
    /// Network clients for HQPlayer, Last.fm and ListenBrainz (stubbed in tests).
    let external: ExternalServices
    /// Keeps ListenBrainz calls a second apart, as its API asks.
    let listenBrainzSpacer = RequestSpacer(interval: 1)
    /// Library cache under `configDir/library.db`, handed to the Roon client
    /// as its browse preflight. Nil if the database couldn't be opened.
    let library: LibraryCache?
    /// Listening history under `configDir/history.jsonl`; fed from every zone
    /// update, not from client requests.
    let history: HistoryLogger

    // MARK: live state

    /// The current Roon client; Reset Pairing replaces it.
    var roon: any RoonControlling
    var roonState: RoonState = .disconnected
    var zoneList: [Zone] = []
    var selectedZoneId: String?
    var lastNowPlaying: NowPlaying?
    var lastNowPlayingAt: ContinuousClock.Instant?
    /// Last `zones` event payload; seek ticks re-push identical lists.
    var lastZoneInfos: [ZoneInfo]?
    /// After an early queue-follow failure: that zone is not re-followed
    /// before `after`, and `queueRetryTask` retries it then.
    var queueRetry: (zone: ZoneID, after: ContinuousClock.Instant)?
    var queueRetryTask: Task<Void, Never>?
    /// Zone whose queue `queueTask` is following.
    var queueZone: ZoneID?
    var queueTask: Task<Void, Never>?
    /// Bumped by every follow start and stop; a follow task that ends after
    /// being superseded changes nothing.
    var queueFollowGeneration: UInt64 = 0
    /// The follow is running (it may stay `queueZone` after its stream ends).
    var queueFollowActive = false
    /// The followed zone's latest queue, replayed to a new in-process follower.
    var queueSnapshot: [QueueItem]?
    /// In-process followers of the followed zone's queue (the app's
    /// `HubPlayback.queue(for:)`), each with its item limit. They share the
    /// hub's one Roon subscription and end when the follow does.
    var queueFollowers: [UInt64: QueueFollower] = [:]
    var nextQueueFollowerId: UInt64 = 0
    /// Serial chain of history writes, so zone updates are logged in order.
    var historyTail: Task<Void, Never>?
    /// State of the background library walk.
    var rebuild = RebuildState()
    var rebuildTask: Task<Void, Never>?
    /// The latest connect's check for an automatic walk (tests await it).
    var autoWalkCheck: Task<Void, Never>?
    private var roonTasks: [Task<Void, Never>] = []
    /// What carries out asks (`Hub+Ask.swift`); owned by the app, so weak.
    /// Internal rather than private only because the extension lives in
    /// another file.
    weak var askHandler: (any AskHandling)?
    /// Bumped whenever `roon` is replaced; stream values from an older client
    /// are dropped, and calls in flight on it fail as `roon_disconnected`.
    var roonGeneration: UInt64 = 0
    /// The connection loop's state (`HubConnection.swift`).
    var conn = HubConnection()

    // MARK: event fan-out

    nonisolated let events = EventBus<HubEvent>()
    nonisolated let zoneBus = EventBus<[Zone]>(replayLatest: true)
    /// Raw probe answers, before any confirm delay (Sparkle's update gate).
    nonisolated let reachabilityBus = EventBus<Reachability>(replayLatest: true)
    /// Every connection-state change (and every `.connected`), on its own
    /// stream so a flood of other events can't push one out of the app's
    /// buffer. Replays the current state to a new subscriber.
    nonisolated let roonStateBus = EventBus<RoonState>(replayLatest: true)
    nonisolated let pathBus = EventBus<Void>()

    public init(
        configDir: URL,
        extensionInfo: ExtensionInfo,
        persistence: any PairingPersistence,
        makeRoon: @escaping MakeRoon,
        probe: any CoreProbing,
        pathChanges: @escaping @Sendable () -> AsyncStream<Bool>,
        timing: Timing = .init(),
        external: ExternalServices = .live
    ) {
        self.configDir = configDir
        self.configFile = configDir.appendingPathComponent("config.json", isDirectory: false)
        self.imagesDir = configDir.appendingPathComponent("images", isDirectory: true)
        self.extensionInfo = extensionInfo
        self.persistence = persistence
        self.makeRoon = makeRoon
        self.probe = probe
        self.pathChangeSource = pathChanges
        self.timing = timing
        self.external = external

        let libraryPath = configDir.appendingPathComponent("library.db", isDirectory: false)
        do {
            try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
            self.library = try LibraryCache(path: libraryPath)
        } catch {
            log.error("library cache unavailable at \(libraryPath.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            self.library = nil
        }

        self.history = HistoryLogger(
            path: configDir.appendingPathComponent("history.jsonl", isDirectory: false),
            cache: library
        )

        self.selectedZoneId = CentipedeConfig.load(from: configFile).selectedZoneId
        roonStateBus.publish(.disconnected)
        let roon = makeRoon(extensionInfo, persistence, library)
        self.roon = roon
        Task { await self.observe(roon, generation: 0) }
    }

    /// The production hub: a real `RoonClient`, the live Core probe (with
    /// `timing.probeBudget`) and the system's network path monitor.
    public static func live(
        configDir: URL,
        extensionInfo: ExtensionInfo,
        persistence: any PairingPersistence,
        timing: Timing = .init()
    ) -> Hub {
        let budget = timing.probeBudget.components
        let timeout = Double(budget.seconds) + Double(budget.attoseconds) / 1e18
        return Hub(
            configDir: configDir,
            extensionInfo: extensionInfo,
            persistence: persistence,
            makeRoon: { info, persistence, library in
                RoonClient(extension: info, persistence: persistence, library: library)
            },
            probe: LiveCoreProbe(timeout: timeout),
            pathChanges: { ReachabilityMonitor.liveDefaultPathChanges() },
            timing: timing
        )
    }

    deinit {
        roonTasks.forEach { $0.cancel() }
        conn.loopTask?.cancel()
        conn.connectTask?.cancel()
        conn.pendingReconnecting?.cancel()
        queueTask?.cancel()
        queueRetryTask?.cancel()
        rebuildTask?.cancel()
        autoWalkCheck?.cancel()
        queueFollowers.values.forEach { $0.continuation.finish() }
        events.finish()
        zoneBus.finish()
        reachabilityBus.finish()
        roonStateBus.finish()
        pathBus.finish()
    }

    // MARK: in-process surface

    /// Every hub event, multicast; each subscriber has its own 64-deep buffer.
    public nonisolated func subscribe() -> AsyncStream<HubEvent> { events.subscribe() }

    /// RoonKit zones for the app; a new subscriber first gets the latest list.
    public nonisolated func subscribeZones() -> AsyncStream<[Zone]> { zoneBus.subscribe() }

    /// The Roon connection state: the current one first, then every change
    /// (`.connected` on every reconnect).
    public nonisolated func roonStates() -> AsyncStream<RoonState> { roonStateBus.subscribe() }

    public func state() -> HubState {
        HubState(roon: roonState, selectedZoneId: selectedZoneId)
    }

    /// What a new `GET /v1/events` client gets before live events (the
    /// `HubServer` snapshot): the connection state, the selection, the
    /// zones, the default zone's now playing and the followed zone's queue.
    public func eventSnapshot() -> [HubEvent] {
        var out: [HubEvent] = [.roon(roonState), .hub(state()), .zones(zoneList.map(Self.zoneInfo))]
        if let zone = defaultNowPlayingZone() { out.append(.nowPlaying(Self.nowPlaying(zone))) }
        if let zone = queueZone, let items = queueSnapshot {
            out.append(.queue(zone: zone.rawValue, items: items.map(Self.queueEntry)))
        }
        return out
    }

    public func health() async throws -> HubHealth {
        let core: String? = if case .connected(let name) = roonState { name } else { nil }
        return HubHealth(hubVersion: Self.version, roon: roonState, coreName: core,
                         ask: await askHandler?.askHealth())
    }

    /// The host app's version (the hub is embedded in Centipede.app);
    /// "dev" when there is none (tests, `swift run`).
    static var version: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? CLIVersion.dev
    }

    // MARK: Roon streams

    /// Follows `client`'s connection state and zones (each stream is
    /// single-consumer, so once per client) until it is replaced.
    func observe(_ client: any RoonControlling, generation: UInt64) {
        guard generation == roonGeneration else { return }
        roonTasks.forEach { $0.cancel() }
        let states = Task { [weak self] in
            for await s in client.connectionState {
                guard let self else { return }
                await self.handle(connection: s, generation: generation)
            }
        }
        let zones = Task { [weak self] in
            for await zs in client.zones {
                guard let self else { return }
                await self.handle(zones: zs, generation: generation)
            }
        }
        roonTasks = [states, zones]
    }

    static func roonState(for s: RoonClient.ConnectionState) -> RoonState {
        switch s {
        case .disconnected: return .disconnected
        case .discovering: return .searching
        case .awaitingPairing: return .awaitingPairing
        case .connected(let core): return .connected(coreName: core.displayName)
        case .reconnecting: return .reconnecting
        case .failed(let message): return .failed(message)
        }
    }

    private func handle(zones zs: [Zone], generation: UInt64) {
        // A replaced client's, or (once away) a late snapshot, must not bring
        // back stale zones.
        guard clientEventsApply(generation) else { return }
        zoneList = zs
        recordHistory(zs)
        // The app gets every update (it animates position from these).
        zoneBus.publish(zs)
        // RoonKit re-pushes the whole list on every seek tick; ZoneInfo has no
        // position, so most of those are identical and are not re-sent.
        let infos = zs.map(Self.zoneInfo)
        if infos != lastZoneInfos {
            lastZoneInfos = infos
            events.publish(.zones(infos))
        }
        publishNowPlayingIfChanged()
        followQueueOfDefaultZone()
    }

    /// Publishes the default zone's now playing when it changed. A change of
    /// position alone while playing is sent at most once per
    /// `timing.nowPlayingTick` (the next tick carries the dropped position);
    /// a seek while paused/stopped, or any other change, goes out at once.
    func publishNowPlayingIfChanged() {
        guard let zone = defaultNowPlayingZone() else { return }
        let np = Self.nowPlaying(zone)
        guard np != lastNowPlaying else { return }
        let now = timing.now()
        if let last = lastNowPlaying, let at = lastNowPlayingAt,
           np.state == "playing",   // paused/stopped seeks have no follow-up tick
           Self.differsOnlyInPosition(last, np),
           now - at < timing.nowPlayingTick {
            return
        }
        lastNowPlaying = np
        lastNowPlayingAt = now
        events.publish(.nowPlaying(np))
    }

    static func differsOnlyInPosition(_ a: NowPlaying, _ b: NowPlaying) -> Bool {
        a.zone == b.zone && a.track == b.track && a.artist == b.artist && a.album == b.album
            && a.lengthSec == b.lengthSec && a.state == b.state && a.imageKey == b.imageKey
    }
}

// MARK: - HubPlayback

extension Hub {
    /// The followed default zone's queue is served from the hub's own
    /// subscription (`shareQueueFollow`); any other zone gets its own.
    public func queue(for zone: ZoneID, maxItemCount: Int) async throws -> AsyncThrowingStream<[QueueItem], Error> {
        if let e = connectionError() { throw e }
        if zone == queueZone, queueFollowActive, maxItemCount > 0, maxItemCount <= Routes.defaultQueueLimit {
            return shareQueueFollow(limit: maxItemCount)
        }
        return try await roonCall { try await roon.queue(for: zone, maxItemCount: maxItemCount) }
    }

    public func albumTracks(title: String, artist: String?, imageKey: ImageKey?) async throws -> AlbumTrackList? {
        try await roonCall { try await roon.albumTracks(title: title, artist: artist, imageKey: imageKey) }
    }

    public func playAlbum(title: String, artist: String?, imageKey: ImageKey?, zone: ZoneID) async throws {
        try await roonCall { try await roon.playAlbum(title: title, artist: artist, imageKey: imageKey, zone: zone) }
    }

    public func playFromQueue(queueItemId: Int, in zone: ZoneID) async throws {
        try await roonCall { try await roon.playFromQueue(queueItemId: queueItemId, in: zone) }
    }

    public func image(_ key: ImageKey, scale: ImageScale) async throws -> Data {
        try await roonCall { try await roon.image(key, scale: scale) }
    }

    // The app's direct controls (RoonKit types, no zone resolution).

    public func control(_ action: TransportAction, in zone: ZoneID) async throws {
        try await roonCall { try await roon.control(action, in: zone) }
    }

    public func setVolume(_ value: Int, outputId: String) async throws {
        try await roonCall { try await roon.setVolume(value, outputId: outputId) }
    }

    public func setMute(_ muted: Bool, outputId: String) async throws {
        try await roonCall { try await roon.setMute(muted, outputId: outputId) }
    }
}
