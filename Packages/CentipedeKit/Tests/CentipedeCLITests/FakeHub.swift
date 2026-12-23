import Foundation
import os
@testable import CentipedeHub

/// A `HubAPI` that records every call (method + arguments) and answers with
/// fixed values (copy of CentipedeHubClientTests/FakeHub.swift plus `rebuildStatuses`), or throws `failure` when set. Also a tiny unbounded event
/// multicast standing in for `Hub.subscribe()`.
final class FakeHub: HubAPI, @unchecked Sendable {
    struct Call: Equatable { let method: HubAPIMethod; let args: String }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    private struct State {
        var calls: [Call] = []
        var failure: Error?
        var subscribers: [UInt64: AsyncStream<HubEvent>.Continuation] = [:]
        var nextId: UInt64 = 0
        var rebuildStatuses: [LibraryRebuildStatus] = []
    }

    var calls: [Call] { lock.withLock { $0.calls } }
    var subscriberCount: Int { lock.withLock { $0.subscribers.count } }
    /// Successive answers of `libraryRebuildStatus()`; the last repeats.
    func setRebuildStatuses(_ v: [LibraryRebuildStatus]) { lock.withLock { $0.rebuildStatuses = v } }
    func setFailure(_ e: Error?) { lock.withLock { $0.failure = e } }
    /// Sleeps this long inside `zones()` (slow-request test).
    var zonesDelay: Duration = .zero

    // MARK: events

    func subscribe() -> AsyncStream<HubEvent> {
        let (stream, cont) = AsyncStream<HubEvent>.makeStream(bufferingPolicy: .unbounded)
        let id = lock.withLock { s -> UInt64 in
            let id = s.nextId; s.nextId += 1; s.subscribers[id] = cont; return id
        }
        cont.onTermination = { [weak self] _ in self?.lock.withLock { _ = $0.subscribers.removeValue(forKey: id) } }
        return stream
    }

    func publish(_ e: HubEvent) {
        let subs = lock.withLock { Array($0.subscribers.values) }
        for c in subs { c.yield(e) }
    }

    // MARK: recording

    private func record(_ m: HubAPIMethod, _ args: String = "") throws {
        let failure = lock.withLock { s -> Error? in
            s.calls.append(Call(method: m, args: args))
            return s.failure
        }
        if let failure { throw failure }
    }

    static let health = HubHealth(hubVersion: "test", roon: .searching)
    static let zone = ZoneInfo(id: "z1", displayName: "Den", state: "playing", outputs: [OutputInfo(id: "o1", displayName: "Den")])
    static let item = BrowseItemInfo(title: "T")

    func health() async throws -> HubHealth { try record(.health); return Self.health }
    func zones() async throws -> [ZoneInfo] {
        try record(.zones)
        if zonesDelay > .zero { try await Task.sleep(for: zonesDelay) }
        return [Self.zone]
    }
    func nowPlaying(zone: String?) async throws -> NowPlaying {
        try record(.nowPlaying, "zone=\(zone ?? "nil")")
        return NowPlaying(zone: "Den", track: "t", artist: "a", album: "b", positionSec: 1, lengthSec: 2, state: "playing")
    }
    func queue(zone: String?, limit: Int) async throws -> QueueList {
        try record(.queue, "zone=\(zone ?? "nil") limit=\(limit)"); return QueueList(items: [])
    }
    func selectZone(_ zone: String) async throws { try record(.selectZone, "zone=\(zone)") }
    func group(outputs: [String]) async throws { try record(.group, "outputs=\(outputs)") }
    func ungroup(outputs: [String]) async throws { try record(.ungroup, "outputs=\(outputs)") }
    func transfer(from: String, to: String) async throws { try record(.transfer, "from=\(from) to=\(to)") }
    func transport(_ command: TransportCommand, zone: String?) async throws {
        try record(.transport, "command=\(command.rawValue) zone=\(zone ?? "nil")")
    }
    func seek(seconds: Int, zone: String?) async throws { try record(.seek, "seconds=\(seconds) zone=\(zone ?? "nil")") }
    func setVolume(_ change: VolumeChange, zone: String?, output: String?) async throws {
        try record(.setVolume, "change=\(change) zone=\(zone ?? "nil") output=\(output ?? "nil")")
    }
    func setMute(_ muted: Bool, zone: String?, output: String?) async throws {
        try record(.setMute, "muted=\(muted) zone=\(zone ?? "nil") output=\(output ?? "nil")")
    }
    func setRepeat(_ mode: RepeatMode, zone: String?) async throws { try record(.setRepeat, "mode=\(mode.rawValue)") }
    func setShuffle(_ on: Bool, zone: String?) async throws { try record(.setShuffle, "on=\(on)") }
    func setAutoRadio(_ on: Bool, zone: String?) async throws { try record(.setAutoRadio, "on=\(on)") }
    func playFromQueue(id: Int, zone: String?) async throws { try record(.playFromQueue, "id=\(id)") }
    func search(_ query: String, limit: Int) async throws -> SearchResult {
        try record(.search, "q=\(query) limit=\(limit)")
        return SearchResult(topLevel: [], artists: [], albums: [], tracks: [])
    }
    func browse(_ request: BrowseRequest) async throws -> BrowsePage {
        try record(.browse, "hierarchy=\(request.hierarchy)"); return BrowsePage(items: [Self.item], sessionKey: "s")
    }
    func play(_ request: PlayRequest) async throws -> PlayResult {
        let match = request.kind == nil && request.artist == nil ? "" : " kind=\(request.kind?.rawValue ?? "nil") artist=\(request.artist ?? "nil")"
        try record(.play, "query=\(request.query ?? "nil") action=\(request.action.rawValue)\(match)"); return PlayResult(action: "Play Now")
    }
    func playlists(limit: Int) async throws -> PlaylistsPage {
        try record(.playlists, "limit=\(limit)"); return PlaylistsPage(playlists: [], sessionKey: "s")
    }
    func image(key: String, width: Int?, height: Int?, format: ImageFormat) async throws -> Data {
        try record(.image, "key=\(key) w=\(width.map(String.init) ?? "nil") h=\(height.map(String.init) ?? "nil") format=\(format.rawValue)")
        return Data([0xFF, 0xD8, 0xFF])
    }
    func librarySearch(query: String, types: [String]?, limit: Int) async throws -> LibrarySearchResult {
        try record(.librarySearch, "q=\(query) types=\(types ?? []) limit=\(limit)")
        return LibrarySearchResult(artists: [], albums: [], tracks: [])
    }
    func libraryArtist(name: String) async throws -> LibraryArtistResult {
        try record(.libraryArtist, "name=\(name)"); return LibraryArtistResult(artist: nil, albums: [])
    }
    func libraryAlbum(title: String, artist: String?) async throws -> LibraryAlbumResult {
        try record(.libraryAlbum, "title=\(title)"); return LibraryAlbumResult(album: nil, tracks: [])
    }
    func libraryAlbumTracks(title: String, artist: String?, imageKey: String?) async throws -> AlbumTracksResult {
        try record(.libraryAlbumTracks, "title=\(title)"); return AlbumTracksResult(matched: false)
    }
    func libraryRandom(limit: Int) async throws -> LibraryTracks {
        try record(.libraryRandom, "limit=\(limit)"); return LibraryTracks(tracks: [])
    }
    func libraryStats() async throws -> LibraryStats {
        try record(.libraryStats); return LibraryStats(artistCount: 0, albumCount: 0, trackCount: 0, dbBytes: 0, lastWalkAtIso: nil)
    }
    func libraryRebuild() async throws -> LibraryRebuildStarted {
        try record(.libraryRebuild); return LibraryRebuildStarted(sessionId: "r1")
    }
    func libraryRebuildStatus() async throws -> LibraryRebuildStatus {
        try record(.libraryRebuildStatus)
        return lock.withLock { s in
            if s.rebuildStatuses.count > 1 { return s.rebuildStatuses.removeFirst() }
            return s.rebuildStatuses.first ?? LibraryRebuildStatus(status: .idle, artists: 0, albums: 0, tracks: 0)
        }
    }
    func historyRecent(window: String, zone: String?, limit: Int) async throws -> HistoryEvents {
        try record(.historyRecent, "window=\(window) limit=\(limit)"); return HistoryEvents(events: [])
    }
    func historyToday() async throws -> HistoryEvents { try record(.historyToday); return HistoryEvents(events: []) }
    func historyArtist(_ artist: String, limit: Int) async throws -> HistoryEvents {
        try record(.historyArtist, "artist=\(artist) limit=\(limit)"); return HistoryEvents(events: [])
    }
    func historyAlbum(_ album: String, limit: Int) async throws -> HistoryEvents {
        try record(.historyAlbum, "album=\(album) limit=\(limit)"); return HistoryEvents(events: [])
    }
    func historyLast(track: String?, album: String?) async throws -> HistoryLastResult {
        try record(.historyLast); return HistoryLastResult(event: nil)
    }
    func mood(name: String) async throws -> MoodText { try record(.mood, "name=\(name)"); return MoodText(prompt: "p") }
    func listensTop(type: ListensType, period: ListensPeriod, limit: Int, source: ListenSource?) async throws -> ListensTop {
        try record(.listensTop, "type=\(type.rawValue) period=\(period.rawValue) limit=\(limit) source=\(source?.rawValue ?? "nil")")
        return ListensTop(source: source ?? .listenbrainz, type: type, period: period, items: .artists([]))
    }
    func listensRecent(limit: Int, source: ListenSource?) async throws -> ListensRecent {
        try record(.listensRecent, "limit=\(limit) source=\(source?.rawValue ?? "nil")")
        return ListensRecent(source: source ?? .listenbrainz, items: [])
    }
    func listensLoved(limit: Int, source: ListenSource?) async throws -> ListensLoved {
        try record(.listensLoved, "limit=\(limit) source=\(source?.rawValue ?? "nil")")
        return ListensLoved(source: source ?? .listenbrainz, items: [])
    }
    func listensNow(source: ListenSource?) async throws -> ListensNow {
        try record(.listensNow, "source=\(source?.rawValue ?? "nil")")
        return ListensNow(source: source ?? .listenbrainz, item: nil)
    }
    func hqStatus() async throws -> HQStatusInfo { try record(.hqStatus); return HQStatusInfo(attributes: [:]) }
    func hqInfo() async throws -> HQInfoResult {
        try record(.hqInfo); return HQInfoResult(engine: "e", name: "n", platform: "p", product: "pr", version: "v")
    }
    func hqProfiles() async throws -> HQProfiles { try record(.hqProfiles); return HQProfiles(profiles: []) }
    func hqList(_ kind: HQListKind) async throws -> HQListResult { try record(.hqList, "kind=\(kind.rawValue)"); return HQListResult() }
    func hqApplyProfile(_ name: String) async throws { try record(.hqApplyProfile, "name=\(name)") }
    func hqSet(_ request: HQSetRequest) async throws { try record(.hqSet, "\(request)") }
    func hqTransport(_ command: HQTransportCommand) async throws { try record(.hqTransport, "command=\(command.rawValue)") }
    func hqSeek(_ seconds: Int) async throws { try record(.hqSeek, "seconds=\(seconds)") }

    /// What `ask` / `askConfirm` answer; the last request is recorded in the call args.
    var askResult = AskResult(status: .done, message: "ok")
    /// What `askConfirm` answers instead of `askResult`, when set.
    var confirmResult: AskResult?
    /// What `askConfirm` throws, when set (e.g. `HubError.planGone`).
    var confirmFailure: HubError?
    func ask(_ request: AskRequest) async throws -> AskResult {
        try record(.ask, "text=\(request.text) zone=\(request.zone ?? "nil")")
        return askResult
    }
    func askConfirm(_ request: AskConfirmRequest) async throws -> AskResult {
        try record(.askConfirm, "id=\(request.id) choice=\(request.choice.rawValue)")
        if let confirmFailure { throw confirmFailure }
        return confirmResult ?? askResult
    }
}
