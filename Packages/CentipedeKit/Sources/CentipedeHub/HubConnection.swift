import Foundation
import os
import CentipedeCore
import RoonKit

private let log = Logger(subsystem: CentipedeLog.subsystem, category: "hub-connection")

/// What the menubar app uses of the hub in-process. `Hub` conforms; the
/// app's tests substitute a fake.
public protocol EmbeddedHub: HubPlayback, AnyObject, Sendable {
    /// Every hub event, multicast.
    func subscribe() -> AsyncStream<HubEvent>
    /// RoonKit zones; a new subscriber first gets the latest list.
    func subscribeZones() -> AsyncStream<[Zone]>
    /// The connection state: the current one first, then every change
    /// (`.connected` on every reconnect). Not crowded out by other events.
    func roonStates() -> AsyncStream<RoonState>
    func state() async -> HubState
    /// Raw probe answers, before the confirm delay (Sparkle's update gate).
    func reachabilityUpdates() -> AsyncStream<Reachability>
    /// One element per network path change.
    func pathChanges() -> AsyncStream<Void>
    /// Probes the Core now; `.unknown` while no Core is known.
    func checkNow() async -> Reachability
    func start(autoDiscover: Bool) async
    func stop() async
    func resetPairing() async
    func cancelPairing() async
    func discoverCores() async -> [DiscoveredCore]
    func connect(to core: DiscoveredCore) async throws
    func selectZone(_ zone: String) async throws
    /// Back to "no selected zone" (the first zone is the default).
    func clearSelectedZone() async throws
    func control(_ action: TransportAction, in zone: ZoneID) async throws
    func setVolume(_ value: Int, outputId: String) async throws
    func setMute(_ muted: Bool, outputId: String) async throws
}

/// The connection loop's state, owned by `Hub`.
struct HubConnection {
    /// Bumped by `start`, `stop`, `connect(to:)` and Reset Pairing. A loop,
    /// connect attempt or second look from an older generation stops at its
    /// next check (after every `await`), like the app's `client === c` guards.
    var generation: UInt64 = 0
    var started = false
    var autoDiscover = true
    /// Resolves the Core, then follows the reachability monitor.
    var loopTask: Task<Void, Never>?
    var monitor: ReachabilityMonitor?
    /// The loop's Core; `startConnect` connects to it.
    var core: DiscoveredCore?
    /// The connect/pair attempt in flight (or retrying).
    var connectTask: Task<Void, Never>?
    /// The user cancelled pairing: no automatic connect until the Core goes
    /// away and comes back, or Reset Pairing.
    var pairingCancelled = false
    /// The current client's last connection state was `.connected`.
    var clientConnected = false
    /// The monitor's latest acted-on answer; client events apply only while
    /// `.reachable` (once the loop has started).
    var reachability: Reachability = .unknown
    /// The debounced `.reconnecting` report.
    var pendingReconnecting: Task<Void, Never>?
    /// The awaited half of Reset Pairing (stop the old monitor, clear the
    /// token, disconnect the old client). `start` and `connect(to:)` wait for
    /// it so the new client never connects with the old token.
    var resetting: Task<Void, Never>?
}

// MARK: - Lifecycle

/// Today's app connection loop (`CentipedeApp.runConnectionLoop` and
/// friends), moved into the hub: find the Core (configured `coreHost`, else
/// SOOD), let a `ReachabilityMonitor` drive it (`.reachable` connects/pairs,
/// `.away` / `.localNetworkDenied` disconnects), never give up.
extension Hub {
    public nonisolated func reachabilityUpdates() -> AsyncStream<Reachability> { reachabilityBus.subscribe() }

    public nonisolated func pathChanges() -> AsyncStream<Void> { pathBus.subscribe() }

    public func checkNow() async -> Reachability {
        guard let m = conn.monitor else { return .unknown }
        return await m.checkNow()
    }

    /// Starts the connection loop (no-op if running). `autoDiscover: false`
    /// (onboarding) never runs SOOD on its own: with no `coreHost` the loop
    /// waits for `connect(to:)`.
    public func start(autoDiscover: Bool = true) async {
        await awaitReset()
        guard !conn.started else { return }
        conn.started = true
        conn.autoDiscover = autoDiscover
        setRoonState(.searching)
        beginLoop(core: nil)
    }

    /// Stops the loop and disconnects; zones are cleared and reachability
    /// goes back to `.unknown`.
    public func stop() async {
        guard conn.started else { return }
        conn.started = false
        let m = endLoop()
        conn.reachability = .unknown
        reachabilityBus.publish(.unknown)
        clearZones()
        await m?.stop()
        await roon.disconnect()
        guard !conn.started else { return }
        setRoonState(.disconnected)
    }

    /// SOOD, on request (onboarding).
    public func discoverCores() async -> [DiscoveredCore] {
        await roon.discover()
    }

    /// Saves `core` as `coreHost` and (re)starts the loop on it. A session
    /// with another Core (or any connected session) is dropped first. Waits
    /// for a Reset Pairing in progress.
    public func connect(to core: DiscoveredCore) async throws {
        do {
            try CentipedeConfig.update(at: configFile) { $0.coreHost = "\(core.host):\(core.port)" }
        } catch {
            throw HubError(.upstreamError, "couldn't save the Core: \(error.localizedDescription)")
        }
        await awaitReset()
        let switching = conn.clientConnected
            || conn.core.map { $0.host != core.host || $0.port != core.port } ?? false
        let oldMonitor = endLoop()
        let gen = conn.generation
        if switching {
            clearZones()
            await oldMonitor?.stop()
            let client = roon
            let rg = roonGeneration
            await client.disconnect()
            if rg == roonGeneration { conn.clientConnected = false }
            // A Reset, stop or another connect(to:) took over meanwhile; the
            // Core is saved, so a loop started by a Reset finds it.
            guard gen == conn.generation else { return }
        }
        conn.started = true
        setRoonState(.searching)
        beginLoop(core: core, alsoStopping: switching ? nil : oldMonitor)
    }

    /// Waits for every Reset Pairing in progress.
    private func awaitReset() async {
        while let r = conn.resetting {
            await r.value
            if conn.resetting == r { conn.resetting = nil }
        }
    }

    /// Cancel while waiting for pairing approval: stop pairing for real. No
    /// automatic retry until the Core goes away and comes back, or Reset
    /// Pairing.
    public func cancelPairing() async {
        conn.pairingCancelled = true
        conn.connectTask?.cancel()
        conn.connectTask = nil
        let client = roon
        await client.disconnect()
    }

    /// Forgets the pairing and starts over with a new client (and, if the
    /// loop was running, a new loop). Calls in flight on the old client fail
    /// as `roon_disconnected`.
    public func resetPairing() async {
        let oldMonitor = endLoop()
        let gen = conn.generation
        let old = roon
        clearZones()
        conn.clientConnected = false
        conn.reachability = .unknown
        reachabilityBus.publish(.unknown)
        // Replace the client before any await: from here on nothing (late
        // events, calls in flight, the old connect attempt) goes through it.
        roonGeneration &+= 1
        let fresh = makeRoon(extensionInfo, persistence, library)
        roon = fresh
        observe(fresh, generation: roonGeneration)
        setRoonState(.searching)

        // The awaited half runs as one task, chained after any earlier
        // reset, so `start` / `connect(to:)` can wait for the token to go.
        let prior = conn.resetting
        let persistence = self.persistence
        let tail = Task {
            await prior?.value
            // Ends the old loop's reachability stream.
            await oldMonitor?.stop()
            await persistence.clear()
            await old.disconnect()
        }
        conn.resetting = tail
        await tail.value
        if conn.resetting == tail { conn.resetting = nil }
        // A later Reset, stop or connect(to:) took over meanwhile.
        guard gen == conn.generation, conn.started else { return }
        beginLoop(core: nil)
    }

    // MARK: loop

    /// Ends the current loop: bumps the generation, cancels its tasks and
    /// hands back its monitor for the caller to stop.
    private func endLoop() -> ReachabilityMonitor? {
        conn.generation &+= 1
        conn.loopTask?.cancel()
        conn.loopTask = nil
        conn.connectTask?.cancel()
        conn.connectTask = nil
        cancelPendingReconnecting()
        conn.core = nil
        let m = conn.monitor
        conn.monitor = nil
        return m
    }

    /// `alsoStopping`: a monitor the caller already took from an
    /// `endLoop()` of its own, stopped along with the current one.
    private func beginLoop(core explicit: DiscoveredCore?, alsoStopping earlier: ReachabilityMonitor? = nil) {
        let oldMonitor = endLoop()
        let gen = conn.generation
        conn.reachability = .unknown
        conn.pairingCancelled = false
        reachabilityBus.publish(.unknown)
        conn.loopTask = Task { [weak self] in
            await earlier?.stop()
            await oldMonitor?.stop()
            await self?.runLoop(gen, explicit: explicit)
        }
    }

    private func runLoop(_ gen: UInt64, explicit: DiscoveredCore?) async {
        log.info("connection loop start; coreHost=\(CentipedeConfig.load(from: self.configFile).coreHost ?? "<nil>", privacy: .public)")
        let found: DiscoveredCore?
        if let explicit { found = explicit } else { found = await resolveCore(gen) }
        guard let core = found, gen == conn.generation else { return }
        conn.core = core

        let pathClock = PathChangeClock(now: timing.now)
        let configFile = self.configFile
        let pathBus = self.pathBus
        let m = ReachabilityMonitor(
            core: core,
            probe: probe,
            // Read per probe: connecting records the Core id in the same file.
            expectedCoreId: { CentipedeConfig.load(from: configFile).coreId },
            interval: timing.awayReprobe,
            pathChanges: pathClock.observing(pathChangeSource()) { pathBus.publish(()) }
        )
        conn.monitor = m
        let updates = await m.updates
        await m.start()
        // Reset/stop ran during the awaits above: its `stop()` may have come
        // before our `start()`, which would leave this monitor running.
        guard gen == conn.generation else {
            await m.stop()
            return
        }

        // Ends when the monitor is stopped (Reset Pairing, stop, connect(to:)).
        updatesLoop: for await r in updates {
            guard gen == conn.generation else { break }
            log.info("reachability: \(String(describing: r), privacy: .public)")
            reachabilityBus.publish(r)
            switch r {
            case .reachable:
                conn.reachability = r
                // An `.away` we didn't act on flipped back: the session never
                // dropped, so there is nothing to do.
                if conn.clientConnected { continue }
                // The Core came back (or this is the first probe): a
                // cancelled pairing may try again.
                conn.pairingCancelled = false
                switch roonState {
                case .away, .localNetworkDenied: setRoonState(.searching)
                default: break
                }
                startConnect(gen)
            case .away, .localNetworkDenied:
                if r == .away, AwayPolicy.confirmBeforeTeardown(
                    clientConnected: conn.clientConnected,
                    sinceLastPathChange: pathClock.sinceLast(),
                    window: timing.pathChangeWindow
                ) {
                    // A healthy session and no network change: maybe one slow
                    // probe. Look again before dropping the session.
                    log.notice("away while connected, no path change; re-checking in \(self.timing.confirm, privacy: .public)")
                    try? await Task.sleep(for: timing.confirm)
                    guard gen == conn.generation else { break updatesLoop }
                    let again = await m.checkNow()
                    guard gen == conn.generation else { break updatesLoop }
                    reachabilityBus.publish(again)
                    guard again == .away else {
                        // A `.reachable` / `.localNetworkDenied` update follows.
                        log.notice("re-check: \(String(describing: again), privacy: .public); keeping the session")
                        continue
                    }
                }
                conn.reachability = r
                conn.connectTask?.cancel()
                conn.connectTask = nil
                cancelPendingReconnecting()
                // Stop using the client first: no queue follow or stale zones
                // while the Core is out of reach.
                clearZones()
                setRoonState(r == .away ? .away : .localNetworkDenied)
                let client = roon
                let rg = roonGeneration
                await client.disconnect()
                // Don't wait for the client's own `.disconnected`: a
                // `.reachable` right behind this must reconnect.
                if rg == roonGeneration { conn.clientConnected = false }
            case .unknown:
                break
            }
        }
        if gen == conn.generation {
            conn.connectTask?.cancel()
            conn.connectTask = nil
        }
    }

    /// The configured Core, or (with no `coreHost`, when auto-discovering)
    /// the first one SOOD finds, saved as `coreHost`. Keeps discovering until
    /// one turns up. nil when superseded, or when not auto-discovering.
    private func resolveCore(_ gen: UInt64) async -> DiscoveredCore? {
        if let configured = CentipedeConfig.load(from: configFile).discoveredCore { return configured }
        guard conn.autoDiscover else { return nil }
        while gen == conn.generation {
            log.info("no coreHost configured; SOOD discovery")
            let client = roon
            let cores = await client.discover()
            guard gen == conn.generation else { return nil }
            if let first = cores.first {
                log.info("discovered \(first.host, privacy: .public):\(first.port)")
                do {
                    try CentipedeConfig.update(at: configFile) { $0.coreHost = "\(first.host):\(first.port)" }
                } catch {
                    log.error("saving discovered coreHost failed: \(error.localizedDescription, privacy: .public)")
                }
                return first
            }
            log.notice("no cores discovered; retrying in \(self.timing.discoveryRetry, privacy: .public)")
            try? await Task.sleep(for: timing.discoveryRetry)
        }
        return nil
    }

    /// Starts (or restarts) the connect/pair path for the loop's Core,
    /// unless the user cancelled pairing.
    func startConnect(_ gen: UInt64) {
        guard gen == conn.generation, !conn.pairingCancelled, let core = conn.core, let m = conn.monitor else { return }
        conn.connectTask?.cancel()
        let client = roon
        conn.connectTask = Task { [weak self] in
            await self?.connectLoop(client, to: core, monitor: m, gen)
        }
    }

    /// No timeout: `connect` may block until the user approves the
    /// extension in Roon. A failure is not reported as such: the probe
    /// decides what it means; while the Core still answers, retry after
    /// `connectRetry`.
    private func connectLoop(_ client: any RoonControlling, to core: DiscoveredCore, monitor m: ReachabilityMonitor, _ gen: UInt64) async {
        while !Task.isCancelled, gen == conn.generation, !conn.pairingCancelled {
            log.info("connecting to \(core.host, privacy: .public):\(core.port)")
            do {
                try await client.connect(core)
                return
            } catch {
                log.error("connect failed: \(String(describing: error), privacy: .public)")
            }
            guard !Task.isCancelled, gen == conn.generation, !conn.pairingCancelled else { return }
            guard await m.checkNow() == .reachable, !Task.isCancelled else { return }
            try? await Task.sleep(for: timing.connectRetry)
        }
    }

    // MARK: client events

    /// Client events drive the hub only for the current client and, once
    /// the loop has started, only while the Core is reachable: once away, a
    /// late `.disconnected` or zones snapshot must not bring back stale state.
    func clientEventsApply(_ rg: UInt64) -> Bool {
        rg == roonGeneration && (!conn.started || conn.reachability == .reachable)
    }

    func handle(connection s: RoonClient.ConnectionState, generation rg: UInt64) {
        guard rg == roonGeneration else { return }
        log.info("connectionState: \(String(describing: s), privacy: .public)")
        if case .connected = s { conn.clientConnected = true } else { conn.clientConnected = false }
        guard clientEventsApply(rg) else {
            cancelPendingReconnecting()
            return
        }
        switch s {
        case .disconnected, .discovering:
            // Don't downgrade an actionable failure on a transient blip.
            if case .failed = roonState { return }
            setRoonState(Self.roonState(for: s))
        case .awaitingPairing:
            setRoonState(.awaitingPairing)
        case .reconnecting:
            // Reported only if the reconnect takes a while; most complete in
            // well under a second. (The app showed it only with zones.)
            guard !zoneList.isEmpty else { return }
            conn.pendingReconnecting?.cancel()
            let delay = timing.reconnectingDebounce
            conn.pendingReconnecting = Task { [weak self] in
                try? await Task.sleep(for: delay)
                if Task.isCancelled { return }
                await self?.reconnectingDebounceElapsed(rg)
            }
        case .connected(let paired):
            cancelPendingReconnecting()
            recordCoreId(paired.coreId)
            // Sent on every `.connected`, even unchanged: the old queue
            // stream died with the socket, so every follower resubscribes.
            stopQueueFollow()
            roonState = .connected(coreName: paired.displayName)
            roonStateBus.publish(roonState)
            events.publish(.roon(roonState))
            followQueueOfDefaultZone()
            // Walks a never-walked or week-old cache; never a second walk.
            autoWalkCheck = Task { [weak self] in await self?.startAutoWalkIfNeeded() }
        case .failed(let message):
            cancelPendingReconnecting()
            setRoonState(.failed(message))
            // The client gave up reconnecting, yet the probe still says the
            // Core answers (say Roon Server restarted between probes): the
            // monitor won't emit again, so start over here.
            startConnect(conn.generation)
        }
    }

    private func reconnectingDebounceElapsed(_ rg: UInt64) {
        guard !Task.isCancelled else { return }
        conn.pendingReconnecting = nil
        guard clientEventsApply(rg) else { return }
        setRoonState(.reconnecting)
    }

    private func cancelPendingReconnecting() {
        conn.pendingReconnecting?.cancel()
        conn.pendingReconnecting = nil
    }

    /// Publishes a state change (no-op if unchanged; `.connected` is sent by
    /// `handle(connection:)` itself). Any change ends the queue follow; the
    /// next zones update after connecting starts a fresh one.
    func setRoonState(_ next: RoonState) {
        guard next != roonState else { return }
        stopQueueFollow()
        roonState = next
        roonStateBus.publish(next)
        events.publish(.roon(next))
        // Zones can land before the state change does; follow now rather
        // than waiting for the next zones update (a paused zone may not send one).
        followQueueOfDefaultZone()
    }

    /// Drops every zone (away, Reset Pairing): the app and event
    /// subscribers see an empty list.
    private func clearZones() {
        stopQueueFollow()
        zoneList = []
        lastNowPlaying = nil
        lastNowPlayingAt = nil
        zoneBus.publish([])
        if lastZoneInfos != [] {
            lastZoneInfos = []
            events.publish(.zones([]))
        }
    }

    /// Remembers the paired Core's id, so the probe can tell it from another
    /// Core at the same address (a foreign network reusing the subnet).
    private func recordCoreId(_ coreId: String) {
        guard CentipedeConfig.load(from: configFile).coreId != coreId else { return }
        do {
            try CentipedeConfig.update(at: configFile) { $0.coreId = coreId }
            log.info("recorded coreId \(coreId, privacy: .public)")
        } catch {
            log.error("saving coreId failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: fail fast

    /// Why Roon calls can't run now; nil while connected.
    func connectionError() -> HubError? {
        switch roonState {
        case .connected:
            return nil
        case .away:
            return HubError(.roonAway, "the Roon Core isn't reachable from this network")
        case .awaitingPairing:
            return HubError(.roonAwaitingPairing, "waiting for the extension to be enabled in Roon (Settings → Extensions)")
        case .localNetworkDenied:
            return HubError(.roonDisconnected, "Local Network access to the Roon Core is denied")
        case .failed(let message):
            return HubError(.roonDisconnected, "not connected to Roon: \(message)")
        case .searching, .reconnecting, .disconnected:
            return HubError(.roonDisconnected, "not connected to Roon")
        }
    }

    /// Runs a call on the current client: fails fast while not connected,
    /// and a call whose client was replaced meanwhile (Reset Pairing) fails
    /// as `roon_disconnected`. Other errors pass through unchanged.
    func roonCall<T>(_ op: () async throws -> T) async throws -> T {
        if let e = connectionError() { throw e }
        let rg = roonGeneration
        do {
            return try await op()
        } catch {
            if rg != roonGeneration { throw HubError(.roonDisconnected, "the Roon pairing was reset") }
            throw error
        }
    }
}
