import Foundation
import RoonKit
import protocol CentipedeHub.HubPlayback

// Owns everything between the embedded hub and `Player` for the popover's
// list: the queue subscription, the album lookup, artwork fetches and
// click-to-jump. Roon calls go through `HubPlayback` (the hub; tests
// substitute a fake).

@MainActor
final class PlaybackCoordinator {
    struct Timing {
        /// How long a re-queued album may take to show up in the queue.
        var requeueTimeout: Duration = .seconds(5)
        /// How long a jump stays pending waiting for the zone to report the
        /// track. The zone is the only confirmation (Roon 2.75 never replies to
        /// `play_from_here`), and HQPlayer zones can take a few seconds to start.
        var confirmTimeout: Duration = .seconds(5)
        /// How long "Couldn't jump" stays up.
        var failedFlagDuration: Duration = .seconds(3)
        var pollInterval: Duration = .milliseconds(100)
    }

    enum JumpError: Error {
        case noAlbum
        case requeueTimedOut
        /// The zone never reported the clicked track within `confirmTimeout`.
        case notConfirmed
    }

    let player: Player
    let timing: Timing

    /// The user's chosen zone (config `selectedZoneId`); nil = first zone.
    private(set) var selectedZone: ZoneID?
    /// False when both `showTrackList` and `showTrackPosition` are off.
    var queueEnabled = true {
        didSet {
            guard queueEnabled != oldValue else { return }
            let zone = subscribedZone ?? effectiveZone(in: player.allZones)
            subscribedZone = nil
            ensureSubscription(for: zone)
        }
    }

    private var service: (any HubPlayback)?

    // Queue subscription. `subscribedZone` stays set after the stream ends
    // (socket drop, rejected subscription); only `.connected` or a zone
    // change starts a new one, so a dead subscription isn't retried on every
    // zones tick.
    private var subscribedZone: ZoneID?
    private var queueTask: Task<Void, Never>?
    private var subscriptionGeneration = 0

    // Album lookup, keyed by `Player.albumKey`. Successful results (including
    // "not found") are cached; failures are not, so a later visit retries.
    private static let albumCacheLimit = 64
    private var albumCache: [String: AlbumTrackList?] = [:]
    private var albumKeyRequested: String?
    private var albumLookupTask: Task<Void, Never>?

    private var headerArtInFlight: Set<ImageKey> = []
    private var thumbnailsInFlight: Set<ImageKey> = []

    private var jumpTask: Task<Void, Never>?
    private var jumpGeneration = 0

    init(player: Player, timing: Timing = Timing()) {
        self.player = player
        self.timing = timing
    }

    // MARK: - Inputs

    /// Every `.connected` (first connect and each reconnect), with the hub
    /// that connected. The old queue stream died with the socket,
    /// so resubscribe. A jump still in flight used the old connection's queue
    /// ids: drop it rather than let it fire against this one.
    func connected(service: any HubPlayback) {
        self.service = service
        cancelJump()
        let zone = subscribedZone ?? effectiveZone(in: player.allZones)
        subscribedZone = nil
        ensureSubscription(for: zone)
    }

    /// The hub lost the Core (away, Local Network denied) or the pairing is
    /// being reset. Stops using it at once: no queue subscription, album
    /// lookup or jump keeps running. The next `connected(service:)` resumes.
    func disconnected() {
        service = nil
        queueTask?.cancel()
        queueTask = nil
        subscriptionGeneration += 1
        albumLookupTask?.cancel()
        albumLookupTask = nil
        // The new client may pair with another Core (or a reinstalled one):
        // look albums up again through it.
        albumKeyRequested = nil
        albumCache.removeAll()
        cancelJump()
        player.markQueueNotLive()
    }

    /// Each zones snapshot.
    func zonesChanged(_ zones: [Zone]) {
        player.apply(zones, selectedZone: selectedZone)
        let zoneID = effectiveZone(in: zones)
        ensureSubscription(for: zoneID)
        if let zone = zones.first(where: { $0.id == zoneID }),
           let key = zone.nowPlaying?.imageKey {
            fetchHeaderArt(key)
        }
    }

    func selectZone(_ id: ZoneID?) {
        selectedZone = id
        player.selectedZone = id
        // Before the first zones snapshot there is nothing to re-apply, and
        // applying [] with a selection would show "zone unavailable".
        guard !player.allZones.isEmpty else { return }
        zonesChanged(player.allZones)
    }

    // MARK: - Subscription

    /// The zone the popover shows: the selected one if present, else the
    /// first; nil when the selected zone is missing.
    private func effectiveZone(in zones: [Zone]) -> ZoneID? {
        if let selectedZone {
            return zones.contains(where: { $0.id == selectedZone }) ? selectedZone : nil
        }
        return zones.first?.id
    }

    private func ensureSubscription(for zone: ZoneID?) {
        guard zone != subscribedZone else { return }
        queueTask?.cancel()
        queueTask = nil
        subscriptionGeneration += 1
        subscribedZone = zone

        if zone == nil || zone != player.queueZone {
            // Zone change, or the selected zone went missing: a jump in
            // flight belongs to the old zone.
            jumpGeneration += 1
            jumpTask?.cancel()
            jumpTask = nil
            albumKeyRequested = nil
        }
        // nil drops the old zone's queue, history and album too.
        player.invalidateQueue(for: zone)

        guard let zone, queueEnabled, let service else { return }
        let generation = subscriptionGeneration
        queueTask = Task { [weak self] in
            do {
                let stream = try await service.queue(for: zone, maxItemCount: PlaybackList.queueSubscriptionLimit)
                for try await items in stream {
                    guard let self, generation == self.subscriptionGeneration else { return }
                    self.handleQueue(items, zone: zone)
                }
                appLog.info("queue subscription for \(zone.rawValue, privacy: .public) ended")
            } catch {
                guard !Task.isCancelled else { return }
                appLog.error("queue subscription for \(zone.rawValue, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            }
            // Roon ended it (or the socket is dropping) while this is still the
            // current subscription: keep the last rows but stop treating their
            // ids as live. No retry; `.connected` or a zone change resubscribes.
            guard let self, !Task.isCancelled, generation == self.subscriptionGeneration else { return }
            self.player.markQueueNotLive()
        }
    }

    private func handleQueue(_ items: [QueueItem], zone: ZoneID) {
        player.applyQueue(items, zone: zone)
        if let head = items.first, let key = Player.albumKey(for: head) {
            lookUpAlbum(for: head, key: key)
        }
        if let zone = player.allZones.first(where: { $0.id == zone }),
           case .queue(let rows) = player.playbackList(for: zone) {
            fetchThumbnails(rows.compactMap(\.imageKey))
        }
    }

    // MARK: - Album lookup

    private func lookUpAlbum(for head: QueueItem, key: String) {
        guard key != albumKeyRequested else { return }
        albumKeyRequested = key
        albumLookupTask?.cancel()
        albumLookupTask = nil
        if let cached = albumCache[key] {
            player.setAlbum(cached, forKey: key)
            return
        }
        guard let service, let title = head.displayAlbum else { return }
        let artist = head.displayArtist, imageKey = head.imageKey
        // The browse round trips run on the hub's Roon client, not here.
        albumLookupTask = Task { [weak self] in
            do {
                let album = try await service.albumTracks(title: title, artist: artist, imageKey: imageKey)
                guard let self, !Task.isCancelled else { return }
                if self.albumCache.count >= Self.albumCacheLimit { self.albumCache.removeAll() }
                self.albumCache[key] = .some(album)
                // Player drops it if the playing album changed meanwhile.
                self.player.setAlbum(album, forKey: key)
            } catch {
                guard !Task.isCancelled else { return }
                // Never the album title: track details stay out of the unified log.
                appLog.error("album lookup failed: \(String(describing: error), privacy: .public)")
                // Allow a retry the next time this album comes round.
                if self?.albumKeyRequested == key { self?.albumKeyRequested = nil }
            }
        }
    }

    // MARK: - Artwork

    private func fetchHeaderArt(_ key: ImageKey) {
        guard player.artworkCache[key] == nil, !headerArtInFlight.contains(key), let service else { return }
        headerArtInFlight.insert(key)
        // Not awaited inline: it would hold up the next zones snapshot.
        Task { [weak self] in
            let data = try? await service.image(key, scale: .large)
            guard let self else { return }
            self.headerArtInFlight.remove(key)
            if let data { self.player.setArtwork(data, for: key, scale: .large) }
        }
    }

    private func fetchThumbnails(_ keys: [ImageKey]) {
        var seen: Set<ImageKey> = []
        let missing = keys.filter {
            seen.insert($0).inserted && player.thumbnail(for: $0) == nil && !thumbnailsInFlight.contains($0)
        }
        guard !missing.isEmpty, let service else { return }
        thumbnailsInFlight.formUnion(missing)
        // One at a time: a fresh queue can name a hundred images.
        Task { [weak self] in
            for key in missing {
                let data = try? await service.image(key, scale: .small)
                guard let self else { return }
                self.thumbnailsInFlight.remove(key)
                if let data { self.player.setArtwork(data, for: key, scale: .small) }
            }
        }
    }

    // MARK: - Jumps

    /// Click on a list row. Ignored while another jump is pending.
    func jump(_ row: ListRow, in zone: Zone) {
        guard let target = row.jump, let service else { return }
        // Only rows of the queue on screen, and only while it's live: stale
        // ids could start the wrong track.
        guard zone.id == player.queueZone, player.queueLive else { return }
        guard player.beginJump(rowID: row.id) else { return }
        jumpGeneration += 1
        let generation = jumpGeneration
        let queueBefore = player.queue
        let album = player.album

        jumpTask = Task { [weak self] in
            do {
                switch target {
                case .queueItem(let id):
                    try await service.playFromQueue(queueItemId: id, in: zone.id)
                case .albumRequeue(let position):
                    guard let album, let head = queueBefore.first, let title = head.displayAlbum else {
                        throw JumpError.noAlbum
                    }
                    try await service.playAlbum(title: title, artist: head.displayArtist,
                                                imageKey: head.imageKey, zone: zone.id)
                    guard let self else { return }
                    let id = try await self.waitForRequeue(
                        of: album, position: position, zone: zone.id,
                        replacing: Set(queueBefore.compactMap(\.queueItemId))
                    )
                    try await service.playFromQueue(queueItemId: id, in: zone.id)
                }
                // `playFromQueue` returning means "sent, not rejected": Roon
                // 2.75 never replies to play_from_here, so the zone switching to
                // the clicked track is the only confirmation.
                guard let self else { return }
                let confirmed = await self.waitForNowPlaying(title: row.title, zone: zone.id)
                guard generation == self.jumpGeneration else { return }
                guard confirmed else { throw JumpError.notConfirmed }
                self.player.endJump(failed: false)
            } catch {
                guard let self, generation == self.jumpGeneration, !Task.isCancelled else { return }
                appLog.error("jump to \(row.id, privacy: .public) failed: \(String(describing: error), privacy: .public)")
                self.player.endJump(failed: true)
                try? await Task.sleep(for: self.timing.failedFlagDuration)
                // A newer jump owns the flag now.
                guard generation == self.jumpGeneration else { return }
                self.player.clearJumpFailed()
            }
        }
    }

    /// Abandons the jump in flight, if any, without reporting it as failed.
    private func cancelJump() {
        jumpGeneration += 1
        jumpTask?.cancel()
        jumpTask = nil
        player.cancelJump()
    }

    /// Waits for the queue to be the album from track 1 (new queue item ids,
    /// titles matching in order), and returns the queue item id at `position`.
    private func waitForRequeue(
        of album: AlbumTrackList, position: Int, zone: ZoneID, replacing oldIds: Set<Int>
    ) async throws -> Int {
        let deadline = ContinuousClock.now + timing.requeueTimeout
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if player.queueZone == zone,
               let id = Self.requeuedItemId(queue: player.queue, album: album, position: position, oldIds: oldIds) {
                return id
            }
            try await Task.sleep(for: timing.pollInterval)
        }
        throw JumpError.requeueTimedOut
    }

    static func requeuedItemId(queue: [QueueItem], album: AlbumTrackList, position: Int, oldIds: Set<Int>) -> Int? {
        guard !album.tracks.isEmpty, position >= 1, queue.count >= position,
              let headId = queue[0].queueItemId, !oldIds.contains(headId)
        else { return nil }
        for (item, track) in zip(queue, album.tracks) where normalize(item.displayTitle) != normalize(track.title) {
            return nil
        }
        return queue[position - 1].queueItemId
    }

    /// True as soon as the zone reports `title` playing; false after
    /// `confirmTimeout` (or on cancellation).
    private func waitForNowPlaying(title: String, zone: ZoneID) async -> Bool {
        let deadline = ContinuousClock.now + timing.confirmTimeout
        let wanted = Self.normalize(title)
        while ContinuousClock.now < deadline, !Task.isCancelled {
            if let np = player.allZones.first(where: { $0.id == zone })?.nowPlaying,
               Self.normalize(np.threeLine?.line1 ?? np.twoLine?.line1 ?? np.oneLine?.line1 ?? "") == wanted {
                return true
            }
            try? await Task.sleep(for: timing.pollInterval)
        }
        return false
    }

    private static func normalize(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
