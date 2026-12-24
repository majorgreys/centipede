import Foundation
import HQPlayerKit
import LastFM
import ListenBrainz
import CentipedeCore

/// The slice of `HQPlayerClient` the hub uses, so tests can stub the network.
public protocol HQPlayerControlling: Sendable {
    func connect() async throws
    func disconnect() async
    func status() async throws -> HQPlayerStatus
    /// One `<Status subscribe="0"/>` answer. A bare `<Status/>` (what
    /// `status()` sends) subscribes on HQPlayer 5.x, which then keeps pushing
    /// `<Status>` documents on the connection.
    func statusSnapshot() async throws -> HQPlayerStatus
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

extension HQPlayerClient: HQPlayerControlling {
    public func statusSnapshot() async throws -> HQPlayerStatus {
        let r = try await send(HQPlayerCommand(name: "Status", attributes: [("subscribe", "0")]))
        return HQPlayerStatus.from(attributes: r.attributes)
    }
}

/// The slice of `LastFMClient` the hub uses.
public protocol LastFMFetching: Sendable {
    func topArtists(window: LastFMWindow, limit: Int) async throws -> [LastFMArtistRanking]
    func topAlbums(window: LastFMWindow, limit: Int) async throws -> [LastFMAlbumRanking]
    func topTracks(window: LastFMWindow, limit: Int) async throws -> [LastFMTrackRanking]
    func recentTracks(limit: Int) async throws -> [LastFMRecentTrack]
    func lovedTracks(limit: Int) async throws -> [LastFMTrackRanking]
}

extension LastFMClient: LastFMFetching {}

/// The slice of `ListenBrainzClient` the hub uses.
public protocol ListenBrainzFetching: Sendable {
    func stats(_ kind: LBStatKind, range: ListenBrainzRange, count: Int) async throws -> LBStats
    func recentListens(count: Int) async throws -> [LBListen]
    func lovedRecordings(count: Int) async throws -> [LBListen]
    func playingNow() async throws -> LBListen?
}

extension ListenBrainzClient: ListenBrainzFetching {}

/// Factories for the hub's network clients; `.live` talks to the real services.
public struct ExternalServices: Sendable {
    public var makeHQPlayer: @Sendable (_ host: String, _ port: Int) -> any HQPlayerControlling
    public var makeLastFM: @Sendable (LastFMConfig) -> any LastFMFetching
    /// Gets the hub's one `RequestSpacer`, so calls stay a second apart
    /// across the clients the hub makes per request.
    public var makeListenBrainz: @Sendable (ListenBrainzConfig, RequestSpacer) -> any ListenBrainzFetching

    public init(
        makeHQPlayer: @escaping @Sendable (String, Int) -> any HQPlayerControlling,
        makeLastFM: @escaping @Sendable (LastFMConfig) -> any LastFMFetching,
        makeListenBrainz: @escaping @Sendable (ListenBrainzConfig, RequestSpacer) -> any ListenBrainzFetching
    ) {
        self.makeHQPlayer = makeHQPlayer
        self.makeLastFM = makeLastFM
        self.makeListenBrainz = makeListenBrainz
    }

    /// Sent with every ListenBrainz request, as its API asks.
    public static var listenBrainzUserAgent: String {
        "Centipede/\(CLIVersion.current()) ( https://github.com/majorgreys/centipede )"
    }

    public static let live = ExternalServices(
        makeHQPlayer: { HQPlayerClient(host: $0, port: $1) },
        makeLastFM: { LastFMClient(config: $0) },
        makeListenBrainz: { ListenBrainzClient(config: $0, spacer: $1, userAgent: listenBrainzUserAgent) }
    )
}
