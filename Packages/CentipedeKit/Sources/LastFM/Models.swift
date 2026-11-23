import Foundation

/// Time-window granularity supported by `user.getTop*` methods.
public enum LastFMWindow: String, Sendable, CaseIterable {
    case sevenDay = "7day"
    case oneMonth = "1month"
    case threeMonth = "3month"
    case sixMonth = "6month"
    case twelveMonth = "12month"
    case overall
}

/// What Last.fm returns are wrapped in vendor-specific envelopes; we decode
/// only the subset we need and project to flat domain types so callers don't
/// see the wire shape.

public struct LastFMArtistRanking: Sendable, Equatable {
    public let name: String
    public let playcount: Int
    public let mbid: String?
    public let url: String?

    public init(name: String, playcount: Int, mbid: String? = nil, url: String? = nil) {
        self.name = name
        self.playcount = playcount
        self.mbid = mbid
        self.url = url
    }
}

public struct LastFMAlbumRanking: Sendable, Equatable {
    public let name: String
    public let artist: String
    public let playcount: Int
    public let mbid: String?
    public let url: String?

    public init(name: String, artist: String, playcount: Int, mbid: String? = nil, url: String? = nil) {
        self.name = name
        self.artist = artist
        self.playcount = playcount
        self.mbid = mbid
        self.url = url
    }
}

public struct LastFMTrackRanking: Sendable, Equatable {
    public let name: String
    public let artist: String
    public let playcount: Int
    public let mbid: String?
    public let url: String?

    public init(name: String, artist: String, playcount: Int, mbid: String? = nil, url: String? = nil) {
        self.name = name
        self.artist = artist
        self.playcount = playcount
        self.mbid = mbid
        self.url = url
    }
}

public struct LastFMRecentTrack: Sendable, Equatable {
    public let name: String
    public let artist: String
    public let album: String?
    /// `nil` for the currently-playing item; set for past scrobbles.
    public let playedAt: Date?
    public let mbid: String?
    public let url: String?

    public init(name: String, artist: String, album: String? = nil, playedAt: Date? = nil, mbid: String? = nil, url: String? = nil) {
        self.name = name
        self.artist = artist
        self.album = album
        self.playedAt = playedAt
        self.mbid = mbid
        self.url = url
    }
}

// MARK: - Wire-format decoders

extension LastFMArtistRanking {
    /// Decode a single entry from the `topartists.artist` array shape.
    static func decode(_ raw: [String: Any]) -> LastFMArtistRanking? {
        guard let name = raw["name"] as? String else { return nil }
        let playcount = (raw["playcount"] as? String).flatMap(Int.init)
            ?? (raw["playcount"] as? Int) ?? 0
        return LastFMArtistRanking(
            name: name,
            playcount: playcount,
            mbid: (raw["mbid"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            url: raw["url"] as? String
        )
    }
}

extension LastFMAlbumRanking {
    static func decode(_ raw: [String: Any]) -> LastFMAlbumRanking? {
        guard let name = raw["name"] as? String else { return nil }
        let artistName: String
        if let artistDict = raw["artist"] as? [String: Any], let n = artistDict["name"] as? String {
            artistName = n
        } else if let s = raw["artist"] as? String {
            artistName = s
        } else {
            artistName = ""
        }
        let playcount = (raw["playcount"] as? String).flatMap(Int.init)
            ?? (raw["playcount"] as? Int) ?? 0
        return LastFMAlbumRanking(
            name: name,
            artist: artistName,
            playcount: playcount,
            mbid: (raw["mbid"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            url: raw["url"] as? String
        )
    }
}

extension LastFMTrackRanking {
    static func decode(_ raw: [String: Any]) -> LastFMTrackRanking? {
        guard let name = raw["name"] as? String else { return nil }
        let artistName: String
        if let artistDict = raw["artist"] as? [String: Any], let n = artistDict["name"] as? String {
            artistName = n
        } else if let s = raw["artist"] as? String {
            artistName = s
        } else {
            artistName = ""
        }
        let playcount = (raw["playcount"] as? String).flatMap(Int.init)
            ?? (raw["playcount"] as? Int) ?? 0
        return LastFMTrackRanking(
            name: name,
            artist: artistName,
            playcount: playcount,
            mbid: (raw["mbid"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            url: raw["url"] as? String
        )
    }
}

extension LastFMRecentTrack {
    static func decode(_ raw: [String: Any]) -> LastFMRecentTrack? {
        guard let name = raw["name"] as? String else { return nil }
        let artistName: String
        if let artistDict = raw["artist"] as? [String: Any] {
            artistName = artistDict["name"] as? String ?? artistDict["#text"] as? String ?? ""
        } else if let s = raw["artist"] as? String {
            artistName = s
        } else {
            artistName = ""
        }
        let albumName: String?
        if let albumDict = raw["album"] as? [String: Any] {
            albumName = albumDict["#text"] as? String
        } else {
            albumName = raw["album"] as? String
        }
        // `date` is `{ "uts": "169...", "#text": "..." }` for past scrobbles;
        // missing (or `@attr.nowplaying = "true"`) for the currently-playing
        // item.
        let playedAt: Date?
        if let dateDict = raw["date"] as? [String: Any], let utsStr = dateDict["uts"] as? String, let uts = TimeInterval(utsStr) {
            playedAt = Date(timeIntervalSince1970: uts)
        } else {
            playedAt = nil
        }
        return LastFMRecentTrack(
            name: name,
            artist: artistName,
            album: (albumName?.isEmpty == false) ? albumName : nil,
            playedAt: playedAt,
            mbid: (raw["mbid"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            url: raw["url"] as? String
        )
    }
}
