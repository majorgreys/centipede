import Foundation
import Observation
import RoonKit

@MainActor
@Observable
final class Player {
    enum State: Equatable {
        case searching
        case awaitingPairing
        case playing(Zone)
        case idle(Zone)
        case zoneUnavailable(zoneName: String, available: [Zone])
        /// Connected, but the Core has no zones (with no zone selected):
        /// Roon on the last device was quit. Plain icon, no title.
        case noZones
        case reconnecting
        case failed(String)
        case localNetworkBlocked
        /// The Roon Core isn't reachable (off the home network, Core down, or
        /// a different Core at its address). Quiet: gray icon, no panels.
        case away
    }

    var state: State = .searching {
        didSet {
            refreshMenuBarAppearance()
            onStateChange?(state)
        }
    }
    /// Called after every state change (the widget feed). nil in fixture builds.
    @ObservationIgnored var onStateChange: ((State) -> Void)?
    /// Called when header art (not a `.small` thumbnail) arrives.
    @ObservationIgnored var onLargeArtwork: ((ImageKey) -> Void)?
    /// The experimental menu bar title settings; nil while they're off.
    var menuBarTitle: MenuBarTitleOptions? {
        didSet { refreshMenuBarAppearance() }
    }

    private func refreshMenuBarAppearance() {
        updatePausedTitleTimer()
        let next = MenuBarLabel.Appearance(state: state, title: menuBarTitle,
                                           pausedTooLong: pausedTitleExpired)
        if next != menuBarAppearance { menuBarAppearance = next }
    }

    // MARK: Paused menu bar title

    /// What the "Clear after" timer runs for: this zone paused on this
    /// track, with this delay. A different key restarts the timer; nil stops it.
    private struct PausedTitleKey: Equatable {
        let zone: ZoneID
        let text: String
        let delay: Duration
    }
    private var pausedTitleKey: PausedTitleKey?
    private var pausedTitleTask: Task<Void, Never>?
    /// The paused track's "Clear after" time has passed.
    private(set) var pausedTitleExpired = false
    /// Waits out the "Clear after" time; tests replace it.
    var pausedTitleSleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    /// One sleep per pause, not a tick: started when a titled track is seen
    /// paused, restarted by another track or delay, stopped by playing.
    /// Counted from when Centipede sees the pause (Roon gives no time).
    private func updatePausedTitleTimer() {
        var key: PausedTitleKey?
        if let options = menuBarTitle, let delay = options.paused.clearAfter,
           case .playing(let zone) = state, MenuBarLabel.Appearance.isPaused(zone),
           let title = MenuBarTitle(zone: zone, content: options.content, width: options.width) {
            key = PausedTitleKey(zone: zone.id, text: title.fullText, delay: delay)
        }
        guard key != pausedTitleKey else { return }
        pausedTitleKey = key
        pausedTitleTask?.cancel()
        pausedTitleTask = nil
        pausedTitleExpired = false
        guard let key else { return }
        let sleep = pausedTitleSleep
        pausedTitleTask = Task { [weak self] in
            do { try await sleep(key.delay) } catch { return }
            guard let self, !Task.isCancelled, self.pausedTitleKey == key else { return }
            self.pausedTitleExpired = true
            self.refreshMenuBarAppearance()
        }
    }
    /// What the status item shows. Changes only when the icon, tint or
    /// tooltip does, not on every seek tick, so the menubar label (which
    /// reads only this) isn't redrawn once a second while playing.
    private(set) var menuBarAppearance = MenuBarLabel.Appearance(state: .searching)
    var allZones: [Zone] = []
    /// The user's chosen zone, as last passed to `apply` (or set by the
    /// coordinator before the first snapshot); nil = first zone.
    var selectedZone: ZoneID?

    /// The zone a state without its own zone shows (the reconnecting banner
    /// over the last now-playing): the selected zone, else the first when
    /// none is selected or the selected one is gone.
    var displayZone: Zone? {
        if let selectedZone, let zone = allZones.first(where: { $0.id == selectedZone }) {
            return zone
        }
        return allZones.first
    }

    // MARK: Artwork

    /// Per-cache entry cap. Thumbnails (`.small`, a few KB each) for a full
    /// queue plus history need well over the old 32.
    static let artworkCacheCapacity = 128
    /// Header art, fetched at `.large`.
    private(set) var artworkCache = ArtworkCache(capacity: artworkCacheCapacity)
    /// List-row thumbnails, fetched at `.small`.
    private(set) var thumbnailCache = ArtworkCache(capacity: artworkCacheCapacity)

    /// `.small` goes to the thumbnail cache; anything else is header art.
    func setArtwork(_ data: Data, for key: ImageKey, scale: ImageScale = .large) {
        if scale == .small {
            thumbnailCache.insert(data, for: key)
        } else {
            artworkCache.insert(data, for: key)
            onLargeArtwork?(key)
        }
    }

    /// A row thumbnail, falling back to the header art for the same key.
    func thumbnail(for key: ImageKey) -> Data? {
        thumbnailCache[key] ?? artworkCache[key]
    }

    // MARK: Queue, history, album

    /// The selected zone's queue; `queue[0]` is the playing item. Empty until
    /// the subscription delivers, and again after a reconnect until it re-delivers.
    private(set) var queue: [QueueItem] = []
    private(set) var history = SessionHistory()
    /// Track list for `queue[0]`'s album, when the browse lookup found it.
    private(set) var album: AlbumTrackList?
    /// True once the current subscription has delivered a snapshot.
    var queueLoaded = false
    /// The current subscription is delivering. False before the first
    /// snapshot, after the stream ends or fails (rows may stay visible as
    /// their last contents), and after a reconnect until it re-delivers.
    /// Views disable row clicks while false; their queue_item_ids may be stale.
    private(set) var queueLive = false
    /// The zone `queue`, `history` and `album` belong to.
    private(set) var queueZone: ZoneID?
    /// `albumKey(for: queue[0])`: the album `setAlbum` will accept.
    private(set) var currentAlbumKey: String?

    /// Protocol probing left `play_from_here` on an already-played item
    /// unverified, so played rows aren't jump targets (album rows re-queue).
    var canJumpToPlayed: Bool { false }

    /// Album lookup key: album name (`line3`) + `image_key`. nil when the item
    /// has no album name.
    static func albumKey(for item: QueueItem) -> String? {
        guard let album = item.displayAlbum else { return nil }
        return album + "\u{1F}" + (item.imageKey?.rawValue ?? "")
    }

    func applyQueue(_ items: [QueueItem], zone: ZoneID) {
        if zone != queueZone { resetQueueState(for: zone) }

        var nextHistory = history
        nextHistory.observe(queue: items)
        // Same-value guards, as in `apply`: the subscription may re-send an
        // identical snapshot and every write re-renders the list.
        if history != nextHistory { history = nextHistory }
        if queue != items { queue = items }
        if !queueLoaded { queueLoaded = true }
        if !queueLive { queueLive = true }

        let key = items.first.flatMap(Self.albumKey)
        if key != currentAlbumKey {
            currentAlbumKey = key
            if album != nil { album = nil }
        }
    }

    /// Called when a (re)subscription starts. A different zone drops the old
    /// zone's queue, history and album; the same zone (reconnect) keeps history
    /// and album but drops the queue, so the list isn't shown as live until
    /// the new subscription delivers.
    /// `nil` (the selected zone is missing) drops everything.
    func invalidateQueue(for zone: ZoneID?) {
        if zone == nil || zone != queueZone {
            resetQueueState(for: zone)
            return
        }
        if !queue.isEmpty { queue = [] }
        if queueLoaded { queueLoaded = false }
        if queueLive { queueLive = false }
    }

    /// The subscription ended or failed while the socket may still be up.
    /// The last rows stay, but aren't live.
    func markQueueNotLive() {
        if queueLive { queueLive = false }
    }

    /// Store a lookup result. Ignored when `key` is no longer the playing
    /// album's (the lookup finished after the track changed).
    func setAlbum(_ album: AlbumTrackList?, forKey key: String) {
        guard key == currentAlbumKey, self.album != album else { return }
        self.album = album
    }

    func playbackList(for zone: Zone) -> PlaybackList {
        guard zone.id == queueZone else { return .none }
        return PlaybackList.resolve(
            nowPlaying: zone.nowPlaying, queue: queue, history: history.items,
            album: album, shuffle: zone.settings?.shuffle ?? false,
            knownLengths: history.knownLengths, canJumpToPlayed: canJumpToPlayed
        )
    }

    private func resetQueueState(for zone: ZoneID?) {
        queueZone = zone
        if !queue.isEmpty { queue = [] }
        if history != SessionHistory() { history = SessionHistory() }
        if album != nil { album = nil }
        currentAlbumKey = nil
        if queueLoaded { queueLoaded = false }
        if queueLive { queueLive = false }
        if pendingJumpRowID != nil { pendingJumpRowID = nil }
        if jumpFailed { jumpFailed = false }
    }

    // MARK: Jumps

    /// The row a jump is in flight for; its glyph pulses.
    private(set) var pendingJumpRowID: String?
    /// The last jump failed; the section header reads "Couldn't jump".
    private(set) var jumpFailed = false

    /// Starts a jump. Returns false (and changes nothing) while another is pending.
    func beginJump(rowID: String) -> Bool {
        guard pendingJumpRowID == nil else { return false }
        pendingJumpRowID = rowID
        if jumpFailed { jumpFailed = false }
        return true
    }

    func endJump(failed: Bool) {
        if pendingJumpRowID != nil { pendingJumpRowID = nil }
        if jumpFailed != failed { jumpFailed = failed }
    }

    /// The jump was abandoned (reconnect or client replaced): clears the
    /// pending row without reporting a failure.
    func cancelJump() {
        if pendingJumpRowID != nil { pendingJumpRowID = nil }
        if jumpFailed { jumpFailed = false }
    }

    func clearJumpFailed() {
        if jumpFailed { jumpFailed = false }
    }

    /// The Core went out of reach. Drops every zone, so neither the popover
    /// nor the tooltip keeps a stale now-playing card; the next zones
    /// snapshot after reconnecting brings them back.
    func enterAway() {
        if !allZones.isEmpty { allZones = [] }
        if state != .away { state = .away }
    }

    func apply(_ zones: [Zone], selectedZone: ZoneID?) {
        // Guard same-value writes — @Observable still notifies on identical assignments,
        // which would re-render every popover view at the seek-update tick rate.
        if allZones != zones { allZones = zones }
        if self.selectedZone != selectedZone { self.selectedZone = selectedZone }

        let next = nextState(zones: zones, selectedZone: selectedZone)
        if state != next { state = next }
    }

    private func nextState(zones: [Zone], selectedZone: ZoneID?) -> State {
        if let id = selectedZone {
            guard let zone = zones.first(where: { $0.id == id }) else {
                return .zoneUnavailable(zoneName: id.rawValue, available: zones)
            }
            return stateFor(zone)
        }
        // `HubBinding` passes an empty list on only while connected, so it is
        // the Core's own: the last card (and menu bar title) must go.
        guard let first = zones.first else { return .noZones }
        return stateFor(first)
    }

    /// `.playing` covers both playing and paused (a track is loaded). `.idle` is
    /// reserved for the genuine empty-queue case — no track loaded at all.
    /// The view layer derives `isPlaying` from `zone.state == .playing`.
    private func stateFor(_ zone: Zone) -> State {
        zone.nowPlaying != nil ? .playing(zone) : .idle(zone)
    }
}

/// Capped FIFO cache so a long listening session doesn't accumulate hundreds
/// of image blobs in memory. Re-inserting an existing key keeps its position.
struct ArtworkCache: Equatable {
    let capacity: Int
    private var storage: [ImageKey: Data] = [:]
    private var order: [ImageKey] = []

    init(capacity: Int) { self.capacity = capacity }

    subscript(key: ImageKey) -> Data? { storage[key] }
    var count: Int { storage.count }

    mutating func insert(_ data: Data, for key: ImageKey) {
        if storage[key] == nil { order.append(key) }
        storage[key] = data
        while order.count > capacity {
            storage.removeValue(forKey: order.removeFirst())
        }
    }
}
