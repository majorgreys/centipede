import Foundation

/// One case per `HubAPI` method. `ContractTests` checks this enum against the
/// protocol source and `Routes.all`, so a method can't be added to one
/// without the others.
public enum HubAPIMethod: String, CaseIterable, Sendable {
    case health, zones, nowPlaying, queue, selectZone, group, ungroup, transfer
    case transport, seek, setVolume, setMute, setRepeat, setShuffle, setAutoRadio, playFromQueue
    case search, browse, play, playlists, image
    case librarySearch, libraryArtist, libraryAlbum, libraryAlbumTracks, libraryRandom
    case libraryStats, libraryRebuild, libraryRebuildStatus
    case historyRecent, historyToday, historyArtist, historyAlbum, historyLast
    case mood, listensTop, listensRecent, listensLoved, listensNow
    case hqStatus, hqInfo, hqProfiles, hqList, hqApplyProfile, hqSet, hqTransport, hqSeek
    case ask, askConfirm
}

public enum HTTPVerb: String, Sendable { case get = "GET", post = "POST" }

/// A row of the route table. Paths are relative to `Routes.prefix`; `{x}` is
/// a path parameter. `query` and `body` name the parameters/fields
/// (`?` suffix = optional) for documentation and for the server/client to
/// share; they are not enforced here.
public struct Route: Equatable, Sendable {
    /// nil for the WebSocket events endpoint, which has no `HubAPI` method.
    public let method: HubAPIMethod?
    public let verb: HTTPVerb
    public let path: String
    public let query: [String]
    public let body: [String]
    /// Result description for humans; "-" means an empty 200 response.
    public let result: String
    /// Non-200 success status (`library/rebuild` answers 202).
    public let successStatus: Int
    /// Allowed values per path parameter. A wildcard segment only matches a
    /// value in its set (when one is given), which is what keeps
    /// `/hqplayer/{setting}` and `/hqplayer/{command}` unambiguous.
    public let constraints: [String: Set<String>]

    init(_ method: HubAPIMethod?, _ verb: HTTPVerb, _ path: String, query: [String] = [],
         body: [String] = [], result: String = "-", successStatus: Int = 200,
         constraints: [String: Set<String>] = [:]) {
        self.method = method; self.verb = verb; self.path = path
        self.query = query; self.body = body; self.result = result; self.successStatus = successStatus
        self.constraints = constraints
    }

    var segments: [Substring] { path.split(separator: "/") }
    var isLiteral: Bool { !path.contains("{") }
}

public enum Routes {
    public static let prefix = "/v1"
    public static let defaultQueueLimit = 100
    public static let defaultSearchLimit = 10

    /// The binding route table. Every `HubAPIMethod` appears exactly once;
    /// the events endpoint is the sole row without a method.
    public static let all: [Route] = [
        Route(.health, .get, "/health", result: "HubHealth"),
        Route(.zones, .get, "/zones", result: "[ZoneInfo]"),
        Route(.nowPlaying, .get, "/now-playing", query: ["zone?"], result: "NowPlaying"),
        Route(.queue, .get, "/queue", query: ["zone?", "limit?"], result: "QueueList"),
        Route(.selectZone, .post, "/zones/select", body: ["zone"]),
        Route(.group, .post, "/zones/group", body: ["outputs"]),
        Route(.ungroup, .post, "/zones/ungroup", body: ["outputs"]),
        Route(.transfer, .post, "/zones/transfer", body: ["from", "to"]),
        Route(.transport, .post, "/transport", body: ["command", "zone?"]),
        Route(.seek, .post, "/seek", body: ["seconds", "zone?"]),
        Route(.setVolume, .post, "/volume", body: ["value|delta", "zone?", "output?"]),
        Route(.setMute, .post, "/mute", body: ["muted", "zone?", "output?"]),
        Route(.setRepeat, .post, "/repeat", body: ["mode", "zone?"]),
        Route(.setShuffle, .post, "/shuffle", body: ["on", "zone?"]),
        Route(.setAutoRadio, .post, "/auto-radio", body: ["on", "zone?"]),
        Route(.playFromQueue, .post, "/queue/play", body: ["queue_item_id", "zone?"]),
        Route(.search, .get, "/search", query: ["q", "limit?"], result: "SearchResult"),
        Route(.browse, .post, "/browse",
              body: ["hierarchy", "item_key?", "session_key?", "input?", "offset?", "count?"], result: "BrowsePage"),
        Route(.play, .post, "/play",
              body: ["query?", "item_key?", "session_key?", "hierarchy?", "action", "zone?", "artist?", "kind?"], result: "PlayResult"),
        Route(.playlists, .get, "/playlists", query: ["limit?"], result: "PlaylistsPage"),
        // `{key}` is ONE percent-encoded path segment (image keys may contain
        // characters such as `/`; clients encode, the server decodes). The
        // server applies the default limits (queue 100, search 10) when
        // `limit` is absent.
        Route(.image, .get, "/image/{key}", query: ["w?", "h?", "format?"], result: "bytes"),
        Route(.librarySearch, .get, "/library/search", query: ["q", "types?", "limit?"], result: "LibrarySearchResult"),
        Route(.libraryArtist, .get, "/library/artist", query: ["name"], result: "LibraryArtistResult"),
        Route(.libraryAlbum, .get, "/library/album", query: ["title", "artist?"], result: "LibraryAlbumResult"),
        Route(.libraryAlbumTracks, .get, "/library/album-tracks",
              query: ["title", "artist?", "image_key?"], result: "AlbumTracksResult"),
        Route(.libraryRandom, .get, "/library/random", query: ["limit?"], result: "LibraryTracks"),
        Route(.libraryStats, .get, "/library/stats", result: "LibraryStats"),
        Route(.libraryRebuild, .post, "/library/rebuild", result: "LibraryRebuildStarted", successStatus: 202),
        Route(.libraryRebuildStatus, .get, "/library/rebuild", result: "LibraryRebuildStatus"),
        Route(.historyRecent, .get, "/history/recent", query: ["window?", "zone?", "limit?"], result: "HistoryEvents"),
        Route(.historyToday, .get, "/history/today", result: "HistoryEvents"),
        Route(.historyArtist, .get, "/history/artist", query: ["artist", "limit?"], result: "HistoryEvents"),
        Route(.historyAlbum, .get, "/history/album", query: ["album", "limit?"], result: "HistoryEvents"),
        Route(.historyLast, .get, "/history/last", query: ["track?", "album?"], result: "HistoryLastResult"),
        Route(.mood, .get, "/moods/{name}", result: "MoodText"),
        Route(.listensTop, .get, "/listens/top", query: ["type", "period?", "limit?", "source?"], result: "ListensTop"),
        Route(.listensRecent, .get, "/listens/recent", query: ["limit?", "source?"], result: "ListensRecent"),
        Route(.listensLoved, .get, "/listens/loved", query: ["limit?", "source?"], result: "ListensLoved"),
        Route(.listensNow, .get, "/listens/now", query: ["source?"], result: "ListensNow"),
        Route(.hqStatus, .get, "/hqplayer/status", result: "HQStatusInfo"),
        Route(.hqInfo, .get, "/hqplayer/info", result: "HQInfoResult"),
        Route(.hqProfiles, .get, "/hqplayer/profiles", result: "HQProfiles"),
        Route(.hqList, .get, "/hqplayer/list/{kind}", result: "HQListResult",
              constraints: ["kind": Set(HQListKind.allCases.map(\.rawValue))]),
        Route(.hqApplyProfile, .post, "/hqplayer/apply-profile", body: ["name"]),
        Route(.hqSet, .post, "/hqplayer/{setting}", body: ["value"],
              constraints: ["setting": Set(HQSetting.allCases.map(\.rawValue))]),
        Route(.hqTransport, .post, "/hqplayer/{command}",
              constraints: ["command": Set(HQTransportCommand.allCases.map(\.rawValue))]),
        Route(.hqSeek, .post, "/hqplayer/seek", body: ["seconds"]),
        Route(.ask, .post, "/ask", body: ["text", "zone?"], result: "AskResult"),
        Route(.askConfirm, .post, "/ask/confirm", body: ["id", "choice"], result: "AskResult"),
        Route(nil, .get, "/events", result: "HubEvent stream (WebSocket)"),
    ]

    /// Resolution rule (the server uses this; nothing else dispatches):
    /// 1. `path` may carry the `/v1` prefix and a query string; both are ignored.
    /// 2. Routes with no wildcard (literals such as `/hqplayer/seek`) are tried first.
    /// 3. Then wildcard routes, where a `{param}` segment matches exactly one
    ///    non-empty segment and, if the route has a constraint for it, only a
    ///    value in that set (so `/hqplayer/volume` is `hqSet`, `/hqplayer/pause`
    ///    is `hqTransport`, `/hqplayer/bogus` is nil).
    /// 4. Params are percent-decoded. A path that exists under another verb
    ///    is still nil here (the server decides 404 vs 405).
    public static func match(verb: HTTPVerb, path: String) -> (route: Route, params: [String: String])? {
        var p = path
        if let q = p.firstIndex(of: "?") { p = String(p[..<q]) }
        if p == prefix || p.hasPrefix(prefix + "/") { p = String(p.dropFirst(prefix.count)) }
        let parts = p.split(separator: "/", omittingEmptySubsequences: false).dropFirst().map(String.init)
        guard !parts.contains("") else { return nil }

        for literalPass in [true, false] {
            for route in all where route.verb == verb && route.isLiteral == literalPass {
                let segs = route.segments
                guard segs.count == parts.count else { continue }
                var params: [String: String] = [:]
                var ok = true
                for (seg, part) in zip(segs, parts) {
                    if seg.hasPrefix("{") && seg.hasSuffix("}") {
                        let name = String(seg.dropFirst().dropLast())
                        let value = part.removingPercentEncoding ?? part
                        if let allowed = route.constraints[name], !allowed.contains(value) { ok = false; break }
                        params[name] = value
                    } else if seg != part {
                        ok = false; break
                    }
                }
                if ok { return (route, params) }
            }
        }
        return nil
    }
}
