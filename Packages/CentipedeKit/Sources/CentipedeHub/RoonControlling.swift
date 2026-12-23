import Foundation
import RoonKit

/// The slice of `RoonClient` the hub drives, across every hub task (zones,
/// transport, queue, images, browse/search/play, album lookup, library walk,
/// connection lifecycle). Signatures mirror `RoonClient` exactly so
/// `RoonClient` conforms with no adapter code; tests substitute a fake.
public protocol RoonControlling: Sendable {
    // Streams: each is single-consumer; the hub reads each one once.
    var connectionState: AsyncStream<RoonClient.ConnectionState> { get }
    var zones: AsyncStream<[Zone]> { get }

    // Connection
    func discover() async -> [DiscoveredCore]
    func connect(_ core: DiscoveredCore) async throws
    func disconnect() async

    // Transport and output control
    func control(_ action: TransportAction, in zone: ZoneID) async throws
    func setVolume(_ value: Int, outputId: String) async throws
    func adjustVolume(_ delta: Int, outputId: String) async throws
    func setMute(_ muted: Bool, outputId: String) async throws
    func changeSettings(in zone: ZoneID, shuffle: Bool?, loop: String?, autoRadio: Bool?) async throws
    func seek(toSeconds seconds: Int, in zone: ZoneID) async throws

    // Queue
    func queue(for zone: ZoneID, maxItemCount: Int) async throws -> AsyncThrowingStream<[QueueItem], Error>
    func getQueue(for zone: ZoneID, maxItemCount: Int) async throws -> [QueueItem]
    func playFromQueue(queueItemId: Int, in zone: ZoneID) async throws

    // Zone grouping
    func groupOutputs(_ outputIds: [String]) async throws
    func ungroupOutputs(_ outputIds: [String]) async throws
    func transferZone(from source: ZoneID, to destination: ZoneID) async throws

    // Images
    func image(_ key: ImageKey, scale: ImageScale) async throws -> Data

    // Browse, search, play
    func searchAndPlay(query: String, zone: ZoneID, action: BrowseAction, match: PlayMatch?) async throws -> BrowsePlayResult
    func search(query: String, limitPerCategory: Int) async throws -> SearchResults
    func browseLibrary(hierarchy: String, itemKey: String?, sessionKey: String?, limit: Int) async throws -> BrowseService.LibraryBrowseResult
    func playByItemKey(itemKey: String, sessionKey: String, hierarchy: String, zone: ZoneID, action: BrowseAction) async throws -> BrowsePlayResult
    func albumTracks(title: String, artist: String?, imageKey: ImageKey?) async throws -> AlbumTrackList?
    /// CHANGES PLAYBACK.
    func playAlbum(title: String, artist: String?, imageKey: ImageKey?, zone: ZoneID) async throws

    // Library walk
    func walkLibrary(into sink: any LibraryWalkSink, progress: @escaping @Sendable (LibraryWalkProgress) -> Void) async throws
}

extension RoonClient: RoonControlling {}
