import Foundation
import CentipedeCore
import CentipedeHub

private let limitSchema = { (text: String) in property("integer", text) }
private let actionValues = ["play_now", "queue_next", "add_to_queue", "start_radio"]

private func nonEmpty(_ args: [String: JSONValue], _ name: String) -> String? {
    guard let s = args[name]?.stringValue, !s.isEmpty else { return nil }
    return s
}

/// A history tool that takes one required, non-empty string and a limit.
private func historyTool(
    _ name: String, _ description: String, key: String, keyDescription: String,
    _ fetch: @escaping @Sendable (any HubAPI, String, Int) async throws -> HistoryEvents
) -> ToolDefinition {
    ToolDefinition(
        name: name, description: description,
        inputSchema: objectSchema([
            key: property("string", keyDescription),
            "limit": limitSchema("Max events to return (default 100)."),
        ], required: [key]),
        readOnly: true
    ) { args, env in
        guard let value = nonEmpty(args, key) else { return missing(key) }
        let limit = args["limit"]?.intValue.map { max(1, $0) } ?? 100
        return await withHub(env) { hub in .json(.object(try valueObject(try await fetch(hub, value, limit)))) }
    }
}

extension ToolCatalog {
    /// Moods, browse, search, play, history and the cached library.
    static let libraryTools: [ToolDefinition] = [
        ToolDefinition(
            name: "apply_mood",
            description: "Returns the prompt from a named mood file in ~/.config/centipede/moods/<name>.md that the model should follow to set the musical mood.",
            inputSchema: objectSchema(
                ["name": property("string", "Name of the mood (filename without .md extension).")], required: ["name"]),
            readOnly: true
        ) { args, env in
            guard let name = args["name"]?.stringValue else { return missing("name") }
            return await withHub(env) { hub in
                .json(.object(["prompt": .string(try await hub.mood(name: name).prompt)]))
            }
        },
        ToolDefinition(
            name: "browse_library",
            description: "Browse Roon's library hierarchies (Library, Genres, Composers, Playlists, Tags, Recently Added, Recently Played, Internet Radio, etc.). Without `item_key`, returns the top of the requested hierarchy. With `item_key` (from a previous browse_library response), drills in. Pass back the returned `session_key` on follow-up drill calls — Roon's item_keys expire if the session changes. Useful for 'list my playlists', 'what was recently added', 'browse jazz albums'.",
            inputSchema: objectSchema([
                "hierarchy": property("string", "Roon hierarchy. Common values: 'browse' (default — main library tree), 'playlists', 'internet_radio', 'genres'."),
                "item_key": property("string", "Optional. Drill into an item from a previous browse_library response."),
                "session_key": property("string", "Optional. Reuse a session_key from a previous response when drilling."),
                "limit": limitSchema("Max items to return (default 100)."),
            ]),
            readOnly: true
        ) { args, env in
            let request = BrowseRequest(
                hierarchy: args["hierarchy"]?.stringValue ?? "browse",
                itemKey: args["item_key"]?.stringValue,
                sessionKey: args["session_key"]?.stringValue,
                count: args["limit"]?.intValue ?? 100
            )
            return await withHub(env, "browse_library failed: ") { hub in
                .json(.object(try valueObject(try await hub.browse(request))))
            }
        },
        ToolDefinition(
            name: "play_browse_item",
            description: "Trigger playback for an item discovered via browse_library or list_playlists. Pass the item_key + session_key from the prior response. Reuses Roon's drill-and-play orchestrator with the correct hierarchy. Use this to play a specific playlist, album, or any browsed item without going through search.",
            inputSchema: objectSchema([
                "item_key": property("string", "Item key from a previous browse_library / list_playlists response."),
                "session_key": property("string", "Session key from the same prior response (Roon's item_keys are session-scoped)."),
                "hierarchy": property("string", "Roon hierarchy used in the original browse. Default 'browse' (matches list_playlists's effective hierarchy too)."),
                "zone_id": property("string", "Optional zone id. Defaults to selected zone."),
                "action": property("string", "Action to take. Defaults to play_now.", enumValues: actionValues),
            ], required: ["item_key", "session_key"]),
            readOnly: false
        ) { args, env in
            guard let itemKey = args["item_key"]?.stringValue else { return missing("item_key") }
            guard let sessionKey = args["session_key"]?.stringValue else { return missing("session_key") }
            let actionStr = args["action"]?.stringValue ?? "play_now"
            guard let action = PlayAction(rawValue: actionStr) else { return .failure(invalidAction(actionStr)) }
            let request = PlayRequest(
                itemKey: itemKey, sessionKey: sessionKey, hierarchy: args["hierarchy"]?.stringValue ?? "browse",
                action: action, zone: args["zone_id"]?.stringValue)
            return await withHub(env, "play_browse_item failed: ") { hub in
                .json(.object(["action": .string(try await hub.play(request).action)]))
            }
        },
        ToolDefinition(
            name: "list_playlists",
            description: "Convenience: returns the user's saved Roon playlists. Equivalent to browse_library(hierarchy: 'playlists').",
            inputSchema: objectSchema(["limit": limitSchema("Max playlists to return (default 100).")]),
            readOnly: true
        ) { args, env in
            let limit = args["limit"]?.intValue ?? 100
            return await withHub(env, "list_playlists failed: ") { hub in
                var f = try valueObject(try await hub.playlists(limit: limit))
                f["playlists"] = .array(stripKeys(f["playlists"], ["item_key", "hint"]))
                return .json(.object(f))
            }
        },
        ToolDefinition(
            name: "search",
            description: "Searches Roon and returns candidates split by category (artists, albums, tracks) WITHOUT triggering playback. Use this to disambiguate vague queries before calling `play` — for example, 'Clipse' may match both a sparse local entry and a streaming-catalog artist with the actual discography. Returns up to 10 items per category by default. The LLM should pick the right item then call `play` with a more specific query (album or track title) to actually start playback.",
            inputSchema: objectSchema([
                "query": property("string", "What to search for. Artist name, album title, track title, or any combination."),
                "limit": limitSchema("Max items per category (default 10)."),
            ], required: ["query"]),
            readOnly: true
        ) { args, env in
            guard let query = nonEmpty(args, "query") else { return missing("query") }
            let limit = args["limit"]?.intValue ?? 10
            return await withHub(env, "Search failed: ") { hub in
                var f = try valueObject(try await hub.search(query, limit: limit))
                for k in ["top_level", "artists", "albums", "tracks"] {
                    f[k] = .array(stripKeys(f[k], ["item_key", "hint"]))
                }
                return .json(.object(f))
            }
        },
        ToolDefinition(
            name: "play",
            description: "Searches Roon for a query (artist, album, track, or playlist) and starts playback in a zone. Walks Roon's browse search → drill-in → action sequence. For ambiguous queries (artist names without an album, sound-alike titles, queries needing recency or specificity), call `search` first to see candidates, then call `play` with a specific album or track title.",
            inputSchema: objectSchema([
                "query": property("string", "What to play, e.g. 'Big Thief', 'Kid A', 'Dreams Fleetwood Mac'."),
                "zone_id": property("string", "Optional Roon zone id. Defaults to the selected zone."),
                "action": property("string", "Which action to take on the matched item. Defaults to play_now.", enumValues: actionValues),
                "kind": property("string", "Optional. Play only a match of this kind (query is its exact title, or the artist's name), or nothing.", enumValues: PlayKind.allCases.map(\.rawValue)),
                "artist": property("string", "Optional, needs kind: the artist the track or album must be by."),
            ], required: ["query"]),
            readOnly: false
        ) { args, env in
            guard let query = nonEmpty(args, "query") else { return missing("query") }
            let actionStr = args["action"]?.stringValue ?? "play_now"
            guard let action = PlayAction(rawValue: actionStr) else { return .failure(invalidAction(actionStr)) }
            // A blank kind or artist counts as absent.
            var kind: PlayKind?
            if let raw = PlayRequest.nonBlank(args["kind"]?.stringValue) {
                guard let k = PlayKind(rawValue: raw) else {
                    return .failure("Invalid kind '\(raw)'. Allowed: track, album, artist.")
                }
                kind = k
            }
            let request = PlayRequest(query: query, action: action, zone: args["zone_id"]?.stringValue,
                                      artist: PlayRequest.nonBlank(args["artist"]?.stringValue), kind: kind)
            return await withHub(env) { hub in
                let r = try await hub.play(request)
                let detail = try valueObject(r)
                var f: [String: JSONValue] = [
                    "action": .string(r.action),
                    "alternates": .array(stripKeys(detail["alternates"], ["item_key", "hint"])),
                    "matched": .null,
                ]
                if case .object(var m)? = detail["matched"] {
                    m["item_key"] = nil; m["hint"] = nil
                    f["matched"] = .object(m)
                }
                return .json(.object(f))
            }
        },
        ToolDefinition(
            name: "recent_history",
            description: "Returns recent track-change events from the local listening history at ~/.config/centipede/history.jsonl. Newest first.",
            inputSchema: objectSchema([
                "window": property("string", "Time window. Defaults to 1d.", enumValues: ["1h", "1d", "7d", "30d"]),
                "zone_id": property("string", "Optional zone id to filter by."),
                "limit": limitSchema("Max events to return (default 100)."),
            ]),
            readOnly: true
        ) { args, env in
            let window = args["window"]?.stringValue ?? "1d"
            let zone = args["zone_id"]?.stringValue
            let limit = args["limit"]?.intValue.map { max(1, $0) } ?? 100
            return await withHub(env) { hub in
                .json(.object(try valueObject(try await hub.historyRecent(window: window, zone: zone, limit: limit))))
            }
        },
        historyTool(
            "history_for_artist", "Returns history events for a given artist (case-insensitive substring match).",
            key: "artist", keyDescription: "Artist name (case-insensitive substring)."
        ) { hub, artist, limit in try await hub.historyArtist(artist, limit: limit) },
        historyTool(
            "history_for_album", "Returns history events for a given album (case-insensitive substring match).",
            key: "album", keyDescription: "Album name (case-insensitive substring)."
        ) { hub, album, limit in try await hub.historyAlbum(album, limit: limit) },
        ToolDefinition(
            name: "played_today",
            description: "Returns all track-change events from the last 24 hours.",
            inputSchema: objectSchema([:]),
            readOnly: true
        ) { _, env in
            await withHub(env) { hub in .json(.object(try valueObject(try await hub.historyToday()))) }
        },
        ToolDefinition(
            name: "last_played",
            description: "Returns the most-recent history event matching either track or album. Nil if never played locally.",
            inputSchema: objectSchema([
                "track": property("string", "Track title (case-insensitive substring)."),
                "album": property("string", "Album name (case-insensitive substring)."),
            ]),
            readOnly: true
        ) { args, env in
            let track = args["track"]?.stringValue
            let album = args["album"]?.stringValue
            if (track?.isEmpty ?? true) && (album?.isEmpty ?? true) {
                return .failure("At least one of 'track' or 'album' is required.")
            }
            return await withHub(env) { hub in
                .json(.object(try valueObject(try await hub.historyLast(track: track, album: album))))
            }
        },
        ToolDefinition(
            name: "library_search",
            description: "Local-first search across the cached Roon library (artists, albums, tracks). Returns JSON with `artists`, `albums`, `tracks` arrays. The cache is built incrementally by the initial library walk — until then this returns empty arrays even for queries that would hit Roon. Use the Roon-side `search` tool for live catalog queries that require streaming hits.",
            inputSchema: objectSchema([
                "query": property("string", "Substring to match (case-insensitive)."),
                "types": .object([
                    "type": .string("array"),
                    "items": .object([
                        "type": .string("string"),
                        "enum": .array([.string("artist"), .string("album"), .string("track")]),
                    ]),
                    "description": .string("Subset of result types to return. Defaults to all three."),
                ]),
                "limit": limitSchema("Max items per type (default 25)."),
            ], required: ["query"]),
            readOnly: true
        ) { args, env in
            guard let query = args["query"]?.stringValue else { return missing("query") }
            let types = args["types"]?.arrayValue?.compactMap { $0.stringValue }
            let limit = args["limit"]?.intValue ?? 25
            return await withHub(env, "library_search failed: ") { hub in
                .json(.object(try valueObject(try await hub.librarySearch(query: query, types: types, limit: limit))))
            }
        },
        ToolDefinition(
            name: "library_artist",
            description: "Fuzzy artist lookup against the cached library. Returns the best-matching artist plus their albums sorted year DESC (nulls last). Empty albums array if the artist has none cached yet.",
            inputSchema: objectSchema(
                ["name": property("string", "Artist name (case-insensitive substring).")], required: ["name"]),
            readOnly: true
        ) { args, env in
            guard let name = nonEmpty(args, "name") else { return missing("name") }
            return await withHub(env, "library_artist failed: ") { hub in
                .json(.object(try valueObject(try await hub.libraryArtist(name: name))))
            }
        },
        ToolDefinition(
            name: "library_album",
            description: "Album lookup against the cached library. Returns the best-matching album plus its tracks. Optional `artist` disambiguates same-title albums.",
            inputSchema: objectSchema([
                "title": property("string", "Album title (case-insensitive substring)."),
                "artist": property("string", "Optional artist filter (case-insensitive substring)."),
            ], required: ["title"]),
            readOnly: true
        ) { args, env in
            guard let title = nonEmpty(args, "title") else { return missing("title") }
            let artist = args["artist"]?.stringValue
            return await withHub(env, "library_album failed: ") { hub in
                .json(.object(try valueObject(try await hub.libraryAlbum(title: title, artist: artist))))
            }
        },
        ToolDefinition(
            name: "library_stats",
            description: "Returns counts of cached artists/albums/tracks plus the timestamp of the last full walk and the SQLite file size. Useful as a quick health check before deciding whether to invoke library_rebuild.",
            inputSchema: objectSchema([:]),
            readOnly: true
        ) { _, env in
            await withHub(env, "library_stats failed: ") { hub in .json(.object(try valueObject(try await hub.libraryStats()))) }
        },
        ToolDefinition(
            name: "library_rebuild",
            description: "Kicks off a full library walk in the background: the hub traverses Roon's browse hierarchy (Library → Artists → albums → tracks) and upserts each row into the local cache. Returns immediately with a session id; the walk continues asynchronously. Reruns are idempotent — existing rows refresh in place. Use library_stats afterwards to confirm completion.",
            inputSchema: objectSchema([:]),
            readOnly: false
        ) { _, env in
            await withHub(env) { hub in .json(.object(try valueObject(try await hub.libraryRebuild()))) }
        },
        ToolDefinition(
            name: "library_random",
            description: "Returns random tracks from the cached library. Useful for 'play me something' / surprise-me requests. Returns empty when the cache hasn't been populated yet. The `genre`, `year_range`, and `played_before` filters arrive in a later issue once the schema has the necessary columns; they are ignored today.",
            inputSchema: objectSchema(["limit": limitSchema("Max tracks to return (default 1).")]),
            readOnly: true
        ) { args, env in
            let limit = max(1, args["limit"]?.intValue ?? 1)
            return await withHub(env, "library_random failed: ") { hub in
                .json(.object(try valueObject(try await hub.libraryRandom(limit: limit))))
            }
        },
    ]
}
