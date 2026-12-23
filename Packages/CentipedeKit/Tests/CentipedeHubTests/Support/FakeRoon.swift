import Foundation
import os
import XCTest
import RoonKit
@testable import CentipedeHub

/// Scripted stand-in for `RoonClient`. Tests drive its connection state and
/// zones streams by hand and read back the calls the hub made.
actor FakeRoon: RoonControlling {
    nonisolated let connectionState: AsyncStream<RoonClient.ConnectionState>
    nonisolated let zones: AsyncStream<[Zone]>
    private nonisolated let stateCont: AsyncStream<RoonClient.ConnectionState>.Continuation
    private nonisolated let zonesCont: AsyncStream<[Zone]>.Continuation

    private(set) var calls: [String] = []
    private(set) var imageCalls: [(key: String, scale: ImageScale)] = []
    var queueItems: [QueueItem] = []
    var imageData = Data()
    /// Queue subscribes that throw before this many succeed.
    var queueFailures = 0
    // Browse scripting.
    var searchResults = SearchResults()
    /// Browse results by item key ("" is the top of a hierarchy).
    var browsePages: [String: BrowseService.LibraryBrowseResult] = [:]
    var playResult = BrowsePlayResult(matchedItem: nil, action: .playNow, alternates: [])
    var browseError: Error?
    // Library walk scripting.
    /// `walkLibrary` finishes (sink calls, then `setWalkCompleted`) unless
    /// `walkError` is set (it throws before touching the sink) or `holdWalk`
    /// is (it waits until released or its task is cancelled, then throws
    /// `CancellationError`).
    private(set) var walkCount = 0
    var holdWalk = false
    var walkError: Error?
    /// Drills the finished walk reports as failed (it still completes).
    var walkFailures = 0
    var albumTrackList: AlbumTrackList?
    // Connection scripting.
    var discoverResult: [DiscoveredCore] = []
    /// Connects that throw before one succeeds.
    var connectFailures = 0
    /// While true, `connect` waits (until released or its task is cancelled).
    var holdConnect = false
    /// While true, `control` waits; then throws `controlError` if set.
    var holdControl = false
    var controlError: Error?

    init() {
        (connectionState, stateCont) = AsyncStream.makeStream()
        (zones, zonesCont) = AsyncStream.makeStream()
    }

    // MARK: scripting

    nonisolated func setConnected(core: PairedCore = PairedCore(coreId: "core-1", displayName: "Test Core")) {
        stateCont.yield(.connected(core))
    }

    nonisolated func setState(_ state: RoonClient.ConnectionState) {
        stateCont.yield(state)
    }

    nonisolated func sendZones(_ zs: [Zone]) {
        zonesCont.yield(zs)
    }

    func setQueue(_ items: [QueueItem]) { queueItems = items }
    func setImage(_ data: Data) { imageData = data }
    func setQueueFailures(_ n: Int) { queueFailures = n }
    func setSearchResults(_ r: SearchResults) { searchResults = r }
    func setBrowsePage(_ key: String, _ page: BrowseService.LibraryBrowseResult) { browsePages[key] = page }
    func setPlayResult(_ r: BrowsePlayResult) { playResult = r }
    func setBrowseError(_ e: Error?) { browseError = e }

    private func record(_ s: String) { calls.append(s) }

    // MARK: RoonControlling

    func discover() async -> [DiscoveredCore] { record("discover"); return discoverResult }
    func connect(_ core: DiscoveredCore) async throws {
        record("connect \(core.host):\(core.port)")
        while holdConnect { try await Task.sleep(for: .milliseconds(5)) }
        if connectFailures > 0 {
            connectFailures -= 1
            throw URLError(.cannotConnectToHost)
        }
    }
    func disconnect() async { record("disconnect") }

    func control(_ action: TransportAction, in zone: ZoneID) async throws {
        record("control \(action.rawValue) \(zone.rawValue)")
        while holdControl { try await Task.sleep(for: .milliseconds(5)) }
        if let controlError { throw controlError }
    }
    func setVolume(_ value: Int, outputId: String) async throws { record("setVolume \(value) \(outputId)") }
    func adjustVolume(_ delta: Int, outputId: String) async throws { record("adjustVolume \(delta) \(outputId)") }
    func setMute(_ muted: Bool, outputId: String) async throws { record("setMute \(muted) \(outputId)") }
    func changeSettings(in zone: ZoneID, shuffle: Bool?, loop: String?, autoRadio: Bool?) async throws {
        record("changeSettings \(zone.rawValue) shuffle=\(shuffle.map(String.init) ?? "-") loop=\(loop ?? "-") autoRadio=\(autoRadio.map(String.init) ?? "-")")
    }
    func seek(toSeconds seconds: Int, in zone: ZoneID) async throws { record("seek \(seconds) \(zone.rawValue)") }

    func queue(for zone: ZoneID, maxItemCount: Int) async throws -> AsyncThrowingStream<[QueueItem], Error> {
        record("subscribeQueue \(zone.rawValue) \(maxItemCount)")
        if queueFailures > 0 {
            queueFailures -= 1
            throw URLError(.networkConnectionLost)
        }
        let items = queueItems
        return AsyncThrowingStream { c in c.yield(items) }
    }
    func getQueue(for zone: ZoneID, maxItemCount: Int) async throws -> [QueueItem] {
        record("getQueue \(zone.rawValue) \(maxItemCount)")
        return Array(queueItems.prefix(maxItemCount))
    }
    func groupOutputs(_ outputIds: [String]) async throws { record("group \(outputIds.joined(separator: ","))") }
    func ungroupOutputs(_ outputIds: [String]) async throws { record("ungroup \(outputIds.joined(separator: ","))") }
    func transferZone(from source: ZoneID, to destination: ZoneID) async throws {
        record("transfer \(source.rawValue) \(destination.rawValue)")
    }
    func playFromQueue(queueItemId: Int, in zone: ZoneID) async throws {
        record("playFromQueue \(queueItemId) \(zone.rawValue)")
    }
    func image(_ key: ImageKey, scale: ImageScale) async throws -> Data {
        record("image \(key.rawValue) \(scale.rawValue)")
        imageCalls.append((key.rawValue, scale))
        return imageData
    }

    func searchAndPlay(query: String, zone: ZoneID, action: BrowseAction, match: PlayMatch?) async throws -> BrowsePlayResult {
        // No suffix without a match, so the older expectations still read.
        let m = match.map { " match=\($0.kind.rawValue)/\($0.artist ?? "-")" } ?? ""
        record("searchAndPlay \(query) \(zone.rawValue) \(action.displayName)\(m)")
        if let browseError { throw browseError }
        return playResult
    }
    func search(query: String, limitPerCategory: Int) async throws -> SearchResults {
        record("search \(query) \(limitPerCategory)")
        if let browseError { throw browseError }
        return searchResults
    }
    func browseLibrary(hierarchy: String, itemKey: String?, sessionKey: String?, limit: Int) async throws -> BrowseService.LibraryBrowseResult {
        record("browseLibrary \(hierarchy) item=\(itemKey ?? "-") session=\(sessionKey ?? "-") limit=\(limit)")
        if let browseError { throw browseError }
        guard let page = browsePages[itemKey ?? ""] else { throw BrowseError.noResults }
        return page
    }
    func playByItemKey(itemKey: String, sessionKey: String, hierarchy: String, zone: ZoneID, action: BrowseAction) async throws -> BrowsePlayResult {
        record("playByItemKey \(itemKey) \(sessionKey) \(hierarchy) \(zone.rawValue) \(action.displayName)")
        if let browseError { throw browseError }
        return playResult
    }
    func albumTracks(title: String, artist: String?, imageKey: ImageKey?) async throws -> AlbumTrackList? { albumTrackList }
    func playAlbum(title: String, artist: String?, imageKey: ImageKey?, zone: ZoneID) async throws {
        record("playAlbum \(title) \(zone.rawValue)")
    }
    func walkLibrary(into sink: any LibraryWalkSink, progress: @escaping @Sendable (LibraryWalkProgress) -> Void) async throws {
        // Counted, not recorded in `calls`: the hub walks by itself on
        // connect, and other suites compare `calls` exactly.
        walkCount += 1
        while holdWalk { try await Task.sleep(for: .milliseconds(5)) }
        if let walkError { throw walkError }
        try await sink.upsertWalkArtist(name: "Boards of Canada", imageKey: nil)
        try await sink.upsertWalkAlbum(title: "Music Has the Right to Children", artistName: "Boards of Canada", year: 1998, imageKey: "img1")
        try await sink.upsertWalkTrack(title: "Roygbiv", albumTitle: "Music Has the Right to Children", artistName: "Boards of Canada", lengthSec: 151, imageKey: nil)
        progress(LibraryWalkProgress(artistsUpserted: 1, albumsUpserted: 1, tracksUpserted: 1, failures: walkFailures, currentlyAt: "done", isComplete: true))
        try await sink.setWalkCompleted(at: Date())
    }
    func setHoldWalk(_ b: Bool) { holdWalk = b }
    func setWalkError(_ e: Error?) { walkError = e }
    func setWalkFailures(_ n: Int) { walkFailures = n }
    func setAlbumTrackList(_ l: AlbumTrackList?) { albumTrackList = l }
    func setDiscoverResult(_ cores: [DiscoveredCore]) { discoverResult = cores }
    func setConnectFailures(_ n: Int) { connectFailures = n }
    func setHoldConnect(_ b: Bool) { holdConnect = b }
    func setHoldControl(_ b: Bool) { holdControl = b }
    func setControlError(_ e: Error?) { controlError = e }
    var connectCount: Int { calls.filter { $0.hasPrefix("connect ") }.count }
}

actor MemoryPairing: PairingPersistence {
    var coreId: String?
    /// While true, `clear` waits (a slow token store).
    var holdClear = false
    func loadCoreId() async -> String? { coreId }
    func storeCoreId(_ id: String) async { coreId = id }
    func clear() async {
        while holdClear { try? await Task.sleep(for: .milliseconds(5)) }
        coreId = nil
    }
    func setHoldClear(_ b: Bool) { holdClear = b }
}

/// A probe that answers queued results first, then `fallback`.
actor ScriptedProbe: CoreProbing {
    private var queued: [ProbeResult] = []
    private var fallback: ProbeResult = .reachable(coreId: "core-1")
    private(set) var count = 0

    func probe(_ core: DiscoveredCore, expectedCoreId: String?) async -> ProbeResult {
        count += 1
        return queued.isEmpty ? fallback : queued.removeFirst()
    }

    func enqueue(_ results: ProbeResult...) { queued += results }
    func setFallback(_ r: ProbeResult) { fallback = r }
}

struct StubProbe: CoreProbing {
    func probe(_ core: DiscoveredCore, expectedCoreId: String?) async -> ProbeResult { .reachable(coreId: core.coreId) }
}

enum HubFixtures {
    static let info = ExtensionInfo(
        displayName: "centipede (test)", displayVersion: "0", publisher: "test",
        email: "test@example.invalid", website: nil, extensionId: "test.centipede.hub"
    )

    static func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hub-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func makeHub(_ fake: FakeRoon, configDir: URL, timing: Hub.Timing = .init(),
                        external: ExternalServices = .live) -> Hub {
        Hub(
            configDir: configDir,
            extensionInfo: info,
            persistence: MemoryPairing(),
            makeRoon: { _, _, _ in fake },
            probe: StubProbe(),
            pathChanges: { AsyncStream { _ in } },
            timing: timing,
            external: external
        )
    }

    /// A RoonKit `Zone` decoded from the wire shape (its nested types have no
    /// public memberwise inits).
    static func zone(
        id: String, name: String, state: String = "stopped",
        track: String? = nil, artist: String = "", album: String = "",
        imageKey: String? = nil, length: Int = 0, seek: Int = 0,
        outputs: [(id: String, name: String)] = []
    ) -> Zone {
        var obj: [String: Any] = [
            "zone_id": id, "display_name": name, "state": state,
            "is_seek_allowed": true, "is_pause_allowed": true, "is_play_allowed": true,
            "is_previous_allowed": true, "is_next_allowed": true,
            "outputs": outputs.map { o -> [String: Any] in
                ["output_id": o.id, "display_name": o.name,
                 "volume": ["value": 30, "min": 0, "max": 100, "is_muted": false]]
            },
        ]
        if let track {
            var np: [String: Any] = [
                "three_line": ["line1": track, "line2": artist, "line3": album],
                "length": length, "seek_position": seek,
            ]
            if let imageKey { np["image_key"] = imageKey }
            obj["now_playing"] = np
        }
        let data = try! JSONSerialization.data(withJSONObject: obj)
        return try! RoonJSON.decoder.decode(Zone.self, from: data)
    }

    /// A RoonKit `QueueItem` decoded from the wire shape (`ThreeLine` has no
    /// public init).
    static func queueItem(
        id: Int, length: Int? = nil, imageKey: String? = nil,
        track: String? = nil, artist: String? = nil, album: String? = nil
    ) -> QueueItem {
        var obj: [String: Any] = ["queue_item_id": id]
        if let length { obj["length"] = length }
        if let imageKey { obj["image_key"] = imageKey }
        if let track {
            var three: [String: Any] = ["line1": track]
            if let artist { three["line2"] = artist }
            if let album { three["line3"] = album }
            obj["three_line"] = three
        }
        let data = try! JSONSerialization.data(withJSONObject: obj)
        return try! RoonJSON.decoder.decode(QueueItem.self, from: data)
    }
}

/// Polls `condition` until true or `timeout` passes.
func eventually(
    timeout: Duration = .seconds(2),
    file: StaticString = #filePath, line: UInt = #line,
    _ condition: @Sendable () async -> Bool
) async {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while clock.now < deadline {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("condition not met within \(timeout)", file: file, line: line)
}

/// The first element of `stream` matching `predicate`, or nil after `timeout`.
func firstMatch<T: Sendable>(
    _ stream: AsyncStream<T>,
    timeout: Duration = .seconds(2),
    where predicate: @escaping @Sendable (T) -> Bool
) async -> T? {
    await withTaskGroup(of: T?.self) { group in
        group.addTask {
            for await value in stream where predicate(value) { return value }
            return nil
        }
        group.addTask {
            try? await Task.sleep(for: timeout)
            return nil
        }
        let result = await group.next() ?? nil
        group.cancelAll()
        return result
    }
}

/// A clock tests advance by hand (`Hub.Timing.now`).
final class ManualClock: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
    var now: ContinuousClock.Instant { state.withLock { $0 } }
    func advance(_ d: Duration) { state.withLock { $0 = $0 + d } }
}
