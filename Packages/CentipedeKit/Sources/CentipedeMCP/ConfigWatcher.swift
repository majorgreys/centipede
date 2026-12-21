import Foundation
import CentipedeHub

/// Watches the config directory and reports when the set of configured
/// listening services (`listenbrainz.json`, `lastfm.json`) changes, so the
/// MCP can send `notifications/tools/list_changed`.
///
/// A directory vnode sees entries being created, deleted and renamed (an
/// atomic save is a rename), not edits inside an existing file; those are
/// caught anyway because `tools/list` and every tool call re-check the
/// configs. While the directory doesn't exist, its nearest existing ancestor
/// is watched until it appears.
final class ConfigWatcher: @unchecked Sendable {
    private let configDir: URL
    private let debounce: TimeInterval
    private let onChange: @Sendable ([ListenSource]) -> Void
    private let queue = DispatchQueue(label: "io.github.majorgreys.centipede-mcp.config-watcher")

    // Touched only on `queue`.
    private var source: DispatchSourceFileSystemObject?
    private var watchedPath: String?
    private var pending: DispatchWorkItem?
    private var last: [ListenSource] = []
    private var stopped = false

    init(configDir: URL, debounce: TimeInterval = 0.5, onChange: @escaping @Sendable ([ListenSource]) -> Void) {
        self.configDir = configDir.standardizedFileURL
        self.debounce = debounce
        self.onChange = onChange
    }

    func start() {
        queue.sync {
            last = configuredListenSources(in: configDir)
            watchNearest()
        }
    }

    func stop() {
        queue.sync {
            stopped = true
            pending?.cancel()
            source?.cancel()
            source = nil
        }
    }

    deinit {
        source?.cancel()
    }

    /// Points the vnode source at the config dir, or at its nearest existing
    /// ancestor while it is missing.
    private func watchNearest() {
        source?.cancel()
        source = nil
        var target = configDir
        while !FileManager.default.fileExists(atPath: target.path) {
            let parent = target.deletingLastPathComponent()
            guard parent.path != target.path else { return }
            target = parent
        }
        let fd = open(target.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .delete, .rename, .link], queue: queue)
        src.setEventHandler { [weak self] in self?.eventFired() }
        src.setCancelHandler { close(fd) }
        watchedPath = target.path
        source = src
        src.resume()
    }

    private func eventFired() {
        guard !stopped else { return }
        // Watching an ancestor, or the dir itself went away: re-aim first.
        if watchedPath != configDir.path || !FileManager.default.fileExists(atPath: configDir.path) {
            watchNearest()
        }
        pending?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.check() }
        pending = item
        queue.asyncAfter(deadline: .now() + debounce, execute: item)
    }

    private func check() {
        guard !stopped else { return }
        let now = configuredListenSources(in: configDir)
        guard now != last else { return }
        last = now
        onChange(now)
    }
}
