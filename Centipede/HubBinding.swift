import Foundation
import RoonKit
import CentipedeHub

/// Drives the popover from the embedded hub: hub events → `Player.State`,
/// hub zones → `PlaybackCoordinator`, and the popover's controls → the hub.
/// Compiled into fixture builds too (tests drive it with a fake hub), but
/// only the real app ever makes one.
///
/// The rules are the old in-app connection loop's (`CentipedeApp`
/// `forwardConnectionState`), now applied to the hub's `RoonState`:
/// - `.disconnected` never downgrades `.localNetworkBlocked` or `.failed`,
///   and falls back to `.searching` only while there are no zones (a short
///   blip keeps the now-playing card).
/// - `.reconnecting` shows the banner only over zones (the hub already
///   waited out its 2 s debounce).
/// - `.connected` clears `.localNetworkBlocked` / `.failed` and hands the hub
///   to the coordinator, which resubscribes its queue (sent on every
///   reconnect).
/// - While away (`.away` / `.localNetworkDenied`) zones and client states
///   are ignored; only the hub's `.searching` (back in reach) ends it.
@MainActor
final class HubBinding {
    private let hub: any EmbeddedHub
    private let player: Player
    private let coordinator: PlaybackCoordinator
    private let onReachability: (Reachability) -> Void
    private let onPathChange: () -> Void

    /// The hub's last connection state as applied here.
    private var roon: RoonState = .disconnected
    private var tasks: [Task<Void, Never>] = []
    /// Bumped per zones list received; a re-read older than the latest
    /// list is dropped.
    private var zonesGeneration: UInt64 = 0
    /// The one-shot re-read of the hub's zones on coming back in reach.
    private var zonesReread: Task<Void, Never>?

    /// Starts following the hub at once. `onReachability` gets every raw
    /// probe answer (before the hub's confirm delay) and `onPathChange` every
    /// network path change: Sparkle's update gate.
    init(
        hub: any EmbeddedHub,
        player: Player,
        coordinator: PlaybackCoordinator,
        onReachability: @escaping (Reachability) -> Void,
        onPathChange: @escaping () -> Void
    ) {
        self.hub = hub
        self.player = player
        self.coordinator = coordinator
        self.onReachability = onReachability
        self.onPathChange = onPathChange

        // Subscribe before reading the selection: nothing published in
        // between is lost (it is buffered and applied afterwards). The
        // connection state has its own stream (current state first), so a
        // burst of other events can't push a `.connected` out of a buffer.
        let events = hub.subscribe()
        let states = hub.roonStates()
        let zones = hub.subscribeZones()
        let reachability = hub.reachabilityUpdates()
        let paths = hub.pathChanges()

        tasks.append(Task { [weak self] in
            let initial = await hub.state()
            guard let self, !Task.isCancelled else { return }
            // The selection first, so the first zones never show the wrong
            // zone (or "zone unavailable").
            self.coordinator.selectZone(initial.selectedZoneId.map { ZoneID(rawValue: $0) })
            self.tasks.append(Task { [weak self] in
                for await r in states {
                    guard let self else { return }
                    self.apply(r)
                }
            })
            self.tasks.append(Task { [weak self] in
                for await e in events {
                    guard let self else { return }
                    self.handle(e)
                }
            })
            self.tasks.append(Task { [weak self] in
                for await zs in zones {
                    guard let self else { return }
                    self.zonesGeneration &+= 1
                    await self.handle(zones: zs)
                }
            })
        })
        tasks.append(Task { [weak self] in
            for await r in reachability {
                guard let self else { return }
                self.onReachability(r)
            }
        })
        tasks.append(Task { [weak self] in
            for await _ in paths {
                guard let self else { return }
                self.onPathChange()
            }
        })
    }

    /// Stops following the hub (tests; the app keeps its binding for life).
    func stop() {
        tasks.forEach { $0.cancel() }
        tasks.removeAll()
        zonesReread?.cancel()
        zonesReread = nil
    }

    // MARK: - Hub events

    private var isAway: Bool {
        switch roon {
        case .away, .localNetworkDenied: return true
        default: return false
        }
    }

    private func handle(_ event: HubEvent) {
        switch event {
        case .roon:
            // Taken from `roonStates()` instead.
            break
        case .hub(let s):
            // A selection made anywhere (Settings, `centipede zone select`,
            // MCP `select_zone`).
            let selected = s.selectedZoneId.map { ZoneID(rawValue: $0) }
            if selected != coordinator.selectedZone { coordinator.selectZone(selected) }
        case .zones, .nowPlaying, .queue:
            // The app takes RoonKit zones from `subscribeZones()` and its
            // queue from `HubPlayback.queue(for:)`.
            break
        }
    }

    private func apply(_ next: RoonState) {
        appLog.info("hub roon state: \(String(describing: next), privacy: .public)")
        let wasAway = isAway
        if wasAway {
            // Late client states from before the Core went out of reach
            // must not bring back a stale card or the searching spinner.
            switch next {
            case .searching, .away, .localNetworkDenied: break
            default: return
            }
        }
        roon = next
        if wasAway, !isAway { rereadZones() }
        switch next {
        case .searching:
            // Back in reach after away / Local Network denial, or the client
            // is discovering: same rule as a disconnect otherwise.
            switch player.state {
            case .away, .localNetworkBlocked: player.state = .searching
            default: fallBackToSearchingIfNoZones()
            }
        case .disconnected:
            fallBackToSearchingIfNoZones()
        case .awaitingPairing:
            player.state = .awaitingPairing
        case .reconnecting:
            guard !player.allZones.isEmpty else { return }
            player.state = .reconnecting
        case .connected:
            // A successful (re)connect after `.localNetworkBlocked` (the user
            // granted access) or `.failed` (a transient outage) must not keep
            // showing those screens while zones load.
            switch player.state {
            case .localNetworkBlocked, .failed: player.state = .searching
            default: break
            }
            // `.playing` / `.idle` take over once zones arrive. The old queue
            // stream died with the socket: resubscribe through the hub.
            coordinator.connected(service: hub)
        case .failed(let message):
            player.state = .failed(message)
        case .away:
            // Stop using the hub's Roon calls first: no queue subscription,
            // album lookup, image fetch or jump while out of reach.
            coordinator.disconnected()
            player.enterAway()
        case .localNetworkDenied:
            coordinator.disconnected()
            player.state = .localNetworkBlocked
        }
    }

    /// Don't blow away the now-playing card on a transient blip: only fall
    /// back to `.searching` with no zone data, and never over an actionable
    /// terminal state.
    private func fallBackToSearchingIfNoZones() {
        if case .localNetworkBlocked = player.state { return }
        if case .failed = player.state { return }
        if player.allZones.isEmpty { player.state = .searching }
    }

    /// Back in reach: zones the hub published just before its `.searching`
    /// reached us were dropped as "away". Its zones stream replays the latest
    /// list to a new subscriber; apply that once, unless a newer list has
    /// come in meanwhile.
    private func rereadZones() {
        zonesReread?.cancel()
        let zones = hub.subscribeZones()
        let generation = zonesGeneration
        zonesReread = Task { [weak self] in
            for await zs in zones {
                guard let self, !Task.isCancelled, generation == self.zonesGeneration else { return }
                await self.handle(zones: zs)
                return
            }
        }
    }

    private func handle(zones: [Zone]) async {
        guard !isAway else { return }
        if zones.isEmpty {
            // The hub drops its zones (away, Local Network denied, Reset
            // Pairing) in the same step as it changes state, but on another
            // stream. Only a connected hub's empty list is the Core's own.
            let state = await hub.state()
            guard case .connected = state.roon, !isAway else { return }
        }
        // Applies the zones, keeps the queue subscription on the shown zone
        // (restarting it when that zone changes) and fetches art.
        coordinator.zonesChanged(zones)
    }

    // MARK: - Controls

    func transport(_ action: TransportAction, zone: Zone) {
        let hub = self.hub
        Task {
            do {
                try await hub.control(action, in: zone.id)
            } catch {
                appLog.error("transport \(action.rawValue, privacy: .public) failed for zone \(zone.id.rawValue, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func setVolume(_ value: Int, zone: Zone) {
        guard let outputId = zone.outputs.first?.id else { return }
        let hub = self.hub
        Task {
            do {
                try await hub.setVolume(value, outputId: outputId)
            } catch {
                appLog.error("setVolume(\(value, privacy: .public)) failed for output \(outputId, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func setMute(_ muted: Bool, zone: Zone) {
        guard let outputId = zone.outputs.first?.id else { return }
        let hub = self.hub
        Task {
            do {
                try await hub.setMute(muted, outputId: outputId)
            } catch {
                appLog.error("setMute(\(muted, privacy: .public)) failed for output \(outputId, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Settings → Default Zone. The hub saves it and announces it to every
    /// client; its `hub` event reselects the coordinator.
    func selectDefaultZone(_ zoneId: String?) {
        let hub = self.hub
        Task {
            do {
                if let zoneId {
                    try await hub.selectZone(zoneId)
                } else {
                    try await hub.clearSelectedZone()
                }
            } catch {
                appLog.error("selectDefaultZone save failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// A zone picked on the "zone unavailable" panel. As before, this only
    /// re-applies the saved selection (which another client may have changed).
    func pickZone(_ zone: Zone) {
        let hub = self.hub
        Task { [weak self] in
            let state = await hub.state()
            self?.coordinator.selectZone(state.selectedZoneId.map { ZoneID(rawValue: $0) })
        }
    }

    /// Cancel while waiting for pairing approval: the hub stops pairing for
    /// real (no automatic retry until the Core goes away and comes back, or
    /// Reset Pairing). Its `.disconnected` drops the popover to `.searching`.
    func cancelPairing() {
        let hub = self.hub
        Task { await hub.cancelPairing() }
    }

    /// The Core address from Settings: the hub saves it as `coreHost` and
    /// connects to it straight away, dropping a session with another Core.
    func connect(to core: DiscoveredCore) {
        let hub = self.hub
        Task {
            do {
                try await hub.connect(to: core)
            } catch {
                appLog.error("connecting to \(core.host, privacy: .public):\(core.port) failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Forgets the pairing and starts over. Drops the hub from the
    /// coordinator at once (no queue, album lookup or jump keeps running on
    /// the old client) and shows `.searching`, as before.
    func resetPairing() {
        coordinator.disconnected()
        player.state = .searching
        let hub = self.hub
        Task { await hub.resetPairing() }
    }
}
