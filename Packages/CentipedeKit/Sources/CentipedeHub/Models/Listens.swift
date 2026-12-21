import Foundation
import LastFM
import ListenBrainz

// `GET /v1/listens/*`, `centipede listens …` and the MCP `listens_*` tools:
// the user's scrobble-service stats (ListenBrainz or Last.fm), in one
// vocabulary for both. Not Roon's own history (`/v1/history/*`).
// Optional fields encode as explicit nulls, like the other CLI shapes.

/// The scrobble service a request reads. Order is the default preference.
public enum ListenSource: String, Codable, CaseIterable, Sendable {
    case listenbrainz, lastfm

    /// The config file under the config dir that sets this source up.
    public var configFile: String {
        switch self {
        case .listenbrainz: return "listenbrainz.json"
        case .lastfm: return "lastfm.json"
        }
    }

    /// How to set the source up; names the path and shape, never values.
    func setupHint(configDir: URL) -> String {
        let path = configDir.appendingPathComponent(configFile).path
        switch self {
        case .listenbrainz:
            return "create \(path) with {\"username\": \"...\", \"token\": \"...\"} " +
                "(token optional, from https://listenbrainz.org/settings/)"
        case .lastfm:
            return "create \(path) with {\"apiKey\": \"...\", \"username\": \"...\"} " +
                "(key from https://www.last.fm/api/account/create)"
        }
    }
}

/// The sources whose config file loads, in preference order. The hub, the
/// CLI and the MCP all decide "configured" with this.
public func configuredListenSources(in configDir: URL) -> [ListenSource] {
    ListenSource.allCases.filter { source in
        let file = configDir.appendingPathComponent(source.configFile, isDirectory: false)
        switch source {
        case .listenbrainz: return ListenBrainzConfig.load(from: file) != nil
        case .lastfm: return LastFMConfig.load(from: file) != nil
        }
    }
}

public enum ListensType: String, Codable, CaseIterable, Sendable {
    case artists, albums, tracks
}

/// Shared period names. The `this_*` ones exist only on ListenBrainz.
public enum ListensPeriod: String, Codable, CaseIterable, Sendable {
    case week, month, quarter
    case halfYear = "half_year"
    case year
    case allTime = "all_time"
    case thisWeek = "this_week", thisMonth = "this_month", thisYear = "this_year"
}

public struct ListensArtist: Codable, Equatable, Sendable {
    public let name: String
    public let plays: Int
    public let mbid: String?
    public let url: String?
    public init(name: String, plays: Int, mbid: String? = nil, url: String? = nil) {
        self.name = name; self.plays = plays; self.mbid = mbid; self.url = url
    }
    private enum CodingKeys: String, CodingKey { case name, plays, mbid, url }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(plays, forKey: .plays)
        try c.encodeExplicitNull(mbid, forKey: .mbid)
        try c.encodeExplicitNull(url, forKey: .url)
    }
}

public struct ListensAlbum: Codable, Equatable, Sendable {
    public let name: String
    public let artist: String
    public let plays: Int
    public let mbid: String?
    public let url: String?
    public init(name: String, artist: String, plays: Int, mbid: String? = nil, url: String? = nil) {
        self.name = name; self.artist = artist; self.plays = plays; self.mbid = mbid; self.url = url
    }
    private enum CodingKeys: String, CodingKey { case name, artist, plays, mbid, url }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(artist, forKey: .artist)
        try c.encode(plays, forKey: .plays)
        try c.encodeExplicitNull(mbid, forKey: .mbid)
        try c.encodeExplicitNull(url, forKey: .url)
    }
}

public struct ListensTrack: Codable, Equatable, Sendable {
    public let name: String
    public let artist: String
    public let album: String?
    public let plays: Int
    public let mbid: String?
    public let url: String?
    public init(name: String, artist: String, album: String? = nil, plays: Int, mbid: String? = nil, url: String? = nil) {
        self.name = name; self.artist = artist; self.album = album; self.plays = plays; self.mbid = mbid; self.url = url
    }
    private enum CodingKeys: String, CodingKey { case name, artist, album, plays, mbid, url }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(artist, forKey: .artist)
        try c.encodeExplicitNull(album, forKey: .album)
        try c.encode(plays, forKey: .plays)
        try c.encodeExplicitNull(mbid, forKey: .mbid)
        try c.encodeExplicitNull(url, forKey: .url)
    }
}

/// `GET /v1/listens/top`. `pending` is true when ListenBrainz hasn't
/// calculated the period yet (items empty).
public struct ListensTop: Codable, Equatable, Sendable {
    public enum Items: Equatable, Sendable {
        case artists([ListensArtist])
        case albums([ListensAlbum])
        case tracks([ListensTrack])
    }

    public let source: ListenSource
    public let type: ListensType
    public let period: ListensPeriod
    public let pending: Bool
    public let items: Items

    public init(source: ListenSource, type: ListensType, period: ListensPeriod, pending: Bool = false, items: Items) {
        self.source = source; self.type = type; self.period = period; self.pending = pending; self.items = items
    }

    private enum CodingKeys: String, CodingKey { case source, type, period, pending, items }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(source, forKey: .source)
        try c.encode(type, forKey: .type)
        try c.encode(period, forKey: .period)
        try c.encode(pending, forKey: .pending)
        switch items {
        case .artists(let v): try c.encode(v, forKey: .items)
        case .albums(let v): try c.encode(v, forKey: .items)
        case .tracks(let v): try c.encode(v, forKey: .items)
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        source = try c.decode(ListenSource.self, forKey: .source)
        type = try c.decode(ListensType.self, forKey: .type)
        period = try c.decode(ListensPeriod.self, forKey: .period)
        pending = try c.decode(Bool.self, forKey: .pending)
        switch type {
        case .artists: items = .artists(try c.decode([ListensArtist].self, forKey: .items))
        case .albums: items = .albums(try c.decode([ListensAlbum].self, forKey: .items))
        case .tracks: items = .tracks(try c.decode([ListensTrack].self, forKey: .items))
        }
    }
}

public struct ListensRecentItem: Codable, Equatable, Sendable {
    public let name: String
    public let artist: String
    public let album: String?
    /// ISO-8601 internet date-time.
    public let playedAt: String?
    public init(name: String, artist: String, album: String? = nil, playedAt: String? = nil) {
        self.name = name; self.artist = artist; self.album = album; self.playedAt = playedAt
    }
    private enum CodingKeys: String, CodingKey { case name, artist, album, playedAt = "played_at" }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(artist, forKey: .artist)
        try c.encodeExplicitNull(album, forKey: .album)
        try c.encodeExplicitNull(playedAt, forKey: .playedAt)
    }
}

/// `GET /v1/listens/recent`, newest first.
public struct ListensRecent: Codable, Equatable, Sendable {
    public let source: ListenSource
    public let items: [ListensRecentItem]
    public init(source: ListenSource, items: [ListensRecentItem]) { self.source = source; self.items = items }
}

public struct ListensLovedItem: Codable, Equatable, Sendable {
    public let name: String
    public let artist: String
    public let mbid: String?
    public let url: String?
    public init(name: String, artist: String, mbid: String? = nil, url: String? = nil) {
        self.name = name; self.artist = artist; self.mbid = mbid; self.url = url
    }
    private enum CodingKeys: String, CodingKey { case name, artist, mbid, url }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(artist, forKey: .artist)
        try c.encodeExplicitNull(mbid, forKey: .mbid)
        try c.encodeExplicitNull(url, forKey: .url)
    }
}

/// `GET /v1/listens/loved`.
public struct ListensLoved: Codable, Equatable, Sendable {
    public let source: ListenSource
    public let items: [ListensLovedItem]
    public init(source: ListenSource, items: [ListensLovedItem]) { self.source = source; self.items = items }
}

public struct ListensNowItem: Codable, Equatable, Sendable {
    public let name: String
    public let artist: String
    public let album: String?
    public init(name: String, artist: String, album: String? = nil) {
        self.name = name; self.artist = artist; self.album = album
    }
    private enum CodingKeys: String, CodingKey { case name, artist, album }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(artist, forKey: .artist)
        try c.encodeExplicitNull(album, forKey: .album)
    }
}

/// `GET /v1/listens/now`; `item` is null when nothing is playing.
public struct ListensNow: Codable, Equatable, Sendable {
    public let source: ListenSource
    public let item: ListensNowItem?
    public init(source: ListenSource, item: ListensNowItem?) { self.source = source; self.item = item }
    private enum CodingKeys: String, CodingKey { case source, item }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(source, forKey: .source)
        try c.encodeExplicitNull(item, forKey: .item)
    }
}
