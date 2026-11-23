import Foundation
import HQPlayerKit
import LastFM

/// The slice of `HQPlayerClient` the hub uses, so tests can stub the network.
public protocol HQPlayerControlling: Sendable {
    func connect() async throws
    func disconnect() async
    func status() async throws -> HQPlayerStatus
    func getInfo() async throws -> HQPlayerInfo
    func getFilters() async throws -> [HQPlayerFilter]
    func getShapers() async throws -> [HQPlayerShaper]
    func getRates() async throws -> [Int]
    func getModes() async throws -> [String]
    func setFilter(value: String) async throws
    func setShaping(value: String) async throws
    func setRate(value: Int) async throws
    func setMode(value: String) async throws
    func volume(db: Double) async throws
    func play() async throws
    func pause() async throws
    func stop() async throws
    func next() async throws
    func previous() async throws
    func seek(seconds: Int) async throws
    func applyProfile(_ profile: HQPlayerProfile) async throws
}

extension HQPlayerClient: HQPlayerControlling {}

/// The slice of `LastFMClient` the hub uses.
public protocol LastFMFetching: Sendable {
    func topArtists(window: LastFMWindow, limit: Int) async throws -> [LastFMArtistRanking]
    func topAlbums(window: LastFMWindow, limit: Int) async throws -> [LastFMAlbumRanking]
    func topTracks(window: LastFMWindow, limit: Int) async throws -> [LastFMTrackRanking]
    func recentTracks(limit: Int) async throws -> [LastFMRecentTrack]
    func lovedTracks(limit: Int) async throws -> [LastFMTrackRanking]
}

extension LastFMClient: LastFMFetching {}

/// Factories for the hub's network clients; `.live` talks to the real services.
public struct ExternalServices: Sendable {
    public var makeHQPlayer: @Sendable (_ host: String, _ port: Int) -> any HQPlayerControlling
    public var makeLastFM: @Sendable (LastFMConfig) -> any LastFMFetching

    public init(
        makeHQPlayer: @escaping @Sendable (String, Int) -> any HQPlayerControlling,
        makeLastFM: @escaping @Sendable (LastFMConfig) -> any LastFMFetching
    ) {
        self.makeHQPlayer = makeHQPlayer
        self.makeLastFM = makeLastFM
    }

    public static let live = ExternalServices(
        makeHQPlayer: { HQPlayerClient(host: $0, port: $1) },
        makeLastFM: { LastFMClient(config: $0) }
    )
}
