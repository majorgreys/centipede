import SwiftUI
import AppKit
import OSLog
import Combine
import CentipedeCore
import RoonKit
#if !CENTIPEDE_FIXTURES
import HQPlayerKit
import CentipedeHub
import CentipedeAsk
import WidgetKit
#endif

// Subsystem-scoped logger so `log show --predicate 'subsystem == "io.github.majorgreys.centipede"'`
// (and Console.app's filter) surface app-level events without OS noise.
let appLog = Logger(subsystem: CentipedeLog.subsystem, category: "app")

// MARK: - CentipedeApp

@main
struct CentipedeApp: App {
    /// Owns the model and the status item (see `AppDelegate`). The menubar
    /// item is AppKit (`StatusItemController`), not a `MenuBarExtra`, so the
    /// only SwiftUI scene is Settings.
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // RoonKit and HQPlayerKit log under their own subsystems unless told
        // otherwise; route them to ours before any of their objects exist.
        RoonKitLog.subsystem = CentipedeLog.subsystem
        #if !CENTIPEDE_FIXTURES
        HQPlayerKitLog.subsystem = CentipedeLog.subsystem
        #endif
    }

    var body: some Scene {
        Settings {
            SettingsRoot(model: appDelegate.model)
        }
    }
}

// MARK: - AppDelegate

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private var statusItem: StatusItemController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let statusItem = StatusItemController(
            player: model.player,
            content: AnyView(PopoverRoot(model: model))
        )
        self.statusItem = statusItem
        let ask = model.ask
        #if CENTIPEDE_FIXTURES
        // Fixture states keep the mode they set.
        statusItem.willShow = { _ in }
        statusItem.opensWithFieldFocus = Fixtures.launchOpensWithFieldFocus
        #else
        statusItem.willShow = { ask.popoverWillOpen(viaShortcut: $0) }
        #endif
        statusItem.onEscape = { ask.handleEscape() }
        statusItem.askCanSubmit = { ask.phase.canSubmit }
        model.askHotkey.onPress = { [weak statusItem] in
            statusItem?.toggleFromHotkey()
        }
        model.start()
        if openPopoverWhenReady {
            openPopoverWhenReady = false
            statusItem.showFromWidget()
        }
    }

    /// A widget click that launched the app arrives before the status item
    /// exists: open the popover once it does.
    private var openPopoverWhenReady = false

    /// `centipede://popover` (the Now Playing widget). Other links are ignored.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard urls.contains(where: WidgetURL.opensPopover) else { return }
        if let statusItem {
            statusItem.showFromWidget()
        } else {
            openPopoverWhenReady = true
        }
    }

    /// A menubar app: closing Settings (its only window) must not quit it.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

// MARK: - AppModel

/// The app's state and actions: the player, preferences, the embedded hub and
/// its binding, and Sparkle. One instance, owned by `AppDelegate`.
@MainActor
final class AppModel: ObservableObject {
    let coordinator = PlaybackCoordinator(player: Player())
    var player: Player { coordinator.player }
    let prefs = Preferences()
    #if CENTIPEDE_FIXTURES
    /// Fixture builds (the UI-test host also runs the unit tests and
    /// `make ui-shots`) never register a real global shortcut.
    let askHotkey = AskHotkeyController(registrar: NoHotkeyRegistrar())
    #else
    /// The global shortcut that opens Ask (Settings → Ask; off by default).
    let askHotkey = AskHotkeyController(registrar: CarbonHotkeyRegistrar())
    #endif
    #if CENTIPEDE_FIXTURES
    /// Fixture builds: no service, so no credential store and no network.
    let chatgpt = ChatGPTSettingsModel(service: nil)
    /// Fixture builds: no `AskService`; fixture states set the phase directly.
    let ask = AskModel(service: nil)
    #else
    /// The ChatGPT sign-in section of Settings.
    let chatgpt: ChatGPTSettingsModel
    /// Ask mode's state. Its service is attached in
    /// `startEmbeddedHub`, once the hub (and so the `AskService`) exists.
    let ask = AskModel(service: nil)
    /// One ChatGPT stack for Settings and asks (Decision 16).
    private let chatgptStack: ChatGPTStack
    /// Carries out asks. The hub holds it weakly; this keeps it alive.
    private var askService: AskService?
    #endif
    #if CENTIPEDE_FIXTURES
    // Fixture builds (CentipedeUITestHost) never create a hub, bind a port or
    // touch ~/.config/centipede. See Centipede/Fixtures/ and CLAUDE.md "UI screenshots".
    static let isFixtureBuild = true
    #else
    static let isFixtureBuild = false
    /// Sparkle, gated on the hub's raw reachability. Not in fixture builds:
    /// they never link Sparkle and make no network traffic.
    let updater = Updater(gate: UpdateGate())
    /// The embedded hub (the Mac's one Roon client) and its loopback HTTP
    /// server for the CLI and MCP. Set once at launch.
    private var embedded: EmbeddedHubHost?
    /// Tells the Now Playing widget what's playing. Not in fixture builds:
    /// they never write to ~/.config/centipede.
    private var widgetFeed: WidgetFeed?
    private var widgetObservers: [NSObjectProtocol] = []
    #endif
    /// Hub events → Player, controls → hub. nil in fixture builds (and if
    /// the hub couldn't be created).
    private var binding: HubBinding?
    private var started = false
    private var prefsObservation: AnyCancellable?
    #if !CENTIPEDE_FIXTURES
    private var chatgptObservation: AnyCancellable?
    #endif

    /// Builds nothing that reads a file or the network: the ChatGPT stack
    /// reads `chatgpt.json` only when Settings or an ask needs it.
    init() {
        #if !CENTIPEDE_FIXTURES
        let stack = ChatGPTStack()
        chatgptStack = stack
        chatgpt = ChatGPTSettingsModel(service: LiveChatGPTAccountService(
            auth: stack.auth, provider: stack.provider, signIn: stack.signIn))
        #endif
    }

    /// At launch: start the hub (or seed fixtures) and keep the queue
    /// subscription in step with the preferences that need it.
    func start() {
        guard !started else { return }
        started = true
        coordinator.queueEnabled = prefs.needsQueue
        player.menuBarTitle = prefs.menuBarTitleOptions
        // The shortcut is off while signed out.
        ask.onSignedInChange = { [weak self] _ in self?.applyAskHotkey() }
        applyAskHotkey()
        prefsObservation = prefs.objectWillChange.sink { [weak self] _ in
            // objectWillChange fires before the new value is stored.
            DispatchQueue.main.async {
                guard let self else { return }
                if self.coordinator.queueEnabled != self.prefs.needsQueue {
                    self.coordinator.queueEnabled = self.prefs.needsQueue
                }
                if self.player.menuBarTitle != self.prefs.menuBarTitleOptions {
                    self.player.menuBarTitle = self.prefs.menuBarTitleOptions
                }
                // A no-op unless either shortcut setting changed.
                self.applyAskHotkey()
            }
        }
        #if CENTIPEDE_FIXTURES
        // UI-test host: seed canned state, never connect to Roon.
        Fixtures.install(into: player, prefs: prefs, ask: ask)
        #else
        CLILinker.linkOnLaunch()
        startWidgetFeed()
        startEmbeddedHub()
        #endif
        trackAskEligibility()
    }

    #if !CENTIPEDE_FIXTURES
    /// Feeds the widget from the player; says "not running" at quit and
    /// refreshes at once after the Mac wakes.
    private func startWidgetFeed() {
        let player = self.player
        let feed = WidgetFeed(
            dir: CentipedePaths.widgetDir,
            artwork: { player.artworkCache[ImageKey(rawValue: $0)] },
            reload: { WidgetCenter.shared.reloadTimelines(ofKind: "NowPlaying") })
        widgetFeed = feed
        player.onStateChange = { [weak feed] in feed?.stateDidChange($0) }
        player.onLargeArtwork = { [weak feed] in feed?.artworkDidArrive(key: $0.rawValue) }
        feed.start()
        widgetObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak feed] _ in
            MainActor.assumeIsolated { feed?.appWillTerminate() }
        })
        widgetObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak feed] _ in
            MainActor.assumeIsolated { feed?.systemDidWake() }
        })
    }
    #endif

    /// The global shortcut: on when the setting is on and the user is signed in.
    private func applyAskHotkey() {
        askHotkey.apply(enabled: prefs.askHotkeyEnabled && ask.signedIn, key: prefs.askHotkey)
    }

    /// Ask mode needs a zone on screen: playing, idle, or reconnecting with
    /// a zone still shown (a reconnect blip keeps you in the middle of an ask).
    /// The observation re-runs on every zone update (seek ticks included,
    /// since the state carries the zone); that's harmless, as the answer
    /// rarely changes and `playerEligibilityChanged` is cheap.
    static func askEligible(_ state: Player.State, displayZone: () -> Zone?) -> Bool {
        switch state {
        case .playing, .idle: true
        case .reconnecting: displayZone() != nil
        default: false
        }
    }

    /// Leaves Ask mode when the player goes where Ask can't follow; again on
    /// each change.
    private func trackAskEligibility() {
        let eligible = withObservationTracking {
            Self.askEligible(player.state, displayZone: { player.displayZone })
        } onChange: { [weak self] in
            Task { @MainActor in self?.trackAskEligibility() }
        }
        ask.playerEligibilityChanged(eligible)
    }

    // MARK: Updates

    var canCheckForUpdates: Bool {
        #if CENTIPEDE_FIXTURES
        false
        #else
        updater.canCheck
        #endif
    }

    func checkForUpdates() {
        #if !CENTIPEDE_FIXTURES
        updater.checkForUpdates()
        #endif
    }

    // MARK: Embedded hub

    #if !CENTIPEDE_FIXTURES
    /// Creates the hub (this Mac's Roon extension), binds the popover to it,
    /// serves it to the CLI and MCP, and starts its connection loop: find
    /// the Core (configured `coreHost`, else SOOD), connect/pair while the
    /// reachability probe says it answers, go quiet while away. Never gives up.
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
        // Asks: one service, injected into the hub before it serves the CLI
        // (Decision 16: the same ChatGPT auth and provider as Settings).
        let service = AskService(hub: hub, configDir: CentipedePaths.configDir,
                                 auth: chatgptStack.auth, provider: chatgptStack.provider)
        askService = service
        ask.attach(LiveAskServing(hub: hub, service: service))
        ask.refreshSignedIn()
        // Sign-in and sign-out in Settings. The first value is a
        // placeholder, never read from disk.
        chatgptObservation = chatgpt.$state.dropFirst().sink { [weak self] state in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch state {
                case .signedIn: self.ask.signedIn = true
                case .signedOut: self.ask.signedIn = false
                default: break
                }
            }
        }
        host.stopAtQuit()
        embedded = host
        Task {
            await hub.setAskHandler(service)
            await host.serve()
            await hub.start(autoDiscover: true)
        }
    }
    #endif

    // MARK: Handlers

    func transport(_ action: TransportAction, zone: Zone) {
        #if CENTIPEDE_FIXTURES
        Fixtures.demo?.transport(action)
        #endif
        binding?.transport(action, zone: zone)
    }

    func setMute(_ muted: Bool, zone: Zone) {
        #if CENTIPEDE_FIXTURES
        Fixtures.demo?.setMute(muted)
        #endif
        binding?.setMute(muted, zone: zone)
    }

    func setVolume(_ value: Int, zone: Zone) {
        #if CENTIPEDE_FIXTURES
        Fixtures.demo?.setVolume(value)
        #endif
        binding?.setVolume(value, zone: zone)
    }

    func pickZone(_ zone: Zone) {
        binding?.pickZone(zone)
    }

    /// Click on a list row. The coordinator ignores it while a jump is pending.
    func jump(_ row: ListRow, zone: Zone) {
        #if CENTIPEDE_FIXTURES
        Fixtures.demo?.jump(row)
        #endif
        coordinator.jump(row, in: zone)
    }

    func selectDefaultZone(_ zoneId: String?) {
        guard !Self.isFixtureBuild else { return }
        binding?.selectDefaultZone(zoneId)
    }

    /// Cancel while waiting for pairing approval: stop pairing for real.
    func cancelPairing() {
        binding?.cancelPairing()
    }

    /// The saved Core address as Settings shows it; empty while the Core is
    /// found automatically. Fixture builds never read ~/.config/centipede.
    func savedCoreAddress() -> String {
        guard !Self.isFixtureBuild else { return "" }
        return CoreAddress.display(CentipedeConfig.load(from: CentipedePaths.configFile).coreHost)
    }

    /// Settings' Connect: nil when the address was taken, else what to tell
    /// the user.
    func connectToCore(_ address: String) -> String? {
        guard let core = CoreAddress.parse(address) else { return CoreAddress.hint }
        guard !Self.isFixtureBuild else { return nil }
        guard let binding else { return "Centipede couldn't start its connection to Roon. Quit and open it again." }
        binding.connect(to: core)
        return nil
    }

    func resetPairing() {
        // Never clear the real pairing token from a fixture build.
        guard !Self.isFixtureBuild else { return }
        binding?.resetPairing()
    }

    func openLogs() {
        let workspace = NSWorkspace.shared
        if let url = workspace.urlForApplication(withBundleIdentifier: "com.apple.Console") {
            workspace.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}

// MARK: - PopoverRoot / SettingsRoot

/// The popover's root: observes the preferences (and Sparkle's `canCheck`)
/// so `DropdownView` gets live values; `Player` is @Observable.
struct PopoverRoot: View {
    let model: AppModel
    @ObservedObject private var prefs: Preferences
    #if !CENTIPEDE_FIXTURES
    @ObservedObject private var updater: Updater
    #endif

    init(model: AppModel) {
        self.model = model
        _prefs = ObservedObject(wrappedValue: model.prefs)
        #if !CENTIPEDE_FIXTURES
        _updater = ObservedObject(wrappedValue: model.updater)
        #endif
    }

    var body: some View {
        DropdownView(
            player: model.player,
            prefs: prefs,
            onTransport: model.transport,
            onVolumeChange: { v, z in model.setVolume(v, zone: z) },
            onMuteToggle: { m, z in model.setMute(m, zone: z) },
            onPickZone: model.pickZone,
            onCancel: model.cancelPairing,
            onResetPairing: model.resetPairing,
            onJump: model.jump,
            canCheckForUpdates: model.canCheckForUpdates,
            onCheckForUpdates: model.checkForUpdates,
            ask: model.ask
        )
        // Each open: the root view is set afresh, so this runs every time.
        .onAppear { model.ask.popoverAppeared() }
        .onDisappear { model.ask.popoverDisappeared() }
    }
}

struct SettingsRoot: View {
    let model: AppModel

    var body: some View {
        SettingsView(
            prefs: model.prefs,
            chatgpt: model.chatgpt,
            askHotkey: model.askHotkey,
            availableZones: model.player.allZones,
            selectedZoneId: model.player.selectedZone?.rawValue,
            coreAddress: model.savedCoreAddress(),
            onConnectToCore: model.connectToCore,
            onSelectDefaultZone: model.selectDefaultZone,
            onResetPairing: model.resetPairing,
            onToggleLogin: { LoginItem.setEnabled($0) },
            onOpenLogs: model.openLogs
        )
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
            displayVersion: AppVersion.short,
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
    /// The Ask model; nil shows no pill and no Ask mode.
    var ask: AskModel? = nil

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

    /// The zone on screen when Ask can follow it: playing, idle, or
    /// reconnecting with a zone still shown (as `AppModel.askEligible`).
    private var askZone: Zone? {
        switch player.state {
        case .playing(let zone), .idle(let zone): zone
        case .reconnecting: player.displayZone
        default: nil
        }
    }

    /// The model, when Ask is on offer: signed in, with a zone on screen.
    private var availableAsk: AskModel? {
        guard let ask, ask.signedIn, askZone != nil else { return nil }
        return ask
    }

    /// Ask mode shows in place of the player.
    private var showsAskMode: Bool {
        ask?.inAskMode == true && askZone != nil
    }

    /// The footer's pill: lit in Ask mode, pulsing while an ask runs behind the player.
    private var askPill: AskPill? {
        guard let ask = availableAsk else { return nil }
        return AskPill(lit: ask.inAskMode, pulsing: AskPill.pulses(phase: ask.phase, inAskMode: ask.inAskMode),
                       action: ask.toggleAskMode)
    }

    /// The Ask screen for `zone` (asks go to the zone on screen).
    private func askModeView(_ ask: AskModel, zone: Zone) -> some View {
        AskModeView(
            strip: NowPlayingStrip(
                zone: zone,
                artwork: zone.nowPlaying?.imageKey.flatMap { player.artworkCache[$0] },
                onTogglePlay: { onTransport(.playPause, zone) }
            ),
            phase: ask.phase,
            draft: Binding(get: { ask.draft }, set: { ask.draft = $0 }),
            confirming: ask.confirming,
            focusPending: ask.focusPending,
            confirmNote: ask.confirmNote,
            planShownAt: ask.planShownAt,
            planArmed: ask.planArmed,
            onSubmit: { ask.submit(zone: zone.id.rawValue) },
            onConfirm: { ask.confirm($0) },
            onExample: { ask.submitExample($0, zone: zone.id.rawValue) },
            onReturn: { ask.confirmViaReturn() },
            onOpenSettings: openSettings,
            onStop: { ask.stop() },
            onFocusChange: { ask.fieldFocused = $0 },
            footer: PopoverFooter(zoneName: zone.displayName, onPrefs: openSettings)
        )
        // The focused field's editor takes Escape (`cancelOperation:`) before
        // the panel sees it; without focus, `StatusItemController.onEscape`
        // handles it.
        .onExitCommand { _ = ask.handleEscape() }
    }

    /// ⌘K and `/` open Ask mode with the field focused (signed in, a zone on
    /// screen). `/` is a bare key, so it is only a shortcut while the field
    /// doesn't have focus (then it is typed). Key equivalents, like Space and
    /// M in `ControlsRow`: they reach the popover whatever has focus in it.
    @ViewBuilder
    private var askKeys: some View {
        if let ask = availableAsk {
            ZStack {
                Button("") { ask.enterAskMode() }
                    .keyboardShortcut("k", modifiers: .command)
                Button("") { ask.enterAskMode() }
                    .keyboardShortcut(ask.fieldFocused ? nil : KeyboardShortcut("/", modifiers: []))
            }
            .buttonStyle(.plain)
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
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
        screen
            .environment(\.updateCheck, UpdateCheckAction(
                enabled: canCheckForUpdates,
                perform: onCheckForUpdates
            ))
            .environment(\.askPill, askPill)
            // Space, arrows and M go to the ask field while it has focus.
            .environment(\.popoverKeysEnabled, PopoverKeys.enabled(
                fieldFocused: ask?.fieldFocused ?? false, focusPending: ask?.focusPending ?? false))
            .background { askKeys }
    }

    /// Ask mode or the state's own screen, crossfading (not with Reduce Motion).
    private var screen: some View {
        ZStack {
            if showsAskMode, let ask, let zone = askZone {
                askModeView(ask, zone: zone)
                    .transition(.opacity)
            } else {
                content
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: showsAskMode)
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

        case .noZones:
            NoZonesView(onPrefs: openSettings)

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
