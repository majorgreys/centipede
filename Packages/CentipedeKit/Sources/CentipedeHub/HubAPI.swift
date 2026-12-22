import Foundation

/// Everything a hub client can ask of the hub. The HTTP server implements it
/// over the Roon/HQPlayer/ListenBrainz/Last.fm services; the HTTP client implements it
/// over the wire. `Routes.all` maps each method to its verb and path; keep
/// the two in step (`ContractTests` checks it).
///
/// `zone` is a zone id; nil means the hub's selected zone. `output` is an
/// output id; nil means the zone's first output.
public protocol HubAPI: Sendable {
    func health() async throws -> HubHealth

    // Zones
    func zones() async throws -> [ZoneInfo]
    func nowPlaying(zone: String?) async throws -> NowPlaying
    func queue(zone: String?, limit: Int) async throws -> QueueList
    func selectZone(_ zone: String) async throws
    func group(outputs: [String]) async throws
    func ungroup(outputs: [String]) async throws
    func transfer(from: String, to: String) async throws

    // Transport
    func transport(_ command: TransportCommand, zone: String?) async throws
    func seek(seconds: Int, zone: String?) async throws
    func setVolume(_ change: VolumeChange, zone: String?, output: String?) async throws
    func setMute(_ muted: Bool, zone: String?, output: String?) async throws
    func setRepeat(_ mode: RepeatMode, zone: String?) async throws
    func setShuffle(_ on: Bool, zone: String?) async throws
    func setAutoRadio(_ on: Bool, zone: String?) async throws
    func playFromQueue(id: Int, zone: String?) async throws

    // Discovery and playback
    func search(_ query: String, limit: Int) async throws -> SearchResult
    func browse(_ request: BrowseRequest) async throws -> BrowsePage
    func play(_ request: PlayRequest) async throws -> PlayResult
    func playlists(limit: Int) async throws -> PlaylistsPage
    func image(key: String, width: Int?, height: Int?, format: ImageFormat) async throws -> Data

    // Local library cache
    func librarySearch(query: String, types: [String]?, limit: Int) async throws -> LibrarySearchResult
    func libraryArtist(name: String) async throws -> LibraryArtistResult
    func libraryAlbum(title: String, artist: String?) async throws -> LibraryAlbumResult
    func libraryAlbumTracks(title: String, artist: String?, imageKey: String?) async throws -> AlbumTracksResult
    func libraryRandom(limit: Int) async throws -> LibraryTracks
    func libraryStats() async throws -> LibraryStats
    func libraryRebuild() async throws -> LibraryRebuildStarted
    func libraryRebuildStatus() async throws -> LibraryRebuildStatus

    // Listening history
    func historyRecent(window: String, zone: String?, limit: Int) async throws -> HistoryEvents
    func historyToday() async throws -> HistoryEvents
    func historyArtist(_ artist: String, limit: Int) async throws -> HistoryEvents
    func historyAlbum(_ album: String, limit: Int) async throws -> HistoryEvents
    func historyLast(track: String?, album: String?) async throws -> HistoryLastResult

    // Moods
    func mood(name: String) async throws -> MoodText

    // Listening stats from the user's scrobble service (ListenBrainz or
    // Last.fm); `source` nil = the first configured.
    func listensTop(type: ListensType, period: ListensPeriod, limit: Int, source: ListenSource?) async throws -> ListensTop
    func listensRecent(limit: Int, source: ListenSource?) async throws -> ListensRecent
    func listensLoved(limit: Int, source: ListenSource?) async throws -> ListensLoved
    func listensNow(source: ListenSource?) async throws -> ListensNow

    // HQPlayer
    func hqStatus() async throws -> HQStatusInfo
    func hqInfo() async throws -> HQInfoResult
    func hqProfiles() async throws -> HQProfiles
    func hqList(_ kind: HQListKind) async throws -> HQListResult
    func hqApplyProfile(_ name: String) async throws
    func hqSet(_ request: HQSetRequest) async throws
    func hqTransport(_ command: HQTransportCommand) async throws
    func hqSeek(_ seconds: Int) async throws

    // Ask (plain-words requests answered by a model tool loop)
    func ask(_ request: AskRequest) async throws -> AskResult
    func askConfirm(_ request: AskConfirmRequest) async throws -> AskResult
}
