import SwiftUI
import AppKit
import OSLog
import CentipedeCore
import RoonKit
#if !CENTIPEDE_FIXTURES
import HQPlayerKit
import CentipedeHub
#endif

// Subsystem-scoped logger so `log show --predicate 'subsystem == "io.github.majorgreys.centipede"'`
// (and Console.app's filter) surface app-level events without OS noise.
let appLog = Logger(subsystem: CentipedeLog.subsystem, category: "app")

// MARK: - CentipedeApp

@main
struct CentipedeApp: App {
    // Owns the Player; @State keeps the one instance across App re-evaluations.
    @State private var coordinator = PlaybackCoordinator(player: Player())
    private var player: Player { coordinator.player }
    @StateObject private var prefs = Preferences()
    #if CENTIPEDE_FIXTURES
    // Fixture builds (CentipedeUITestHost) never create a hub, bind a port or
    // touch ~/.config/centipede. See Centipede/Fixtures/ and CLAUDE.md "UI screenshots".
    private static let isFixtureBuild = true
    #else
    private static let isFixtureBuild = false
    /// Sparkle, gated on the hub's raw reachability. Not in fixture builds:
    /// they never link Sparkle and make no network traffic.
    @StateObject private var updater = Updater(gate: UpdateGate())
    /// The embedded hub (the Mac's one Roon client) and its loopback HTTP
    /// server for the CLI and MCP. Set once at launch.
    @State private var embedded: EmbeddedHubHost?
    #endif
    /// Hub events → Player, controls → hub. nil in fixture builds (and if
    /// the hub couldn't be created).
    @State private var binding: HubBinding?
    // The popover's `.task` re-fires on every re-appear; this guard keeps the
    // hub start a one-shot.
    @State private var connectionStarted = false
    /// Bound to the MenuBarExtra so SwiftUI does not give the status item
    /// `NSStatusItem.Behavior.terminationOnRemoval`. Without the
    /// binding, a MenuBarAgent restart (macOS 27 hosts status items there)
    /// counts as the item being removed and AppKit quits the app. With it,
    /// removal just flips this to false; we put the item back.
    @State private var menuBarInserted = true

    /// Pause before re-inserting a removed status item, so a restarting
    /// MenuBarAgent has a moment to come back up.
    static let reinsertDelay: Duration = .seconds(1)

    init() {
        // RoonKit and HQPlayerKit log under their own subsystems unless told
        // otherwise; route them to ours before any of their objects exist.
        RoonKitLog.subsystem = CentipedeLog.subsystem
        #if !CENTIPEDE_FIXTURES
        HQPlayerKitLog.subsystem = CentipedeLog.subsystem
        #endif
    }

    var body: some Scene {
        MenuBarExtra(isInserted: $menuBarInserted) {
            DropdownView(
                player: player,
                prefs: prefs,
                onTransport: handleTransport,
                onVolumeChange: handleVolumeChange,
                onMuteToggle: handleMuteToggle,
                onPickZone: handlePickZone,
                onCancel: handleCancel,
                onResetPairing: handleResetPairing,
                onJump: handleJump,
                canCheckForUpdates: canCheckForUpdates,
                onCheckForUpdates: handleCheckForUpdates
            )
        } label: {
            MenuBarLabel(appearance: player.menuBarAppearance)
                .task {
                    // Attached to the always-rendered menubar Label so the
                    // hub starts at app launch, not on first popover open.
                    guard !connectionStarted else { return }
                    connectionStarted = true
                    coordinator.queueEnabled = prefs.needsQueue
                    #if CENTIPEDE_FIXTURES
                    // UI-test host: seed canned state, never connect to Roon.
                    Fixtures.install(into: player, prefs: prefs)
                    #else
                    CLILinker.linkOnLaunch()
                    startEmbeddedHub()
                    #endif
                }
                .onChange(of: prefs.needsQueue) { _, enabled in
                    coordinator.queueEnabled = enabled
                }
        }
        .menuBarExtraStyle(.window)
        .onChange(of: menuBarInserted) { _, inserted in
            guard !inserted else { return }
            appLog.notice("status item removed (menu bar host restart or Cmd-drag); re-inserting")
            Task { @MainActor in
                try? await Task.sleep(for: Self.reinsertDelay)
                // If the host is still down and the item is dropped again,
                // the flip back to false re-runs this handler: a retry loop.
                menuBarInserted = true
            }
        }

        Settings {
            SettingsView(
                prefs: prefs,
                availableZones: player.allZones,
                selectedZoneId: player.selectedZone?.rawValue,
                onSelectDefaultZone: handleSelectDefaultZone,
                onResetPairing: handleResetPairing,
                onToggleLogin: { LoginItem.setEnabled($0) },
                onOpenLogs: handleOpenLogs
            )
        }
    }

    // MARK: - Updates

    private var canCheckForUpdates: Bool {
        #if CENTIPEDE_FIXTURES
        false
        #else
        updater.canCheck
        #endif
    }

    private func handleCheckForUpdates() {
        #if !CENTIPEDE_FIXTURES
        updater.checkForUpdates()
        #endif
    }

    // MARK: - Embedded hub

    #if !CENTIPEDE_FIXTURES
    /// Creates the hub (this Mac's Roon extension), binds the popover to it,
    /// serves it to the CLI and MCP, and starts its connection loop: find
    /// the Core (configured `coreHost`, else SOOD), connect/pair while the
    /// reachability probe says it answers, go quiet while away. Never gives up.
    @MainActor
    private func startEmbeddedHub() {
        let host: EmbeddedHubHost
        do {
            host = try EmbeddedHubHost.make()
        } catch {
            appLog.error("embedded hub unavailable: \(String(describing: error), privacy: .public)")
            player.state = .failed("Couldn't set up Centipede in ~/.config/centipede: \(error.localizedDescription)")
            return
        }
        let hub = host.hub
        let updater = self.updater
        // Before `start()`: the binding must see the hub's first events.
        binding = HubBinding(
            hub: hub, player: player, coordinator: coordinator,
            // Raw probe answers, straight away (not the confirmed state the
            // popover waits for), so the gate never trails toward reachable.
            onReachability: { updater.reachabilityChanged($0) },
            // The gate drops to `.unknown` until a fresh probe answers.
            onPathChange: { updater.networkChanged() }
        )
        updater.setProbe { await hub.checkNow() }
        host.stopAtQuit()
        embedded = host
        Task {
            await host.serve()
            await hub.start(autoDiscover: true)
        }
    }
    #endif

    // MARK: - Handlers

    private func handleTransport(_ action: TransportAction, zone: Zone) {
        binding?.transport(action, zone: zone)
    }

    private func handleMuteToggle(_ muted: Bool, zone: Zone) {
        binding?.setMute(muted, zone: zone)
    }

    private func handleVolumeChange(_ value: Int, zone: Zone) {
        binding?.setVolume(value, zone: zone)
    }

    private func handlePickZone(_ zone: Zone) {
        binding?.pickZone(zone)
    }

    /// Click on a list row. The coordinator ignores it while a jump is pending.
    private func handleJump(_ row: ListRow, zone: Zone) {
        coordinator.jump(row, in: zone)
    }

    private func handleSelectDefaultZone(_ zoneId: String?) {
        guard !Self.isFixtureBuild else { return }
        binding?.selectDefaultZone(zoneId)
    }

    /// Cancel while waiting for pairing approval: stop pairing for real.
    private func handleCancel() {
        binding?.cancelPairing()
    }

    private func handleResetPairing() {
        // Never clear the real pairing token from a fixture build.
        guard !Self.isFixtureBuild else { return }
        binding?.resetPairing()
    }

    private func handleOpenLogs() {
        let workspace = NSWorkspace.shared
        if let url = workspace.urlForApplication(withBundleIdentifier: "com.apple.Console") {
            workspace.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}

#if !CENTIPEDE_FIXTURES
// MARK: - EmbeddedHubHost

/// Owns the embedded `Hub` and the `HubServer` that serves it on
/// 127.0.0.1 to the `centipede` CLI and `centipede-mcp` (address + token in
/// `~/.config/centipede/hub.json`). Real app only: fixture builds never make one.
@MainActor
final class EmbeddedHubHost {
    let hub: Hub
    let server: HubServer
    private let token: String
    private let preferredPort: Int
    private let configDir: URL
    private var terminateObserver: NSObjectProtocol?

    private init(hub: Hub, server: HubServer, token: String, preferredPort: Int, configDir: URL) {
        self.hub = hub
        self.server = server
        self.token = token
        self.preferredPort = preferredPort
        self.configDir = configDir
    }

    /// One Roon extension per Mac: `io.github.majorgreys.centipede.<installId>`,
    /// shown in Roon as `centipede (<Computer Name>)`. Throws only when
    /// `~/.config/centipede` can't hold the install id or the hub token.
    static func make() throws -> EmbeddedHubHost {
        let configDir = CentipedePaths.configDir
        let identity = try InstallIdentity.load(configDir: configDir)
        let displayName = InstallIdentity.displayName(computerName: InstallIdentity.computerName())
        let info = ExtensionInfo(
            displayName: displayName,
            displayVersion: "0.1.0",
            publisher: "Centipede",
            email: "centipede@users.noreply.github.com",
            website: "https://github.com/majorgreys/centipede",
            extensionId: identity.extensionId,
            requiredServices: [RoonService.transport, RoonService.image, RoonService.browse],
            providedServices: [RoonService.ping]
        )
        appLog.info("Roon extension \(identity.extensionId, privacy: .public) (\(displayName, privacy: .public))")
        // Same pairing-token file as before the hub; Roon pairs the new
        // extension id afresh (one approval in Settings → Extensions).
        let hub = Hub.live(configDir: configDir, extensionInfo: info, persistence: CentipedePaths.forApp())
        let (token, preferredPort) = try HubBootstrap.prepare(configDir: configDir)
        let server = HubServer(
            api: hub,
            subscribe: { hub.subscribe() },
            snapshot: { await hub.eventSnapshot() },
            token: token
        )
        return EmbeddedHubHost(hub: hub, server: server, token: token,
                               preferredPort: preferredPort, configDir: configDir)
    }

    /// At quit: take down `hub.json` (only if it is still ours), stop the
    /// server and stop the hub (disconnecting from Roon), so the CLI and MCP
    /// say "isn't running" at once instead of timing out.
    func stopAtQuit() {
        guard terminateObserver == nil else { return }
        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.shutdown() }
        }
    }

    private func shutdown() {
        do {
            try HubBootstrap.unpublish(token: token, configDir: configDir)
        } catch {
            appLog.error("removing hub.json at quit failed: \(String(describing: error), privacy: .public)")
        }
        server.stop()
        // The process exits when this returns: give the hub a moment to say
        // goodbye to Roon. It runs off the main actor, so waiting here can't
        // deadlock it; a hang only costs the timeout.
        let hub = self.hub
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await hub.stop()
            done.signal()
        }
        if done.wait(timeout: .now() + 1) == .timedOut {
            appLog.notice("hub stop at quit timed out")
        }
        appLog.info("hub stopped at quit")
    }

    /// Binds the server (the preferred port, else an ephemeral one) and
    /// publishes `hub.json`. A failure is logged, not fatal: the app works
    /// on, and the CLI/MCP report that Centipede isn't running.
    func serve() async {
        do {
            let port = try await server.start(preferredPort: preferredPort)
            try HubBootstrap.publish(port: port, token: token, configDir: configDir)
            appLog.info("hub serving on 127.0.0.1:\(port, privacy: .public)")
        } catch {
            appLog.error("hub server unavailable (the CLI and MCP won't reach the app): \(String(describing: error), privacy: .public)")
        }
    }
}
#endif

// MARK: - DropdownView

/// Routes the current Player.State to the appropriate child view.
struct DropdownView: View {
    let player: Player
    @ObservedObject var prefs: Preferences
    @Environment(\.openSettings) private var openSettingsAction

    var onTransport: (TransportAction, Zone) -> Void
    var onVolumeChange: (Int, Zone) -> Void
    var onMuteToggle: (Bool, Zone) -> Void
    var onPickZone: (Zone) -> Void
    var onCancel: () -> Void
    var onResetPairing: () -> Void
    var onJump: (ListRow, Zone) -> Void
    /// "Check for Updates…" (away popover and the gear menu). The app passes
    /// `Updater.canCheck`, false whenever the Core isn't reachable.
    var canCheckForUpdates: Bool = false
    var onCheckForUpdates: () -> Void = {}

    private func openSettings() {
        NSApp.activate(ignoringOtherApps: true)
        openSettingsAction()
    }

    /// The zone's volume, or nil when "Show volume slider" is off (which also
    /// turns off the M shortcut and scroll-wheel volume).
    private func volume(for zone: Zone) -> Zone.Volume? {
        prefs.showVolumeSlider ? zone.outputs.first?.volume : nil
    }

    /// "Track N of M": album mode only, with "Show Track N of M" on.
    private func caption(for list: PlaybackList) -> String? {
        guard prefs.showTrackPosition, case .album(_, let current, let total) = list else { return nil }
        return "Track \(current) of \(total)"
    }

    /// The list section, or nil when "Show track list or queue" is off.
    /// Rows take clicks only while connected and the queue is live (a stale
    /// queue's ids may no longer exist).
    private func trackList(for list: PlaybackList, zone: Zone, reconnecting: Bool) -> TrackListSection? {
        guard prefs.showTrackList else { return nil }
        return TrackListSection(
            list: list,
            isPlaying: zone.state == .playing,
            showLengths: prefs.showTrackLengths,
            detail: TrackListSection.detail(for: list, zone: zone),
            pendingRowID: player.pendingJumpRowID,
            jumpFailed: player.jumpFailed,
            interactive: !reconnecting && player.queueLive,
            awaitingData: !player.queueLoaded,
            thumbnail: { [player] key in player.thumbnail(for: key) },
            onJump: { row in onJump(row, zone) }
        )
    }

    @ViewBuilder
    private func nowPlayingView(zone: Zone, withBanner: Bool) -> some View {
        // Resolved once per render and shared by the caption and the list.
        let list = prefs.needsQueue ? player.playbackList(for: zone) : .none
        NowPlayingView(
            zone: zone,
            isPlaying: zone.state == .playing,
            artwork: zone.nowPlaying?.imageKey.flatMap { player.artworkCache[$0] },
            elapsedSec: zone.nowPlaying?.seekPosition ?? 0,
            totalSec: zone.nowPlaying?.length ?? 0,
            volume: volume(for: zone),
            withReconnectingBanner: withBanner,
            caption: caption(for: list),
            trackList: trackList(for: list, zone: zone, reconnecting: withBanner),
            onTogglePlay: { onTransport(.playPause, zone) },
            onPrevious: { onTransport(.previous, zone) },
            onNext: { onTransport(.next, zone) },
            onVolumeChange: { v in onVolumeChange(v, zone) },
            onMuteToggle: { m in onMuteToggle(m, zone) },
            onPrefs: openSettings
        )
    }

    var body: some View {
        content
            .environment(\.updateCheck, UpdateCheckAction(
                enabled: canCheckForUpdates,
                perform: onCheckForUpdates
            ))
    }

    @ViewBuilder
    private var content: some View {
        switch player.state {
        case .searching:
            SearchingView(onManualHost: openSettings)

        case .awaitingPairing:
            AwaitingPairingView(onCancel: onCancel)

        case .playing(let zone):
            nowPlayingView(zone: zone, withBanner: false)

        case .idle(let zone):
            IdleView(
                zone: zone,
                volume: volume(for: zone),
                onVolumeChange: { v in onVolumeChange(v, zone) },
                onMuteToggle: { m in onMuteToggle(m, zone) },
                onPrefs: openSettings
            )

        case .zoneUnavailable(let name, let avail):
            ZoneUnavailableView(
                zoneName: name,
                availableZones: avail,
                onPickZone: onPickZone,
                onPrefs: openSettings
            )

        case .reconnecting:
            if let zone = player.displayZone {
                nowPlayingView(zone: zone, withBanner: true)
            } else {
                SearchingView(onManualHost: openSettings)
            }

        case .failed(let reason):
            FailedView(reason: reason, onReset: onResetPairing, onPrefs: openSettings)

        case .localNetworkBlocked:
            LocalNetworkBlockedView(onPrefs: openSettings)

        case .away:
            AwayView(
                canCheckForUpdates: canCheckForUpdates,
                onCheckForUpdates: onCheckForUpdates,
                onPrefs: openSettings
            )
        }
    }
}
