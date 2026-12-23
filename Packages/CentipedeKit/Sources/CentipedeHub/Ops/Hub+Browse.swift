import Foundation
import RoonKit

// Search, browse, play and playlists. The hub is the only Roon client, so
// Roon's browse sessions live in its one `RoonClient`: a `session_key`
// returned by one call is valid in the next, whichever client makes it.

extension Hub {
    static let defaultSearchLimit = 10
    static let defaultBrowseCount = 100

    public func search(_ query: String, limit: Int) async throws -> SearchResult {
        guard !query.isEmpty else { throw HubError(.badRequest, "query must not be empty") }
        let r = try await browseUpstream("Search failed") {
            try await roon.search(query: query, limitPerCategory: limit)
        }
        return SearchResult(
            topLevel: r.topLevel.map(Self.itemInfo),
            artists: r.artists.map(Self.itemInfo),
            albums: r.albums.map(Self.itemInfo),
            tracks: r.tracks.map(Self.itemInfo)
        )
    }

    public func browse(_ request: BrowseRequest) async throws -> BrowsePage {
        let r = try await browseUpstream("browse failed") {
            try await roon.browseLibrary(
                hierarchy: request.hierarchy,
                itemKey: request.itemKey,
                sessionKey: request.sessionKey,
                limit: request.count ?? Self.defaultBrowseCount
            )
        }
        return BrowsePage(items: r.items.map(Self.itemInfo), sessionKey: r.sessionKey,
                          listTitle: r.listTitle, listLevel: r.listLevel)
    }

    public func playlists(limit: Int) async throws -> PlaylistsPage {
        let r = try await browseUpstream("playlists failed") {
            try await roon.browseLibrary(hierarchy: "playlists", itemKey: nil, sessionKey: nil,
                                         limit: limit)
        }
        return PlaylistsPage(playlists: r.items.map(Self.itemInfo), sessionKey: r.sessionKey)
    }

    /// `query` searches and plays the best match (`{action, alternates,
    /// matched}`); `item_key` + `session_key` plays a browsed item
    /// (`{action}`).
    public func play(_ request: PlayRequest) async throws -> PlayResult {
        let action = Self.browseAction(request.action)
        if let query = request.query, !query.isEmpty {
            let match = try Self.playMatch(request)
            let zone = try resolveZone(request.zone).id
            let r = try await browseUpstream("Browse failed", query: query) {
                try await roon.searchAndPlay(query: query, zone: zone, action: action, match: match)
            }
            return PlayResult(action: r.action.displayName, search: .init(
                alternates: r.alternates.map(Self.itemInfo),
                matched: r.matchedItem.map(Self.itemInfo)
            ))
        }
        guard let itemKey = request.itemKey, let sessionKey = request.sessionKey else {
            throw HubError(.badRequest, "play needs either query, or item_key and session_key")
        }
        let zone = try resolveZone(request.zone).id
        let r = try await browseUpstream("play failed") {
            try await roon.playByItemKey(itemKey: itemKey, sessionKey: sessionKey,
                                         hierarchy: request.hierarchy ?? "browse",
                                         zone: zone, action: action)
        }
        return PlayResult(action: r.action.displayName)
    }

    /// The `PlayMatch` for a search-and-play's `kind` and `artist`, or nil
    /// when neither is set. An unknown kind, or an artist without a kind, is
    /// a 400.
    static func playMatch(_ request: PlayRequest) throws -> PlayMatch? {
        let artist = request.artist?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasArtist = !(artist ?? "").isEmpty
        guard let rawKind = request.kind else {
            if hasArtist { throw HubError(.badRequest, "artist needs kind (track, album or artist)") }
            return nil
        }
        guard let kind = PlayKind(rawValue: rawKind) else {
            throw HubError(.badRequest, "kind must be track, album or artist")
        }
        let matchKind: PlayMatch.Kind
        switch kind {
        case .track: matchKind = .track
        case .album: matchKind = .album
        case .artist: matchKind = .artist
        }
        return PlayMatch(kind: matchKind, artist: hasArtist ? artist : nil)
    }

    // MARK: mapping

    static func itemInfo(_ i: BrowseItem) -> BrowseItemInfo {
        BrowseItemInfo(title: i.title, subtitle: i.subtitle, imageKey: i.imageKey,
                       itemKey: i.itemKey, hint: i.hint?.rawValue)
    }

    static func browseAction(_ a: PlayAction) -> BrowseAction {
        switch a {
        case .playNow: return .playNow
        case .queueNext: return .queueNext
        case .addToQueue: return .addToQueue
        case .startRadio: return .startRadio
        }
    }

    /// Runs a browse call, mapping RoonKit's `BrowseError`s to the messages
    /// today's CLI/MCP print: no match is `not_found`, an unavailable action
    /// `bad_request`, anything else `upstream_error` prefixed with `failure`.
    private func browseUpstream<T>(_ failure: String, query: String? = nil, _ op: () async throws -> T) async throws -> T {
        do {
            return try await roonCall(op)
        } catch let e as HubError {
            throw e
        } catch BrowseError.noResults where query != nil {
            throw HubError(.notFound, "No results for query '\(query!)'.")
        } catch let BrowseError.noMatchingItem(kind, artist) where query != nil {
            let by = artist.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
            throw HubError(.notFound, "No \(kind.rawValue) \u{201C}\(query!)\u{201D}\(by.map { " by \($0)" } ?? "") in Roon")
        } catch BrowseError.noPlayableMatch where query != nil {
            throw HubError(.notFound, "No playable match found for query '\(query!)'.")
        } catch let BrowseError.actionNotAvailable(requested, available) {
            let names = available.map(\.displayName).joined(separator: ", ")
            throw HubError(.badRequest, "Action '\(requested.displayName)' not available for matched item. Available: \(names.isEmpty ? "(none)" : names)")
        } catch {
            throw HubError(.upstreamError, "\(failure): \(error.localizedDescription)")
        }
    }
}
