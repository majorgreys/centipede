import Foundation

// Shapes copied from `centipede search / browse / playlists / play`.

public struct BrowseItemInfo: Codable, Equatable, Sendable {
    public let title: String
    public let subtitle: String?
    public let imageKey: String?
    public let itemKey: String?
    public let hint: String?

    public init(title: String, subtitle: String? = nil, imageKey: String? = nil,
                itemKey: String? = nil, hint: String? = nil) {
        self.title = title; self.subtitle = subtitle; self.imageKey = imageKey
        self.itemKey = itemKey; self.hint = hint
    }
    private enum CodingKeys: String, CodingKey {
        case title, subtitle, imageKey = "image_key", itemKey = "item_key", hint
    }
}

public struct SearchResult: Codable, Equatable, Sendable {
    public let topLevel: [BrowseItemInfo]
    public let artists: [BrowseItemInfo]
    public let albums: [BrowseItemInfo]
    public let tracks: [BrowseItemInfo]

    public init(topLevel: [BrowseItemInfo], artists: [BrowseItemInfo],
                albums: [BrowseItemInfo], tracks: [BrowseItemInfo]) {
        self.topLevel = topLevel; self.artists = artists; self.albums = albums; self.tracks = tracks
    }
    private enum CodingKeys: String, CodingKey {
        case topLevel = "top_level", artists, albums, tracks
    }
}

public struct BrowsePage: Codable, Equatable, Sendable {
    public let items: [BrowseItemInfo]
    public let sessionKey: String
    public let listTitle: String?
    public let listLevel: Int?

    public init(items: [BrowseItemInfo], sessionKey: String, listTitle: String? = nil, listLevel: Int? = nil) {
        self.items = items; self.sessionKey = sessionKey
        self.listTitle = listTitle; self.listLevel = listLevel
    }
    private enum CodingKeys: String, CodingKey {
        case items, sessionKey = "session_key", listTitle = "list_title", listLevel = "list_level"
    }
}

/// Today's `playlists` / `list_playlists` envelope: `playlists` instead of
/// `items` (so not a `BrowsePage`).
public struct PlaylistsPage: Codable, Equatable, Sendable {
    public let playlists: [BrowseItemInfo]
    public let sessionKey: String

    public init(playlists: [BrowseItemInfo], sessionKey: String) {
        self.playlists = playlists; self.sessionKey = sessionKey
    }
    private enum CodingKeys: String, CodingKey { case playlists, sessionKey = "session_key" }
}

/// `POST /browse` body.
public struct BrowseRequest: Codable, Equatable, Sendable {
    public var hierarchy: String
    public var itemKey: String?
    public var sessionKey: String?
    public var input: String?
    public var offset: Int?
    public var count: Int?

    public init(hierarchy: String = "browse", itemKey: String? = nil, sessionKey: String? = nil,
                input: String? = nil, offset: Int? = nil, count: Int? = nil) {
        self.hierarchy = hierarchy; self.itemKey = itemKey; self.sessionKey = sessionKey
        self.input = input; self.offset = offset; self.count = count
    }
    private enum CodingKeys: String, CodingKey {
        case hierarchy, itemKey = "item_key", sessionKey = "session_key", input, offset, count
    }
}

/// Exactly today's CLI/MCP `action` strings.
public enum PlayAction: String, Codable, CaseIterable, Sendable {
    case playNow = "play_now"
    case queueNext = "queue_next"
    case addToQueue = "add_to_queue"
    case startRadio = "start_radio"
}

/// The kinds a search-and-play can be held to (`PlayRequest.kind`).
public enum PlayKind: String, Codable, CaseIterable, Sendable {
    case track, album, artist

    /// An unknown value fails with the allowed ones, which the router's 400
    /// names.
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let kind = PlayKind(rawValue: raw) else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath, debugDescription: "unknown kind",
                underlyingError: AllowedValues(list: "track, album or artist")))
        }
        self = kind
    }
}

/// A decoding error's underlying error when a field takes only these values.
struct AllowedValues: Error {
    let list: String
}

/// `POST /play` body: either `query` (search-and-play) or
/// `item_key` + `session_key` (play a browse item).
public struct PlayRequest: Codable, Equatable, Sendable {
    public var query: String?
    public var itemKey: String?
    public var sessionKey: String?
    /// Roon hierarchy of the original browse (play-browse); defaults to `browse`.
    public var hierarchy: String?
    public var action: PlayAction
    public var zone: String?
    /// With `query`: the artist the track or album must be by. Needs `kind`.
    public var artist: String?
    /// With `query`: play only a row of this kind ("track", "album" or
    /// "artist"), or nothing. Any other value fails to decode: a 400.
    public var kind: PlayKind?

    public init(query: String? = nil, itemKey: String? = nil, sessionKey: String? = nil,
                hierarchy: String? = nil, action: PlayAction = .playNow, zone: String? = nil,
                artist: String? = nil, kind: PlayKind? = nil) {
        self.query = query; self.itemKey = itemKey; self.sessionKey = sessionKey
        self.hierarchy = hierarchy; self.action = action; self.zone = zone
        self.artist = artist; self.kind = kind
    }
    private enum CodingKeys: String, CodingKey {
        case query, itemKey = "item_key", sessionKey = "session_key", hierarchy, action, zone, artist, kind
    }

    /// The one rule for `artist` (and an MCP `kind`): trimmed, and blank is none.
    public static func nonBlank(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
}

/// Result of `POST /play`. Search-and-play yields `{action, alternates,
/// matched}` (`matched` is an explicit `null` when nothing matched);
/// play-by-item-key yields just `{action}`. `action` is Roon's display name
/// for the action taken.
public struct PlayResult: Codable, Equatable, Sendable {
    public struct SearchDetail: Equatable, Sendable {
        public let alternates: [BrowseItemInfo]
        public let matched: BrowseItemInfo?
        public init(alternates: [BrowseItemInfo], matched: BrowseItemInfo?) {
            self.alternates = alternates; self.matched = matched
        }
    }

    public let action: String
    public let search: SearchDetail?

    public init(action: String, search: SearchDetail? = nil) {
        self.action = action; self.search = search
    }

    private enum CodingKeys: String, CodingKey { case action, alternates, matched }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(action, forKey: .action)
        if let search {
            try c.encode(search.alternates, forKey: .alternates)
            try c.encodeExplicitNull(search.matched, forKey: .matched)
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        action = try c.decode(String.self, forKey: .action)
        if c.contains(.alternates) {
            search = SearchDetail(
                alternates: try c.decode([BrowseItemInfo].self, forKey: .alternates),
                matched: try c.decodeIfPresent(BrowseItemInfo.self, forKey: .matched)
            )
        } else {
            search = nil
        }
    }
}
