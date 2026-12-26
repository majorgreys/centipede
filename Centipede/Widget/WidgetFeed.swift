import Foundation
import os
import CentipedeCore

private let widgetLog = Logger(subsystem: CentipedeLog.subsystem, category: "widget")

/// Tells the Now Playing widget what's playing: writes the snapshot and the
/// cover (see `WidgetFiles`) when they change, then reloads the widget.
///
/// Changes settle for `debounce` first, so a skip (a paused blip, then the
/// next track, then its cover) is one write. While running, a `heartbeat`
/// rewrites `updatedAt` without a reload, so a widget that finds it stale
/// knows the app stopped without saying so. Never logs track details.
@MainActor
final class WidgetFeed {
    private let dir: URL
    private let debounce: Duration
    private let heartbeat: Duration
    private let now: () -> Date
    private let artwork: (String) -> Data?
    private let reload: () -> Void

    private var latest: Player.State?
    private var lastWritten: NowPlayingSnapshot?
    /// The image key of the `cover.jpg` on disk; nil when there's none.
    private var coverOnDisk: String?
    /// The key the current track wants, while its art hasn't arrived.
    private var wantedCover: String?
    /// What the waiting debounce was started for.
    private var pending: NowPlayingSnapshot?
    private var debounceTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?

    init(dir: URL, debounce: Duration = .milliseconds(500), heartbeat: Duration = .seconds(300),
         now: @escaping () -> Date = Date.init,
         artwork: @escaping (String) -> Data?, reload: @escaping () -> Void) {
        self.dir = dir
        self.debounce = debounce
        self.heartbeat = heartbeat
        self.now = now
        self.artwork = artwork
        self.reload = reload
    }

    func stateDidChange(_ state: Player.State) {
        latest = state
        // Position ticks change the state but not the snapshot: they must
        // not push back a write that's already waiting.
        let derived = NowPlayingSnapshot.derive(from: state, previous: lastWritten, now: now())
        if debounceTask != nil, let derived, let pending, derived.sameContent(as: pending) { return }
        pending = derived
        debounceTask?.cancel()
        let delay = debounce
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.flush(reloading: true)
        }
    }

    /// Header art arrived; writes it if it is the current track's.
    func artworkDidArrive(key: String) {
        guard key == wantedCover, key != coverOnDisk, var s = lastWritten, writeCover(key: key) else { return }
        s.coverKey = key
        s.updatedAt = now()
        if write(s) { reload() }
    }

    func start() {
        guard heartbeatTask == nil else { return }
        let interval = heartbeat
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled else { return }
                self?.beat()
            }
        }
    }

    /// Synchronous: the process exits when this returns.
    func appWillTerminate() {
        heartbeatTask?.cancel()
        if debounceTask != nil {
            debounceTask?.cancel()
            flush(reloading: false)
        }
        guard var s = lastWritten else { return }
        s.status = .notRunning
        s.updatedAt = now()
        if write(s) { reload() }
    }

    /// The heartbeat paused while the Mac slept: refresh at once.
    func systemDidWake() {
        if beat() { reload() }
    }

    private func flush(reloading: Bool) {
        debounceTask = nil
        pending = nil
        guard let state = latest,
              var s = NowPlayingSnapshot.derive(from: state, previous: lastWritten, now: now())
        else { return }
        let wanted = s.coverKey
        if wanted != coverOnDisk {
            if let wanted {
                _ = writeCover(key: wanted)
            } else {
                do {
                    try WidgetFiles.writeCover(nil, in: dir)
                    coverOnDisk = nil
                } catch {
                    widgetLog.error("removing the widget cover failed: \(String(describing: error), privacy: .public)")
                }
            }
        }
        wantedCover = wanted
        // Never name a cover that isn't the one on disk.
        s.coverKey = (wanted != nil && wanted == coverOnDisk) ? wanted : nil
        if let last = lastWritten, s.sameContent(as: last) { return }
        if write(s), reloading { reload() }
    }

    /// Writes the downscaled art for `key`; false when it isn't available.
    private func writeCover(key: String) -> Bool {
        guard let data = artwork(key), let jpeg = WidgetCover.jpeg(from: data) else { return false }
        do {
            try WidgetFiles.writeCover(jpeg, in: dir)
            coverOnDisk = key
            return true
        } catch {
            widgetLog.error("writing the widget cover failed: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    @discardableResult
    private func beat() -> Bool {
        guard var s = lastWritten else { return false }
        s.updatedAt = now()
        return write(s)
    }

    private func write(_ s: NowPlayingSnapshot) -> Bool {
        do {
            try WidgetFiles.writeSnapshot(s, in: dir)
            lastWritten = s
            widgetLog.info("widget snapshot written: \(s.status.rawValue, privacy: .public)")
            return true
        } catch {
            widgetLog.error("writing the widget snapshot failed: \(String(describing: error), privacy: .public)")
            return false
        }
    }
}
