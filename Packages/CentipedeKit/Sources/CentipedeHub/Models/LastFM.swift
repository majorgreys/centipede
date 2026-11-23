import Foundation

// `centipede lastfm` output. Every key is always present; absent values are
// explicit `null`s, and the key set differs per kind, hence one struct each.

public enum LastFMKind: String, Codable, CaseIterable, Sendable {
    case artists, albums, tracks, recent, loved
}

public struct LastFMArtistItem: Codable, Equatable, Sendable {
    public let name: String
    public let playcount: Int
    public let url: String?
    public init(name: String, playcount: Int, url: String? = nil) {
        self.name = name; self.playcount = playcount; self.url = url
    }
    private enum CodingKeys: String, CodingKey { case name, playcount, url }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(playcount, forKey: .playcount)
        try c.encodeExplicitNull(url, forKey: .url)
    }
}

/// Used for both `albums` and `tracks` kinds (`name, artist, playcount, url`).
public struct LastFMTopItem: Codable, Equatable, Sendable {
    public let name: String
    public let artist: String
    public let playcount: Int
    public let url: String?
    public init(name: String, artist: String, playcount: Int, url: String? = nil) {
        self.name = name; self.artist = artist; self.playcount = playcount; self.url = url
    }
    private enum CodingKeys: String, CodingKey { case name, artist, playcount, url }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(artist, forKey: .artist)
        try c.encode(playcount, forKey: .playcount)
        try c.encodeExplicitNull(url, forKey: .url)
    }
}

public struct LastFMRecentItem: Codable, Equatable, Sendable {
    public let name: String
    public let artist: String
    public let album: String?
    /// ISO-8601 internet date-time; `null` for the now-playing entry.
    public let playedAt: String?
    public let url: String?
    public init(name: String, artist: String, album: String? = nil, playedAt: String? = nil, url: String? = nil) {
        self.name = name; self.artist = artist; self.album = album; self.playedAt = playedAt; self.url = url
    }
    private enum CodingKeys: String, CodingKey { case name, artist, album, playedAt = "played_at", url }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(artist, forKey: .artist)
        try c.encodeExplicitNull(album, forKey: .album)
        try c.encodeExplicitNull(playedAt, forKey: .playedAt)
        try c.encodeExplicitNull(url, forKey: .url)
    }
}

public struct LastFMLovedItem: Codable, Equatable, Sendable {
    public let name: String
    public let artist: String
    public let url: String?
    public init(name: String, artist: String, url: String? = nil) {
        self.name = name; self.artist = artist; self.url = url
    }
    private enum CodingKeys: String, CodingKey { case name, artist, url }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(artist, forKey: .artist)
        try c.encodeExplicitNull(url, forKey: .url)
    }
}

/// `GET /lastfm?kind=&window=&limit=`. `window` is present for
/// artists/albums/tracks only; the `items` element type depends on `kind`.
public struct LastFMSummary: Codable, Equatable, Sendable {
    public enum Items: Equatable, Sendable {
        case artists([LastFMArtistItem])
        case albums([LastFMTopItem])
        case tracks([LastFMTopItem])
        case recent([LastFMRecentItem])
        case loved([LastFMLovedItem])

        public var kind: LastFMKind {
            switch self {
            case .artists: return .artists
            case .albums: return .albums
            case .tracks: return .tracks
            case .recent: return .recent
            case .loved: return .loved
            }
        }
    }

    public let window: String?
    public let items: Items

    public init(window: String? = nil, items: Items) { self.window = window; self.items = items }

    private enum CodingKeys: String, CodingKey { case window, kind, items }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(window, forKey: .window)
        try c.encode(items.kind, forKey: .kind)
        switch items {
        case .artists(let v): try c.encode(v, forKey: .items)
        case .albums(let v), .tracks(let v): try c.encode(v, forKey: .items)
        case .recent(let v): try c.encode(v, forKey: .items)
        case .loved(let v): try c.encode(v, forKey: .items)
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        window = try c.decodeIfPresent(String.self, forKey: .window)
        switch try c.decode(LastFMKind.self, forKey: .kind) {
        case .artists: items = .artists(try c.decode([LastFMArtistItem].self, forKey: .items))
        case .albums: items = .albums(try c.decode([LastFMTopItem].self, forKey: .items))
        case .tracks: items = .tracks(try c.decode([LastFMTopItem].self, forKey: .items))
        case .recent: items = .recent(try c.decode([LastFMRecentItem].self, forKey: .items))
        case .loved: items = .loved(try c.decode([LastFMLovedItem].self, forKey: .items))
        }
    }
}
