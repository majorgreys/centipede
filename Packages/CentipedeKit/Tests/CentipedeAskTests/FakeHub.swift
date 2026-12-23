import Foundation
import os
@testable import CentipedeHub

/// A `HubAPI` that records every call (method + arguments) and answers with
/// settable fixtures (copy of CentipedeMCPTests/FakeHub.swift, plus
/// `zonesResult`, `hqStatusResult`, search/browse/queue fixtures, a selected
/// zone that nil zone arguments resolve to, and per-call failures).
final class FakeHub: HubAPI, @unchecked Sendable {
    struct Call: Equatable { let method: HubAPIMethod; let args: String }

    static let office = ZoneInfo(
        id: "z1", displayName: "Office", state: "playing",
        outputs: [OutputInfo(id: "o1", displayName: "Office", volume: VolumeInfo(value: 40, min: 0, max: 100, isMuted: false))],
        nowPlaying: ZoneNowPlaying(track: "Naima", artist: "John Coltrane", album: "Giant Steps"))
    static let kitchen = ZoneInfo(
        id: "z2", displayName: "Kitchen", state: "stopped",
        outputs: [OutputInfo(id: "o2", displayName: "Kitchen", volume: VolumeInfo(value: 20, min: 0, max: 100, isMuted: false))])
    static let item = BrowseItemInfo(title: "T", subtitle: "S", imageKey: "ik", itemKey: "k1", hint: "list")

    private struct State {
        var calls: [Call] = []
        var failure: Error?
        var playFailure: [String: Error] = [:]
        var zonesResult: [ZoneInfo] = [FakeHub.office, FakeHub.kitchen]
        var hqStatusResult: Result<HQStatusInfo, Error> = .success(HQStatusInfo(attributes: [:], state: 0))
        var searchResult = SearchResult(topLevel: [FakeHub.item], artists: [FakeHub.item], albums: [], tracks: [])
        var browseResult = BrowsePage(items: [FakeHub.item], sessionKey: "s")
        var queueResult = QueueList(items: [
            QueueEntry(queueItemId: 1, track: "Naima", artist: "John Coltrane"),
            QueueEntry(queueItemId: 2, track: "Mr. P.C.", artist: "John Coltrane"),
        ])
        var selectedZone = "z1"
        var playHook: (@Sendable () async -> Void)?
        /// What a search-and-play by this query reports as matched.
        var playMatched: [String: BrowseItemInfo] = [:]
        var playRequests: [PlayRequest] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    var calls: [Call] { lock.withLock { $0.calls } }
    /// Every `play` request as sent, for the fields `calls` leaves out.
    var playRequests: [PlayRequest] { lock.withLock { $0.playRequests } }
    func calls(_ method: HubAPIMethod) -> [String] { calls.filter { $0.method == method }.map(\.args) }
    func setFailure(_ e: Error?) { lock.withLock { $0.failure = e } }
    /// `play` throws this for the given item key or query.
    func setPlayFailure(_ key: String, _ e: Error) { lock.withLock { $0.playFailure[key] = e } }

    /// `play` awaits this after recording the call.
    func setPlayMatch(_ query: String, _ item: BrowseItemInfo) { lock.withLock { $0.playMatched[query] = item } }
    func setPlayHook(_ hook: (@Sendable () async -> Void)?) { lock.withLock { $0.playHook = hook } }

    var zonesResult: [ZoneInfo] {
        get { lock.withLock { $0.zonesResult } }
        set { lock.withLock { $0.zonesResult = newValue } }
    }
    var hqStatusResult: Result<HQStatusInfo, Error> {
        get { lock.withLock { $0.hqStatusResult } }
        set { lock.withLock { $0.hqStatusResult = newValue } }
    }
    var searchResult: SearchResult {
        get { lock.withLock { $0.searchResult } }
        set { lock.withLock { $0.searchResult = newValue } }
    }
    var browseResult: BrowsePage {
        get { lock.withLock { $0.browseResult } }
        set { lock.withLock { $0.browseResult = newValue } }
    }
    var queueResult: QueueList {
        get { lock.withLock { $0.queueResult } }
        set { lock.withLock { $0.queueResult = newValue } }
    }
    var selectedZone: String {
        get { lock.withLock { $0.selectedZone } }
        set { lock.withLock { $0.selectedZone = newValue } }
    }

    /// Sets a zone's state (e.g. flips `z1` to stopped mid-ask).
    func setState(_ zone: String, _ state: String) {
        lock.withLock { s in
            s.zonesResult = s.zonesResult.map { z in
                z.id == zone ? ZoneInfo(id: z.id, displayName: z.displayName, state: state,
                                        outputs: z.outputs, nowPlaying: z.nowPlaying) : z
            }
        }
    }

    private func record(_ m: HubAPIMethod, _ args: String = "") throws {
        let failure = lock.withLock { s -> Error? in
            s.calls.append(Call(method: m, args: args))
            return s.failure
        }
        if let failure { throw failure }
    }

    private func z(_ zone: String?) -> String { zone ?? selectedZone }

    func health() async throws -> HubHealth { try record(.health); return HubHealth(hubVersion: "test", roon: .searching) }
    func zones() async throws -> [ZoneInfo] { try record(.zones); return zonesResult }
    func nowPlaying(zone: String?) async throws -> NowPlaying {
        try record(.nowPlaying, "zone=\(z(zone))")
        return NowPlaying(zone: "Office", track: "Naima", artist: "John Coltrane", album: "Giant Steps",
                          positionSec: 1, lengthSec: 2, state: "playing", imageKey: "img1")
    }
    func queue(zone: String?, limit: Int) async throws -> QueueList {
        try record(.queue, "zone=\(z(zone)) limit=\(limit)")
        return queueResult
    }
    func selectZone(_ zone: String) async throws { try record(.selectZone, "zone=\(zone)") }
    func group(outputs: [String]) async throws { try record(.group, "outputs=\(outputs)") }
    func ungroup(outputs: [String]) async throws { try record(.ungroup, "outputs=\(outputs)") }
    func transfer(from: String, to: String) async throws { try record(.transfer, "from=\(from) to=\(to)") }
    func transport(_ command: TransportCommand, zone: String?) async throws {
        try record(.transport, "command=\(command.rawValue) zone=\(z(zone))")
    }
    func seek(seconds: Int, zone: String?) async throws { try record(.seek, "seconds=\(seconds) zone=\(z(zone))") }
    func setVolume(_ change: VolumeChange, zone: String?, output: String?) async throws {
        try record(.setVolume, "change=\(change) zone=\(zone ?? "nil") output=\(output ?? "nil")")
    }
    func setMute(_ muted: Bool, zone: String?, output: String?) async throws {
        try record(.setMute, "muted=\(muted) zone=\(zone ?? "nil") output=\(output ?? "nil")")
    }
    func setRepeat(_ mode: RepeatMode, zone: String?) async throws { try record(.setRepeat, "mode=\(mode.rawValue) zone=\(z(zone))") }
    func setShuffle(_ on: Bool, zone: String?) async throws { try record(.setShuffle, "on=\(on) zone=\(z(zone))") }
    func setAutoRadio(_ on: Bool, zone: String?) async throws { try record(.setAutoRadio, "on=\(on) zone=\(z(zone))") }
    func playFromQueue(id: Int, zone: String?) async throws { try record(.playFromQueue, "id=\(id) zone=\(z(zone))") }
    func search(_ query: String, limit: Int) async throws -> SearchResult {
        try record(.search, "q=\(query) limit=\(limit)")
        return searchResult
    }
    func browse(_ request: BrowseRequest) async throws -> BrowsePage {
        try record(.browse, "hierarchy=\(request.hierarchy) item=\(request.itemKey ?? "nil")")
        return browseResult
    }
    func play(_ request: PlayRequest) async throws -> PlayResult {
        let what = request.itemKey.map { "item=\($0)" } ?? "query=\(request.query ?? "nil")"
        lock.withLock { $0.playRequests.append(request) }
        try record(.play, "\(what) action=\(request.action.rawValue) zone=\(z(request.zone))")
        if let hook = lock.withLock({ $0.playHook }) { await hook() }
        if let e = lock.withLock({ s in s.playFailure[request.itemKey ?? request.query ?? ""] }) { throw e }
        if request.query != nil {
            let matched = lock.withLock { $0.playMatched[request.query ?? ""] } ?? BrowseItemInfo(title: request.query ?? "")
            return PlayResult(action: "Play Now", search: .init(alternates: [], matched: matched))
        }
        return PlayResult(action: "Play Now")
    }
    func playlists(limit: Int) async throws -> PlaylistsPage {
        try record(.playlists, "limit=\(limit)"); return PlaylistsPage(playlists: [Self.item], sessionKey: "s")
    }
    func image(key: String, width: Int?, height: Int?, format: ImageFormat) async throws -> Data {
        try record(.image, "key=\(key)"); return Data([0xFF, 0xD8, 0xFF])
    }
    func librarySearch(query: String, types: [String]?, limit: Int) async throws -> LibrarySearchResult {
        try record(.librarySearch, "q=\(query) limit=\(limit)")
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
        try record(.libraryRebuildStatus); return LibraryRebuildStatus(status: .idle, artists: 0, albums: 0, tracks: 0)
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
        try record(.listensTop); return ListensTop(source: source ?? .listenbrainz, type: type, period: period, items: .artists([]))
    }
    func listensRecent(limit: Int, source: ListenSource?) async throws -> ListensRecent {
        try record(.listensRecent); return ListensRecent(source: source ?? .listenbrainz, items: [])
    }
    func listensLoved(limit: Int, source: ListenSource?) async throws -> ListensLoved {
        try record(.listensLoved); return ListensLoved(source: source ?? .listenbrainz, items: [])
    }
    func listensNow(source: ListenSource?) async throws -> ListensNow {
        try record(.listensNow); return ListensNow(source: source ?? .listenbrainz, item: nil)
    }
    func hqStatus() async throws -> HQStatusInfo { try record(.hqStatus); return try hqStatusResult.get() }
    func hqInfo() async throws -> HQInfoResult {
        try record(.hqInfo); return HQInfoResult(engine: "e", name: "n", platform: "p", product: "pr", version: "v")
    }
    func hqProfiles() async throws -> HQProfiles { try record(.hqProfiles); return HQProfiles(profiles: []) }
    func hqList(_ kind: HQListKind) async throws -> HQListResult { try record(.hqList, "kind=\(kind.rawValue)"); return HQListResult() }
    func hqApplyProfile(_ name: String) async throws { try record(.hqApplyProfile, "name=\(name)") }
    func hqSet(_ request: HQSetRequest) async throws { try record(.hqSet, "\(request)") }
    func hqTransport(_ command: HQTransportCommand) async throws { try record(.hqTransport, "command=\(command.rawValue)") }
    func hqSeek(_ seconds: Int) async throws { try record(.hqSeek, "seconds=\(seconds)") }

    var askResult = AskResult(status: .done, message: "ok")
    func ask(_ request: AskRequest) async throws -> AskResult {
        try record(.ask, "zone=\(request.zone ?? "nil")"); return askResult
    }
    func askConfirm(_ request: AskConfirmRequest) async throws -> AskResult {
        try record(.askConfirm, "id=\(request.id) choice=\(request.choice.rawValue)"); return askResult
    }
}
