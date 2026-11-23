import Foundation

// Shapes copied from `centipede library …`.

public struct LibraryArtist: Codable, Equatable, Sendable {
    public let roonId: String
    public let name: String
    public let imageKey: String?
    public let source: String?

    public init(roonId: String, name: String, imageKey: String? = nil, source: String? = nil) {
        self.roonId = roonId; self.name = name; self.imageKey = imageKey; self.source = source
    }
    private enum CodingKeys: String, CodingKey { case roonId = "roon_id", name, imageKey = "image_key", source }
}

public struct LibraryAlbum: Codable, Equatable, Sendable {
    public let roonId: String
    public let title: String
    public let artistId: String?
    public let year: Int?
    public let imageKey: String?
    public let source: String?

    public init(roonId: String, title: String, artistId: String? = nil, year: Int? = nil,
                imageKey: String? = nil, source: String? = nil) {
        self.roonId = roonId; self.title = title; self.artistId = artistId; self.year = year
        self.imageKey = imageKey; self.source = source
    }
    private enum CodingKeys: String, CodingKey {
        case roonId = "roon_id", title, artistId = "artist_id", year, imageKey = "image_key", source
    }
}

public struct LibraryTrack: Codable, Equatable, Sendable {
    public let roonId: String
    public let title: String
    public let albumId: String?
    public let artistId: String?
    public let lengthSec: Int?
    public let imageKey: String?

    public init(roonId: String, title: String, albumId: String? = nil, artistId: String? = nil,
                lengthSec: Int? = nil, imageKey: String? = nil) {
        self.roonId = roonId; self.title = title; self.albumId = albumId; self.artistId = artistId
        self.lengthSec = lengthSec; self.imageKey = imageKey
    }
    private enum CodingKeys: String, CodingKey {
        case roonId = "roon_id", title, albumId = "album_id", artistId = "artist_id"
        case lengthSec = "length_sec", imageKey = "image_key"
    }
}

/// `library search`: `{artists, albums, tracks}` (empty arrays for types not requested).
public struct LibrarySearchResult: Codable, Equatable, Sendable {
    public let artists: [LibraryArtist]
    public let albums: [LibraryAlbum]
    public let tracks: [LibraryTrack]
    public init(artists: [LibraryArtist], albums: [LibraryAlbum], tracks: [LibraryTrack]) {
        self.artists = artists; self.albums = albums; self.tracks = tracks
    }
}

/// `library artist`: `artist` is an explicit `null` (and `albums` empty) on no match.
public struct LibraryArtistResult: Codable, Equatable, Sendable {
    public let artist: LibraryArtist?
    public let albums: [LibraryAlbum]
    public init(artist: LibraryArtist?, albums: [LibraryAlbum]) { self.artist = artist; self.albums = albums }

    private enum CodingKeys: String, CodingKey { case artist, albums }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeExplicitNull(artist, forKey: .artist)
        try c.encode(albums, forKey: .albums)
    }
}

/// `library album`: `album` is an explicit `null` (and `tracks` empty) on no match.
public struct LibraryAlbumResult: Codable, Equatable, Sendable {
    public let album: LibraryAlbum?
    public let tracks: [LibraryTrack]
    public init(album: LibraryAlbum?, tracks: [LibraryTrack]) { self.album = album; self.tracks = tracks }

    private enum CodingKeys: String, CodingKey { case album, tracks }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeExplicitNull(album, forKey: .album)
        try c.encode(tracks, forKey: .tracks)
    }
}

/// `library random`: `{tracks}`.
public struct LibraryTracks: Codable, Equatable, Sendable {
    public let tracks: [LibraryTrack]
    public init(tracks: [LibraryTrack]) { self.tracks = tracks }
}

public struct LibraryStats: Codable, Equatable, Sendable {
    public let artistCount: Int
    public let albumCount: Int
    public let trackCount: Int
    public let dbBytes: Int
    /// ISO-8601 (internet date-time); explicit `null` before the first walk.
    public let lastWalkAtIso: String?

    public init(artistCount: Int, albumCount: Int, trackCount: Int, dbBytes: Int, lastWalkAtIso: String?) {
        self.artistCount = artistCount; self.albumCount = albumCount; self.trackCount = trackCount
        self.dbBytes = dbBytes; self.lastWalkAtIso = lastWalkAtIso
    }
    private enum CodingKeys: String, CodingKey {
        case artistCount = "artist_count", albumCount = "album_count", trackCount = "track_count"
        case dbBytes = "db_bytes", lastWalkAtIso = "last_walk_at_iso"
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(artistCount, forKey: .artistCount)
        try c.encode(albumCount, forKey: .albumCount)
        try c.encode(trackCount, forKey: .trackCount)
        try c.encode(dbBytes, forKey: .dbBytes)
        try c.encodeExplicitNull(lastWalkAtIso, forKey: .lastWalkAtIso)
    }
}

public struct AlbumTrackInfo: Codable, Equatable, Sendable {
    public let position: Int
    public let title: String
    public init(position: Int, title: String) { self.position = position; self.title = title }
}

/// `library album-tracks`: `{matched: false}` or `{matched: true, title, tracks}`.
public struct AlbumTracksResult: Codable, Equatable, Sendable {
    public let matched: Bool
    public let title: String?
    public let tracks: [AlbumTrackInfo]?
    public init(matched: Bool, title: String? = nil, tracks: [AlbumTrackInfo]? = nil) {
        self.matched = matched; self.title = title; self.tracks = tracks
    }
}

/// `202` body of `POST /library/rebuild` (same shape as MCP `library_rebuild`).
public struct LibraryRebuildStarted: Codable, Equatable, Sendable {
    public let status: String
    public let sessionId: String
    public init(sessionId: String, status: String = "started") { self.status = status; self.sessionId = sessionId }
    private enum CodingKeys: String, CodingKey { case status, sessionId = "session_id" }
}

/// `GET /library/rebuild`.
public struct LibraryRebuildStatus: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable { case running, idle, failed }

    public let status: Status
    public let sessionId: String?
    public let artists: Int
    public let albums: Int
    public let tracks: Int
    public let error: String?

    public init(status: Status, sessionId: String? = nil, artists: Int, albums: Int, tracks: Int, error: String? = nil) {
        self.status = status; self.sessionId = sessionId
        self.artists = artists; self.albums = albums; self.tracks = tracks; self.error = error
    }
    private enum CodingKeys: String, CodingKey {
        case status, sessionId = "session_id", artists, albums, tracks, error
    }
}
