#if !CENTIPEDE_FIXTURES
// The fixture host (CentipedeUITestHost) never links Sparkle: it must make no
// network traffic, and UpdateGate (pure logic) is all its tests need.
import AppKit
import Combine
import Sparkle
import RoonKit

/// Sparkle, paused while the Roon Core isn't reachable. Every check asks
/// `UpdateGate` through `updater(_:mayPerform:)`, so the app makes no update
/// traffic while away from the Core's network.
///
/// The cadence is the app's, not Sparkle's: Sparkle's own scheduled checks
/// are always refused (its wall-clock timer can fire right after wake, before
/// any probe). Instead the app runs a background check, at most once per
/// `updateCheckInterval`, right after a fresh `.reachable` probe:
/// - on every reachability result fed in (`reachabilityChanged`), and
/// - from an hourly tick that, once a check is overdue, asks for a fresh
///   probe first.
/// Sleep and network-path changes reset the gate to `.unknown` and ask for a
/// fresh probe.
@MainActor
final class Updater: NSObject, SPUUpdaterDelegate, ObservableObject {
    /// "Check for Updates…" is enabled: the Core is reachable and Sparkle
    /// has no session in flight.
    @Published private(set) var canCheck = false

    private let gate: UpdateGate
    private var controller: SPUStandardUpdaterController!
    private var sparkleCanCheck = false
    /// A catch-up fell due while Sparkle had a session in flight.
    private var pendingCatchUp = false
    private var cancellable: AnyCancellable?
    private var observers: [NSObjectProtocol] = []
    private var tickTask: Task<Void, Never>?

    /// A fresh reachability probe (the embedded hub's `checkNow()`).
    private var probe: (() async -> Reachability)?
    /// Bumped by `invalidate()`: a probe answer from before it is stale.
    private var generation = 0

    /// When the gate last let a check through. Not Sparkle's
    /// `lastUpdateCheckDate`: Sparkle stamps that even when the delegate
    /// refuses a check, so a check refused while away would look like a
    /// fresh one and the catch-up would never fire.
    private static let lastAllowedCheckKey = "CentipedeLastAllowedUpdateCheck"
    private static let tickInterval: Duration = .seconds(3600)
    private let defaults: UserDefaults

    init(gate: UpdateGate, defaults: UserDefaults = .standard) {
        self.gate = gate
        self.defaults = defaults
        super.init()
        gate.lastCheck = defaults.object(forKey: Self.lastAllowedCheckKey) as? Date
        // Starts at once; the gate says `.unknown` (blocked) until the first
        // probe, and refuses Sparkle's own scheduled checks anyway.
        controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: self,
            userDriverDelegate: nil
        )
        cancellable = controller.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: RunLoop.main)
            .sink { [weak self] can in
                guard let self else { return }
                sparkleCanCheck = can
                refresh()
                if can, pendingCatchUp { catchUpIfDue() }
            }

        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.invalidate() }
        })
        observers.append(center.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // Wi-Fi is often still reconnecting at wake: an immediate probe
            // would read away and flash the icon gray at home. Invalidate
            // now; the path change (if any) probes at once, and this delayed
            // probe covers a wake with no path change.
            MainActor.assumeIsolated {
                guard let self else { return }
                self.invalidate()
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(10))
                    await self?.probeAndApply()
                }
            }
        })

        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.tickInterval)
                guard let self else { return }
                if gate.shouldCatchUp(now: Date(), interval: controller.updater.updateCheckInterval) {
                    await probeAndApply()
                }
            }
        }
    }

    /// User-initiated check. A no-op unless `canCheck`: while away the menu
    /// item is disabled anyway, and the gate would refuse in any case.
    func checkForUpdates() {
        guard canCheck else { return }
        controller.checkForUpdates(nil)
    }

    /// Where fresh probes come from (the hub answers `.unknown` while it has
    /// no Core to probe).
    func setProbe(_ probe: (() async -> Reachability)?) {
        self.probe = probe
    }

    /// A probe answered (the hub's raw `reachabilityUpdates()`, before its
    /// confirm delay, or our own fresh probe). `.reachable` may start an
    /// overdue background check.
    func reachabilityChanged(_ r: Reachability) {
        gate.reachability = r
        refresh()
        if r == .reachable { catchUpIfDue() }
    }

    /// The network path changed (the hub's `pathChanges()`): the last answer
    /// is stale until a new probe answers.
    func networkChanged() {
        invalidate()
        Task { await probeAndApply() }
    }

    // MARK: Internals

    private func invalidate() {
        generation += 1
        gate.invalidate()
        pendingCatchUp = false
        refresh()
    }

    private func probeAndApply() async {
        guard let probe else { return }
        let asked = generation
        let r = await probe()
        // A sleep or network change while probing made this answer stale.
        guard asked == generation else { return }
        reachabilityChanged(r)
    }

    private func catchUpIfDue() {
        let updater = controller.updater
        guard gate.mayCheck(), updater.automaticallyChecksForUpdates,
              gate.shouldCatchUp(now: Date(), interval: updater.updateCheckInterval)
        else { return }
        guard updater.canCheckForUpdates else {
            pendingCatchUp = true
            return
        }
        pendingCatchUp = false
        appLog.info("update check due; checking now the Core is reachable")
        gate.allowNextBackgroundCheck()
        updater.checkForUpdatesInBackground()
    }

    private func refresh() {
        canCheck = gate.mayCheck() && sparkleCanCheck
    }

    // MARK: SPUUpdaterDelegate

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        let kind: UpdateGate.CheckKind = updateCheck == .updates ? .user : .background
        guard gate.mayPerform(kind) else {
            appLog.info("update check refused (\(kind == .user ? "user" : "background", privacy: .public)); reachability \(String(describing: self.gate.reachability), privacy: .public)")
            // Installation-cancelled is the code Sparkle's UI driver aborts
            // on without showing an error, so a refused check stays silent.
            throw NSError(
                domain: SUSparkleErrorDomain,
                code: Int(SUError.installationCanceledError.rawValue),
                userInfo: [NSLocalizedDescriptionKey: "Update checks are paused until the Roon Core answers."]
            )
        }
        let now = Date()
        gate.lastCheck = now
        defaults.set(now, forKey: Self.lastAllowedCheckKey)
    }
}
#endif
