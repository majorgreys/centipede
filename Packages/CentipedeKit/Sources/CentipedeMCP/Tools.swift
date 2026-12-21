import Foundation
import MCP
import CentipedeCore
import CentipedeHub
import CentipedeHubClient

// MARK: - Tool Annotations

// Hints surfaced to MCP clients (Claude Code, Claude Desktop, others). Clients
// use these to render confirm-before-acting affordances. None of our tools are
// genuinely destructive (no library deletes, no irreversible mutation), so
// `destructiveHint` is `false` everywhere — but reads are clearly distinguishable
// from writes after this annotation pass.
private let readsOnly = Tool.Annotations(readOnlyHint: true,  destructiveHint: false)
private let modifies  = Tool.Annotations(readOnlyHint: false, destructiveHint: false)

// MARK: - Tool Definitions

/// Every tool, as `tools/list` shows it when everything is configured.
let allTools: [Tool] = baseTools + listensTools(sources: ListenSource.allCases)

/// What `tools/list` returns: the `listens_*` tools only when ListenBrainz or
/// Last.fm is configured, with `source` narrowed to the configured ones.
/// Computed per request, so a config added mid-session shows up on the
/// client's next fetch (the config watcher in main.swift prompts one).
func visibleTools(configDir: URL) -> [Tool] {
    let sources = configuredListenSources(in: configDir)
    return baseTools + (sources.isEmpty ? [] : listensTools(sources: sources))
}

private let listensScope = "Reads the user's scrobble service (ListenBrainz or Last.fm: every player they use), " +
    "not Roon's own history in Centipede (use recent_history / history_for_artist for that)."

/// The four `listens_*` tools with `source` limited to `sources`.
func listensTools(sources: [ListenSource]) -> [Tool] {
    let defaultNote = sources.count > 1
        ? "Default: \(sources[0].rawValue) (both are set up)."
        : "Default and only choice: \(sources[0].rawValue)."
    let source: Value = .object([
        "type": .string("string"),
        "enum": .array(sources.map { .string($0.rawValue) }),
        "description": .string("Which service to read. \(defaultNote)"),
    ])
    let limit: Value = .object([
        "type": .string("integer"),
        "description": .string("Max items to return (default 50, max 200)."),
    ])
    return [
        Tool(
            name: "listens_top",
            description: "Top artists, albums or tracks the user listened to over a period, with play counts. \(listensScope)",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "type": .object([
                        "type": .string("string"),
                        "enum": .array(ListensType.allCases.map { .string($0.rawValue) }),
                        "description": .string("What to rank."),
                    ]),
                    "period": .object([
                        "type": .string("string"),
                        "enum": .array(ListensPeriod.allCases.map { .string($0.rawValue) }),
                        "description": .string("Time window, default month. this_week, this_month and this_year are ListenBrainz only. " +
                                               "ListenBrainz may answer pending: true (stats not calculated yet) for short periods."),
                    ]),
                    "limit": limit,
                    "source": source,
                ]),
                "required": .array([.string("type")]),
            ]),
            annotations: readsOnly
        ),
        Tool(
            name: "listens_recent",
            description: "The user's most recent listens, newest first, with when each was played. \(listensScope)",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object(["limit": limit, "source": source]),
            ]),
            annotations: readsOnly
        ),
        Tool(
            name: "listens_loved",
            description: "Tracks the user has loved. \(listensScope)",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object(["limit": limit, "source": source]),
            ]),
            annotations: readsOnly
        ),
        Tool(
            name: "listens_now",
            description: "What the user's scrobble service shows as playing now, on any player (item is null when nothing is). " +
                "For Roon's own zones use now_playing. \(listensScope)",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object(["source": source]),
            ]),
            annotations: readsOnly
        ),
    ]
}

private let baseTools: [Tool] = [
    Tool(
        name: "now_playing",
        description: "Returns the currently playing track on the selected Roon zone.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([:]),
        ]),
        annotations: readsOnly
    ),
    Tool(
        name: "list_zones",
        description: "Lists all active Roon zones with their playback state.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([:]),
        ]),
        annotations: readsOnly
    ),
    Tool(
        name: "select_zone",
        description: "Selects a zone as the default for subsequent commands.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "zone_id": .object([
                    "type": .string("string"),
                    "description": .string("The Roon zone id to select."),
                ]),
            ]),
            "required": .array([.string("zone_id")]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "pause",
        description: "Pauses playback in the specified zone (or the selected zone).",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "zone_id": .object([
                    "type": .string("string"),
                    "description": .string("Optional zone id. Defaults to selected zone."),
                ]),
            ]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "resume",
        description: "Resumes playback in the specified zone (or the selected zone).",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "zone_id": .object([
                    "type": .string("string"),
                    "description": .string("Optional zone id. Defaults to selected zone."),
                ]),
            ]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "next",
        description: "Skips to the next track in the specified zone (or the selected zone).",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "zone_id": .object([
                    "type": .string("string"),
                    "description": .string("Optional zone id. Defaults to selected zone."),
                ]),
            ]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "previous",
        description: "Goes back to the previous track in the specified zone (or the selected zone).",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "zone_id": .object([
                    "type": .string("string"),
                    "description": .string("Optional zone id. Defaults to selected zone."),
                ]),
            ]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "set_volume",
        description: "Sets the volume for an output (or the selected zone's first output).",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "value": .object([
                    "type": .string("integer"),
                    "description": .string("Volume level as an integer."),
                ]),
                "output_id": .object([
                    "type": .string("string"),
                    "description": .string("Optional output id. Defaults to the selected zone's first output."),
                ]),
            ]),
            "required": .array([.string("value")]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "mute",
        description: "Mute or unmute an output. Specify output_id or it defaults to the selected zone's first output.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "muted": .object([
                    "type": .string("boolean"),
                    "description": .string("True to mute, false to unmute."),
                ]),
                "output_id": .object([
                    "type": .string("string"),
                    "description": .string("Optional output id. Defaults to the selected zone's first output."),
                ]),
            ]),
            "required": .array([.string("muted")]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "set_repeat",
        description: "Set the repeat mode for a zone. Modes: 'off' (no repeat), 'one' (loop the current track), 'all' (loop the queue).",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "mode": .object([
                    "type": .string("string"),
                    "enum": .array([.string("off"), .string("one"), .string("all")]),
                    "description": .string("Repeat mode."),
                ]),
                "zone_id": .object([
                    "type": .string("string"),
                    "description": .string("Optional zone id. Defaults to selected zone."),
                ]),
            ]),
            "required": .array([.string("mode")]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "set_shuffle",
        description: "Enable or disable shuffle for a zone.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "enabled": .object([
                    "type": .string("boolean"),
                    "description": .string("True to enable shuffle, false to disable."),
                ]),
                "zone_id": .object([
                    "type": .string("string"),
                    "description": .string("Optional zone id. Defaults to selected zone."),
                ]),
            ]),
            "required": .array([.string("enabled")]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "set_auto_radio",
        description: "Enable or disable Roon Radio for a zone. When enabled, Roon extends an empty queue with similar tracks. Disable to stop adding tracks after the queue ends.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "enabled": .object([
                    "type": .string("boolean"),
                    "description": .string("True to enable Roon Radio, false to disable."),
                ]),
                "zone_id": .object([
                    "type": .string("string"),
                    "description": .string("Optional zone id. Defaults to selected zone."),
                ]),
            ]),
            "required": .array([.string("enabled")]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "adjust_volume",
        description: "Adjust volume by a relative delta. Positive = louder, negative = quieter. Example: delta=-5 for 'turn it down a little'.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "delta": .object([
                    "type": .string("integer"),
                    "description": .string("Volume change. Positive louder, negative quieter. Typical step is 5."),
                ]),
                "output_id": .object([
                    "type": .string("string"),
                    "description": .string("Optional output id. Defaults to the selected zone's first output."),
                ]),
            ]),
            "required": .array([.string("delta")]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "seek",
        description: "Jump to a position (in seconds) in the current track.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "seconds": .object([
                    "type": .string("integer"),
                    "description": .string("Absolute position in seconds from track start."),
                ]),
                "zone_id": .object([
                    "type": .string("string"),
                    "description": .string("Optional zone id. Defaults to selected zone."),
                ]),
            ]),
            "required": .array([.string("seconds")]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "group_outputs",
        description: "Combine multiple outputs into a single synchronized zone for multi-room playback. Each output_id comes from list_zones (each zone's `outputs` array). After grouping, list_zones reflects the new combined zone.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "output_ids": .object([
                    "type": .string("array"),
                    "items": .object(["type": .string("string")]),
                    "description": .string("Output ids to combine. Get them from list_zones."),
                ]),
            ]),
            "required": .array([.string("output_ids")]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "ungroup_outputs",
        description: "Split the named outputs back into separate zones. Inverse of group_outputs.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "output_ids": .object([
                    "type": .string("array"),
                    "items": .object(["type": .string("string")]),
                    "description": .string("Output ids to ungroup."),
                ]),
            ]),
            "required": .array([.string("output_ids")]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "transfer_zone",
        description: "Move playback (queue + position + state) from one zone to another. The source zone stops; the destination zone starts where the source left off. Useful for 'move the music to the living room'.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "from_zone_id": .object([
                    "type": .string("string"),
                    "description": .string("Source zone to move playback FROM."),
                ]),
                "to_zone_id": .object([
                    "type": .string("string"),
                    "description": .string("Destination zone to move playback TO."),
                ]),
            ]),
            "required": .array([.string("from_zone_id"), .string("to_zone_id")]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "play_from_queue",
        description: "Jump to a specific item already in the queue. The queue_item_id comes from get_queue's items.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "queue_item_id": .object([
                    "type": .string("integer"),
                    "description": .string("Queue item ID returned by get_queue."),
                ]),
                "zone_id": .object([
                    "type": .string("string"),
                    "description": .string("Optional zone id. Defaults to selected zone."),
                ]),
            ]),
            "required": .array([.string("queue_item_id")]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "get_queue",
        description: "Returns the upcoming tracks in a zone's playback queue. Useful for 'what's next?' / 'how long until X?'.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "zone_id": .object([
                    "type": .string("string"),
                    "description": .string("Optional zone id. Defaults to selected zone."),
                ]),
                "limit": .object([
                    "type": .string("integer"),
                    "description": .string("Max queue items to return (default 100)."),
                ]),
            ]),
        ]),
        annotations: readsOnly
    ),
    Tool(
        name: "get_image",
        description: "Fetches album art as base64-encoded JPEG.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "image_key": .object([
                    "type": .string("string"),
                    "description": .string("The Roon image key from now_playing.image_key."),
                ]),
                "scale": .object([
                    "type": .string("string"),
                    "enum": .array([.string("small"), .string("medium"), .string("large")]),
                    "description": .string("Image size: small (120px), medium (240px), large (480px)."),
                ]),
            ]),
            "required": .array([.string("image_key"), .string("scale")]),
        ]),
        annotations: readsOnly
    ),
    Tool(
        name: "apply_mood",
        description: "Returns the prompt from a named mood file in ~/.config/centipede/moods/<name>.md that the model should follow to set the musical mood.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "name": .object([
                    "type": .string("string"),
                    "description": .string("Name of the mood (filename without .md extension)."),
                ]),
            ]),
            "required": .array([.string("name")]),
        ]),
        annotations: readsOnly
    ),
    Tool(
        name: "browse_library",
        description: "Browse Roon's library hierarchies (Library, Genres, Composers, Playlists, Tags, Recently Added, Recently Played, Internet Radio, etc.). Without `item_key`, returns the top of the requested hierarchy. With `item_key` (from a previous browse_library response), drills in. Pass back the returned `session_key` on follow-up drill calls — Roon's item_keys expire if the session changes. Useful for 'list my playlists', 'what was recently added', 'browse jazz albums'.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "hierarchy": .object([
                    "type": .string("string"),
                    "description": .string("Roon hierarchy. Common values: 'browse' (default — main library tree), 'playlists', 'internet_radio', 'genres'."),
                ]),
                "item_key": .object([
                    "type": .string("string"),
                    "description": .string("Optional. Drill into an item from a previous browse_library response."),
                ]),
                "session_key": .object([
                    "type": .string("string"),
                    "description": .string("Optional. Reuse a session_key from a previous response when drilling."),
                ]),
                "limit": .object([
                    "type": .string("integer"),
                    "description": .string("Max items to return (default 100)."),
                ]),
            ]),
        ]),
        annotations: readsOnly
    ),
    Tool(
        name: "play_browse_item",
        description: "Trigger playback for an item discovered via browse_library or list_playlists. Pass the item_key + session_key from the prior response. Reuses Roon's drill-and-play orchestrator with the correct hierarchy. Use this to play a specific playlist, album, or any browsed item without going through search.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "item_key": .object([
                    "type": .string("string"),
                    "description": .string("Item key from a previous browse_library / list_playlists response."),
                ]),
                "session_key": .object([
                    "type": .string("string"),
                    "description": .string("Session key from the same prior response (Roon's item_keys are session-scoped)."),
                ]),
                "hierarchy": .object([
                    "type": .string("string"),
                    "description": .string("Roon hierarchy used in the original browse. Default 'browse' (matches list_playlists's effective hierarchy too)."),
                ]),
                "zone_id": .object([
                    "type": .string("string"),
                    "description": .string("Optional zone id. Defaults to selected zone."),
                ]),
                "action": .object([
                    "type": .string("string"),
                    "enum": .array([
                        .string("play_now"),
                        .string("queue_next"),
                        .string("add_to_queue"),
                        .string("start_radio"),
                    ]),
                    "description": .string("Action to take. Defaults to play_now."),
                ]),
            ]),
            "required": .array([.string("item_key"), .string("session_key")]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "list_playlists",
        description: "Convenience: returns the user's saved Roon playlists. Equivalent to browse_library(hierarchy: 'playlists').",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "limit": .object([
                    "type": .string("integer"),
                    "description": .string("Max playlists to return (default 100)."),
                ]),
            ]),
        ]),
        annotations: readsOnly
    ),
    Tool(
        name: "search",
        description: "Searches Roon and returns candidates split by category (artists, albums, tracks) WITHOUT triggering playback. Use this to disambiguate vague queries before calling `play` — for example, 'Clipse' may match both a sparse local entry and a streaming-catalog artist with the actual discography. Returns up to 10 items per category by default. The LLM should pick the right item then call `play` with a more specific query (album or track title) to actually start playback.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "query": .object([
                    "type": .string("string"),
                    "description": .string("What to search for. Artist name, album title, track title, or any combination."),
                ]),
                "limit": .object([
                    "type": .string("integer"),
                    "description": .string("Max items per category (default 10)."),
                ]),
            ]),
            "required": .array([.string("query")]),
        ]),
        annotations: readsOnly
    ),
    Tool(
        name: "play",
        description: "Searches Roon for a query (artist, album, track, or playlist) and starts playback in a zone. Walks Roon's browse search → drill-in → action sequence. For ambiguous queries (artist names without an album, sound-alike titles, queries needing recency or specificity), call `search` first to see candidates, then call `play` with a specific album or track title.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "query": .object([
                    "type": .string("string"),
                    "description": .string("What to play, e.g. 'Big Thief', 'Kid A', 'Dreams Fleetwood Mac'."),
                ]),
                "zone_id": .object([
                    "type": .string("string"),
                    "description": .string("Optional Roon zone id. Defaults to the selected zone."),
                ]),
                "action": .object([
                    "type": .string("string"),
                    "enum": .array([
                        .string("play_now"),
                        .string("queue_next"),
                        .string("add_to_queue"),
                        .string("start_radio"),
                    ]),
                    "description": .string("Which action to take on the matched item. Defaults to play_now."),
                ]),
            ]),
            "required": .array([.string("query")]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "recent_history",
        description: "Returns recent track-change events from the local listening history at ~/.config/centipede/history.jsonl. Newest first.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "window": .object([
                    "type": .string("string"),
                    "enum": .array([.string("1h"), .string("1d"), .string("7d"), .string("30d")]),
                    "description": .string("Time window. Defaults to 1d."),
                ]),
                "zone_id": .object([
                    "type": .string("string"),
                    "description": .string("Optional zone id to filter by."),
                ]),
                "limit": .object([
                    "type": .string("integer"),
                    "description": .string("Max events to return (default 100)."),
                ]),
            ]),
        ]),
        annotations: readsOnly
    ),
    Tool(
        name: "history_for_artist",
        description: "Returns history events for a given artist (case-insensitive substring match).",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "artist": .object([
                    "type": .string("string"),
                    "description": .string("Artist name (case-insensitive substring)."),
                ]),
                "limit": .object([
                    "type": .string("integer"),
                    "description": .string("Max events to return (default 100)."),
                ]),
            ]),
            "required": .array([.string("artist")]),
        ]),
        annotations: readsOnly
    ),
    Tool(
        name: "history_for_album",
        description: "Returns history events for a given album (case-insensitive substring match).",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "album": .object([
                    "type": .string("string"),
                    "description": .string("Album name (case-insensitive substring)."),
                ]),
                "limit": .object([
                    "type": .string("integer"),
                    "description": .string("Max events to return (default 100)."),
                ]),
            ]),
            "required": .array([.string("album")]),
        ]),
        annotations: readsOnly
    ),
    Tool(
        name: "played_today",
        description: "Returns all track-change events from the last 24 hours.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([:]),
        ]),
        annotations: readsOnly
    ),
    Tool(
        name: "last_played",
        description: "Returns the most-recent history event matching either track or album. Nil if never played locally.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "track": .object([
                    "type": .string("string"),
                    "description": .string("Track title (case-insensitive substring)."),
                ]),
                "album": .object([
                    "type": .string("string"),
                    "description": .string("Album name (case-insensitive substring)."),
                ]),
            ]),
        ]),
        annotations: readsOnly
    ),
    Tool(
        name: "library_search",
        description: "Local-first search across the cached Roon library (artists, albums, tracks). Returns JSON with `artists`, `albums`, `tracks` arrays. The cache is built incrementally by the initial library walk — until then this returns empty arrays even for queries that would hit Roon. Use the Roon-side `search` tool for live catalog queries that require streaming hits.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "query": .object([
                    "type": .string("string"),
                    "description": .string("Substring to match (case-insensitive)."),
                ]),
                "types": .object([
                    "type": .string("array"),
                    "items": .object([
                        "type": .string("string"),
                        "enum": .array([.string("artist"), .string("album"), .string("track")]),
                    ]),
                    "description": .string("Subset of result types to return. Defaults to all three."),
                ]),
                "limit": .object([
                    "type": .string("integer"),
                    "description": .string("Max items per type (default 25)."),
                ]),
            ]),
            "required": .array([.string("query")]),
        ]),
        annotations: readsOnly
    ),
    Tool(
        name: "library_artist",
        description: "Fuzzy artist lookup against the cached library. Returns the best-matching artist plus their albums sorted year DESC (nulls last). Empty albums array if the artist has none cached yet.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "name": .object([
                    "type": .string("string"),
                    "description": .string("Artist name (case-insensitive substring)."),
                ]),
            ]),
            "required": .array([.string("name")]),
        ]),
        annotations: readsOnly
    ),
    Tool(
        name: "library_album",
        description: "Album lookup against the cached library. Returns the best-matching album plus its tracks. Optional `artist` disambiguates same-title albums.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "title": .object([
                    "type": .string("string"),
                    "description": .string("Album title (case-insensitive substring)."),
                ]),
                "artist": .object([
                    "type": .string("string"),
                    "description": .string("Optional artist filter (case-insensitive substring)."),
                ]),
            ]),
            "required": .array([.string("title")]),
        ]),
        annotations: readsOnly
    ),
    Tool(
        name: "library_stats",
        description: "Returns counts of cached artists/albums/tracks plus the timestamp of the last full walk and the SQLite file size. Useful as a quick health check before deciding whether to invoke library_rebuild.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([:]),
        ]),
        annotations: readsOnly
    ),
    Tool(
        name: "library_rebuild",
        description: "Kicks off a full library walk in the background: the hub traverses Roon's browse hierarchy (Library → Artists → albums → tracks) and upserts each row into the local cache. Returns immediately with a session id; the walk continues asynchronously. Reruns are idempotent — existing rows refresh in place. Use library_stats afterwards to confirm completion.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([:]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "library_random",
        description: "Returns random tracks from the cached library. Useful for 'play me something' / surprise-me requests. Returns empty when the cache hasn't been populated yet. The `genre`, `year_range`, and `played_before` filters arrive in a later issue once the schema has the necessary columns; they are ignored today.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "limit": .object([
                    "type": .string("integer"),
                    "description": .string("Max tracks to return (default 1)."),
                ]),
            ]),
        ]),
        annotations: readsOnly
    ),
    Tool(
        name: "hqplayer_status",
        description: "Returns HQPlayer's live state: active filter, shaping, mode, rate, bits, channels, transport state, position, length, volume.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([:]),
        ]),
        annotations: readsOnly
    ),
    Tool(
        name: "hqplayer_info",
        description: "Returns HQPlayer build info: engine, name, platform, product, version.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([:]),
        ]),
        annotations: readsOnly
    ),
    Tool(
        name: "hqplayer_apply_profile",
        description: "Apply a named HQPlayer profile from ~/.config/centipede/hqplayer.json. Replays the profile's filter / shaping / mode / rate / volume settings on the connected HQPlayer instance.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "name": .object([
                    "type": .string("string"),
                    "description": .string("Profile name (must exist in hqplayer.json profiles array)."),
                ]),
            ]),
            "required": .array([.string("name")]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "hqplayer_set_filter",
        description: "Set the upsampling filter on HQPlayer. Use hqplayer_list_filters to discover valid values.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "value": .object([
                    "type": .string("string"),
                    "description": .string("Filter value (from hqplayer_list_filters)."),
                ]),
            ]),
            "required": .array([.string("value")]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "hqplayer_set_shaping",
        description: "Set the noise shaper on HQPlayer. Use hqplayer_list_shapers to discover valid values.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "value": .object([
                    "type": .string("string"),
                    "description": .string("Shaper value (from hqplayer_list_shapers)."),
                ]),
            ]),
            "required": .array([.string("value")]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "hqplayer_set_rate",
        description: "Set the output sample rate (Hz) on HQPlayer. Use hqplayer_list_rates to discover valid values.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "value": .object([
                    "type": .string("integer"),
                    "description": .string("Sample rate in Hz (e.g. 705600, 768000, 11289600)."),
                ]),
            ]),
            "required": .array([.string("value")]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "hqplayer_set_mode",
        description: "Set the output mode (PCM, DSD, etc.) on HQPlayer. Use hqplayer_list_modes to discover valid values.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "value": .object([
                    "type": .string("string"),
                    "description": .string("Mode value (from hqplayer_list_modes)."),
                ]),
            ]),
            "required": .array([.string("value")]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "hqplayer_set_volume",
        description: "Set HQPlayer's master volume in dB (typically negative; 0 is unity).",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "db": .object([
                    "type": .string("number"),
                    "description": .string("Volume in decibels. 0 is unity; HQPlayer typically operates negative (e.g. -30)."),
                ]),
            ]),
            "required": .array([.string("db")]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "hqplayer_play",
        description: "Start playback on HQPlayer.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([:]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "hqplayer_pause",
        description: "Pause playback on HQPlayer.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([:]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "hqplayer_stop",
        description: "Stop playback on HQPlayer.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([:]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "hqplayer_next",
        description: "Skip to the next track on HQPlayer.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([:]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "hqplayer_previous",
        description: "Go back to the previous track on HQPlayer.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([:]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "hqplayer_seek",
        description: "Seek to an absolute position (in seconds) within the current HQPlayer track.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "seconds": .object([
                    "type": .string("integer"),
                    "description": .string("Absolute position in seconds from track start."),
                ]),
            ]),
            "required": .array([.string("seconds")]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "hqplayer_list_filters",
        description: "List the upsampling filters HQPlayer reports as available.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([:]),
        ]),
        annotations: readsOnly
    ),
    Tool(
        name: "hqplayer_list_shapers",
        description: "List the noise shapers HQPlayer reports as available.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([:]),
        ]),
        annotations: readsOnly
    ),
    Tool(
        name: "hqplayer_list_rates",
        description: "List the output sample rates (Hz) HQPlayer reports as available.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([:]),
        ]),
        annotations: readsOnly
    ),
    Tool(
        name: "hqplayer_list_modes",
        description: "List the output modes (PCM, DSD, etc.) HQPlayer reports as available.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([:]),
        ]),
        annotations: readsOnly
    ),
    Tool(
        name: "hqplayer_list_profiles",
        description: "List named HQPlayer profiles defined in ~/.config/centipede/hqplayer.json. Each profile bundles {filter, shaping, mode, rate, volumeLimit} for one-shot application via hqplayer_apply_profile.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([:]),
        ]),
        annotations: readsOnly
    ),
]

// MARK: - Tool Dispatch

/// Where the MCP finds `hub.json`. `CENTIPEDE_CONFIG` (the path of a
/// config.json, as before) moves the directory; tests pass `configDir`
/// straight to `dispatch`.
enum MCPRuntime {
    static let configDir: URL = {
        if let p = ProcessInfo.processInfo.environment["CENTIPEDE_CONFIG"], !p.isEmpty {
            return URL(fileURLWithPath: p).deletingLastPathComponent()
        }
        return CentipedePaths.configDir
    }()
}

/// Dispatches a `tools/call` to the embedded hub. A fresh `HubClient` is built
/// from `<configDir>/hub.json` for every call: the app mints a new token (and
/// may pick a new port) on each launch, so nothing is cached.
func dispatch(params: CallTool.Parameters, configDir: URL = MCPRuntime.configDir) async -> CallTool.Result {
    let args = params.arguments ?? [:]

    func err(_ message: String) -> CallTool.Result {
        .init(content: [.text(text: message, annotations: nil, _meta: nil)], isError: true)
    }
    func ok() -> CallTool.Result { jsonResult(["ok": true]) }

    /// Maps a hub failure to the one-line message the tools have always
    /// returned, with the tool's own prefix where it had one.
    func failure(_ error: Error, prefix: String? = nil) -> CallTool.Result {
        switch error {
        case HubClientError.notRunning:
            return err("Centipede isn't running (start the app).")
        case HubClientError.hub(let e):
            if e.message.hasPrefix("HQPlayer isn't configured") {
                return err("HQPlayer not configured. Set host in \(configDir.appendingPathComponent("hqplayer.json").path).")
            }
            if e.message == "no zones available" {
                return err("No zone available. Use select_zone or list_zones first.")
            }
            // The MCP prefix only ever fronted upstream failures; the hub
            // labels those itself, so drop its label before adding ours.
            guard e.code == .upstreamError, let prefix else { return err(e.message) }
            return err(prefix + stripHubLabel(e.message))
        default:
            return err(prefix.map { "\($0)\(error.localizedDescription)" } ?? error.localizedDescription)
        }
    }

    /// Builds the hub client now and runs `body`; any failure becomes an error result.
    func withHub(_ prefix: String? = nil, _ body: (HubClient) async throws -> CallTool.Result) async -> CallTool.Result {
        do {
            return try await body(try HubClient.fromConfig(configDir))
        } catch {
            return failure(error, prefix: prefix)
        }
    }

    /// Like `command`, for tools that default to the zone's first output.
    func outputCommand(output: String?, _ body: (HubClient) async throws -> Void) async -> CallTool.Result {
        await withHub { hub in
            do {
                try await body(hub); return ok()
            } catch HubClientError.hub(let e) where output == nil && e.code == .notFound
                && (e.message == "no zones available" || e.message.hasSuffix("has no outputs")) {
                return err("No output available. Specify output_id or select a zone.")
            }
        }
    }

    /// A tool whose result is just `{"ok": true}`.
    func command(_ prefix: String? = nil, _ body: (HubClient) async throws -> Void) async -> CallTool.Result {
        await withHub(prefix) { hub in try await body(hub); return ok() }
    }

    let zone = args["zone_id"]?.stringValue

    switch params.name {

    // MARK: zones
    case "now_playing":
        return await withHub { hub in
            do {
                return jsonResult(try valueObject(try await hub.nowPlaying(zone: nil)))
            } catch HubClientError.hub(let e) where e.code == .notFound && e.message == "no zones available" {
                return err("No zones available — Roon may not be playing anything.")
            }
        }

    case "list_zones":
        return await withHub { hub in
            let zones = try await hub.zones()
            let list: [Value] = try zones.map { z in
                var f = try valueObject(z)
                f["outputs"] = nil   // the tool has never listed outputs
                return .object(f)
            }
            return jsonText(.array(list))
        }

    case "select_zone":
        guard let id = args["zone_id"]?.stringValue else { return err("Missing required argument: zone_id") }
        return await command { try await $0.selectZone(id) }

    // MARK: transport
    case "pause":    return await command { try await $0.transport(.pause, zone: zone) }
    case "resume":   return await command { try await $0.transport(.play, zone: zone) }
    case "next":     return await command { try await $0.transport(.next, zone: zone) }
    case "previous": return await command { try await $0.transport(.previous, zone: zone) }

    case "set_volume":
        guard let v = args["value"]?.intValue else { return err("Missing required argument: value") }
        let output = args["output_id"]?.stringValue
        return await outputCommand(output: output) { try await $0.setVolume(.absolute(v), zone: nil, output: output) }

    case "adjust_volume":
        guard let d = args["delta"]?.intValue else { return err("Missing required argument: delta") }
        let output = args["output_id"]?.stringValue
        return await outputCommand(output: output) { try await $0.setVolume(.delta(d), zone: nil, output: output) }

    case "mute":
        guard let muted = args["muted"]?.boolValue else { return err("Missing required argument: muted") }
        let output = args["output_id"]?.stringValue
        return await outputCommand(output: output) { try await $0.setMute(muted, zone: nil, output: output) }

    case "set_repeat":
        guard let modeStr = args["mode"]?.stringValue else { return err("Missing required argument: mode") }
        guard let mode = RepeatMode(rawValue: modeStr) else { return err("Invalid mode '\(modeStr)'. Allowed: off, one, all.") }
        return await command { try await $0.setRepeat(mode, zone: zone) }

    case "set_shuffle":
        guard let on = args["enabled"]?.boolValue else { return err("Missing required argument: enabled") }
        return await command { try await $0.setShuffle(on, zone: zone) }

    case "set_auto_radio":
        guard let on = args["enabled"]?.boolValue else { return err("Missing required argument: enabled") }
        return await command { try await $0.setAutoRadio(on, zone: zone) }

    case "seek":
        guard let seconds = args["seconds"]?.intValue else { return err("Missing required argument: seconds") }
        return await command { try await $0.seek(seconds: seconds, zone: zone) }

    case "group_outputs", "ungroup_outputs":
        guard let arr = args["output_ids"]?.arrayValue, !arr.isEmpty else {
            return err("Missing required argument: output_ids (non-empty array)")
        }
        let ids = arr.compactMap { $0.stringValue }
        guard ids.count == arr.count else { return err("output_ids must be an array of strings") }
        let group = params.name == "group_outputs"
        return await command { hub in
            if group { try await hub.group(outputs: ids) } else { try await hub.ungroup(outputs: ids) }
        }

    case "transfer_zone":
        guard let from = args["from_zone_id"]?.stringValue else { return err("Missing required argument: from_zone_id") }
        guard let to = args["to_zone_id"]?.stringValue else { return err("Missing required argument: to_zone_id") }
        return await command { try await $0.transfer(from: from, to: to) }

    case "play_from_queue":
        guard let qid = args["queue_item_id"]?.intValue else { return err("Missing required argument: queue_item_id") }
        return await command { try await $0.playFromQueue(id: qid, zone: zone) }

    case "get_queue":
        let limit = args["limit"]?.intValue ?? 100
        return await withHub { hub in
            jsonResult(try valueObject(try await hub.queue(zone: zone, limit: limit)))
        }

    // MARK: images and moods
    case "get_image":
        guard let key = args["image_key"]?.stringValue else { return err("Missing required argument: image_key") }
        // Same pixel widths as `centipede image --scale`.
        let width: Int?
        switch args["scale"]?.stringValue {
        case "small": width = 120
        case "medium": width = 240
        case "large": width = nil
        default: return err("Missing or invalid argument: scale. Must be small, medium, or large.")
        }
        return await withHub("Failed to fetch image: ") { hub in
            let data = try await hub.image(key: key, width: width, height: nil, format: .jpeg)
            return jsonResult([
                "data_base64": .string(data.base64EncodedString(options: [])),
                "content_type": .string("image/jpeg"),
            ])
        }

    case "apply_mood":
        guard let name = args["name"]?.stringValue else { return err("Missing required argument: name") }
        return await withHub { hub in
            jsonResult(["prompt": .string(try await hub.mood(name: name).prompt)])
        }

    // MARK: browse, search, play
    case "browse_library":
        let request = BrowseRequest(
            hierarchy: args["hierarchy"]?.stringValue ?? "browse",
            itemKey: args["item_key"]?.stringValue,
            sessionKey: args["session_key"]?.stringValue,
            count: args["limit"]?.intValue ?? 100
        )
        return await withHub("browse_library failed: ") { hub in
            jsonResult(try valueObject(try await hub.browse(request)))
        }

    case "play_browse_item":
        guard let itemKey = args["item_key"]?.stringValue else { return err("Missing required argument: item_key") }
        guard let sessionKey = args["session_key"]?.stringValue else { return err("Missing required argument: session_key") }
        let actionStr = args["action"]?.stringValue ?? "play_now"
        guard let action = PlayAction(rawValue: actionStr) else { return err(invalidAction(actionStr)) }
        let request = PlayRequest(itemKey: itemKey, sessionKey: sessionKey,
                                  hierarchy: args["hierarchy"]?.stringValue ?? "browse", action: action, zone: zone)
        return await withHub("play_browse_item failed: ") { hub in
            jsonResult(["action": .string(try await hub.play(request).action)])
        }

    case "list_playlists":
        let limit = args["limit"]?.intValue ?? 100
        return await withHub("list_playlists failed: ") { hub in
            var f = try valueObject(try await hub.playlists(limit: limit))
            f["playlists"] = .array(stripKeys(f["playlists"], ["item_key", "hint"]))
            return jsonResult(f)
        }

    case "search":
        guard let query = args["query"]?.stringValue, !query.isEmpty else { return err("Missing required argument: query") }
        let limit = args["limit"]?.intValue ?? 10
        return await withHub("Search failed: ") { hub in
            var f = try valueObject(try await hub.search(query, limit: limit))
            for k in ["top_level", "artists", "albums", "tracks"] {
                f[k] = .array(stripKeys(f[k], ["item_key", "hint"]))
            }
            return jsonResult(f)
        }

    case "play":
        guard let query = args["query"]?.stringValue, !query.isEmpty else { return err("Missing required argument: query") }
        let actionStr = args["action"]?.stringValue ?? "play_now"
        guard let action = PlayAction(rawValue: actionStr) else { return err(invalidAction(actionStr)) }
        let request = PlayRequest(query: query, action: action, zone: zone)
        return await withHub { hub in
            let r = try await hub.play(request)
            let detail = try valueObject(r)
            var f: [String: Value] = [
                "action": .string(r.action),
                "alternates": .array(stripKeys(detail["alternates"], ["item_key", "hint"])),
                "matched": .null,
            ]
            if case .object(var m)? = detail["matched"] {
                m["item_key"] = nil; m["hint"] = nil
                f["matched"] = .object(m)
            }
            return jsonResult(f)
        }

    // MARK: listens
    case "listens_top", "listens_recent", "listens_loved", "listens_now":
        guard !configuredListenSources(in: configDir).isEmpty else {
            let hints = ListenSource.allCases.map { configDir.appendingPathComponent($0.configFile).path }
            return err("Listening stats aren't set up. Create \(hints[0]) ({\"username\": \"...\", \"token\": \"...\"}, token optional) " +
                       "or \(hints[1]) ({\"apiKey\": \"...\", \"username\": \"...\"}). The listens_* tools appear once " +
                       "the client refreshes its tool list (or restart the MCP server).")
        }
        struct BadArgument: Error { let message: String }
        func choice<T: RawRepresentable & CaseIterable>(_ name: String, _: T.Type) throws -> T? where T.RawValue == String {
            guard let raw = args[name]?.stringValue else { return nil }
            guard let v = T(rawValue: raw) else {
                let allowed = T.allCases.map(\.rawValue).joined(separator: ", ")
                throw BadArgument(message: "Unknown \(name) '\(raw)'. Allowed: \(allowed)")
            }
            return v
        }
        let source: ListenSource?
        let type: ListensType?
        let period: ListensPeriod
        do {
            source = try choice("source", ListenSource.self)
            type = try choice("type", ListensType.self)
            period = try choice("period", ListensPeriod.self) ?? .month
        } catch let e as BadArgument {
            return err(e.message)
        } catch {
            return err(error.localizedDescription)
        }
        let limit = args["limit"]?.intValue.map { max(1, min(200, $0)) } ?? 50
        switch params.name {
        case "listens_top":
            guard let type else { return err("Missing required argument: type") }
            return await withHub { hub in
                jsonResult(try valueObject(try await hub.listensTop(type: type, period: period, limit: limit, source: source)))
            }
        case "listens_recent":
            return await withHub { hub in
                jsonResult(try valueObject(try await hub.listensRecent(limit: limit, source: source)))
            }
        case "listens_loved":
            return await withHub { hub in
                jsonResult(try valueObject(try await hub.listensLoved(limit: limit, source: source)))
            }
        default:
            return await withHub { hub in
                jsonResult(try valueObject(try await hub.listensNow(source: source)))
            }
        }

    // MARK: history
    case "recent_history":
        let window = args["window"]?.stringValue ?? "1d"
        let limit = args["limit"]?.intValue.map { max(1, $0) } ?? 100
        return await withHub { hub in
            jsonResult(try valueObject(try await hub.historyRecent(window: window, zone: zone, limit: limit)))
        }

    case "history_for_artist":
        guard let artist = args["artist"]?.stringValue, !artist.isEmpty else { return err("Missing required argument: artist") }
        let limit = args["limit"]?.intValue.map { max(1, $0) } ?? 100
        return await withHub { hub in
            jsonResult(try valueObject(try await hub.historyArtist(artist, limit: limit)))
        }

    case "history_for_album":
        guard let album = args["album"]?.stringValue, !album.isEmpty else { return err("Missing required argument: album") }
        let limit = args["limit"]?.intValue.map { max(1, $0) } ?? 100
        return await withHub { hub in
            jsonResult(try valueObject(try await hub.historyAlbum(album, limit: limit)))
        }

    case "played_today":
        return await withHub { hub in jsonResult(try valueObject(try await hub.historyToday())) }

    case "last_played":
        let track = args["track"]?.stringValue
        let album = args["album"]?.stringValue
        if (track?.isEmpty ?? true) && (album?.isEmpty ?? true) {
            return err("At least one of 'track' or 'album' is required.")
        }
        return await withHub { hub in
            jsonResult(try valueObject(try await hub.historyLast(track: track, album: album)))
        }

    // MARK: library
    case "library_search":
        guard let query = args["query"]?.stringValue else { return err("Missing required argument: query") }
        let types = args["types"]?.arrayValue?.compactMap { $0.stringValue }
        let limit = args["limit"]?.intValue ?? 25
        return await withHub("library_search failed: ") { hub in
            jsonResult(try valueObject(try await hub.librarySearch(query: query, types: types, limit: limit)))
        }

    case "library_artist":
        guard let name = args["name"]?.stringValue, !name.isEmpty else { return err("Missing required argument: name") }
        return await withHub("library_artist failed: ") { hub in
            jsonResult(try valueObject(try await hub.libraryArtist(name: name)))
        }

    case "library_album":
        guard let title = args["title"]?.stringValue, !title.isEmpty else { return err("Missing required argument: title") }
        let artist = args["artist"]?.stringValue
        return await withHub("library_album failed: ") { hub in
            jsonResult(try valueObject(try await hub.libraryAlbum(title: title, artist: artist)))
        }

    case "library_stats":
        return await withHub("library_stats failed: ") { hub in jsonResult(try valueObject(try await hub.libraryStats())) }

    case "library_rebuild":
        return await withHub { hub in jsonResult(try valueObject(try await hub.libraryRebuild())) }

    case "library_random":
        let limit = max(1, args["limit"]?.intValue ?? 1)
        return await withHub("library_random failed: ") { hub in
            jsonResult(try valueObject(try await hub.libraryRandom(limit: limit)))
        }

    // MARK: HQPlayer
    case "hqplayer_status":
        return await withHub("HQPlayer status failed: ") { hub in jsonResult(try valueObject(try await hub.hqStatus())) }

    case "hqplayer_info":
        return await withHub("HQPlayer info failed: ") { hub in jsonResult(try valueObject(try await hub.hqInfo())) }

    case "hqplayer_apply_profile":
        guard let name = args["name"]?.stringValue, !name.isEmpty else { return err("Missing required argument: name") }
        return await command("Apply profile failed: ") { try await $0.hqApplyProfile(name) }

    case "hqplayer_set_filter":
        guard let v = args["value"]?.stringValue else { return err("Missing required argument: value") }
        return await command("Set filter failed: ") { try await $0.hqSet(.filter(v)) }

    case "hqplayer_set_shaping":
        guard let v = args["value"]?.stringValue else { return err("Missing required argument: value") }
        return await command("Set shaping failed: ") { try await $0.hqSet(.shaping(v)) }

    case "hqplayer_set_rate":
        guard let v = args["value"]?.intValue else { return err("Missing required argument: value (integer Hz)") }
        return await command("Set rate failed: ") { try await $0.hqSet(.rate(v)) }

    case "hqplayer_set_mode":
        guard let v = args["value"]?.stringValue else { return err("Missing required argument: value") }
        return await command("Set mode failed: ") { try await $0.hqSet(.mode(v)) }

    case "hqplayer_set_volume":
        guard let db = args["db"]?.doubleValue ?? args["db"]?.intValue.map(Double.init) else {
            return err("Missing required argument: db (number)")
        }
        return await command("Set volume failed: ") { try await $0.hqSet(.volume(db)) }

    case "hqplayer_play":     return await command("Play failed: ") { try await $0.hqTransport(.play) }
    case "hqplayer_pause":    return await command("Pause failed: ") { try await $0.hqTransport(.pause) }
    case "hqplayer_stop":     return await command("Stop failed: ") { try await $0.hqTransport(.stop) }
    case "hqplayer_next":     return await command("Next failed: ") { try await $0.hqTransport(.next) }
    case "hqplayer_previous": return await command("Previous failed: ") { try await $0.hqTransport(.previous) }

    case "hqplayer_seek":
        guard let seconds = args["seconds"]?.intValue else { return err("Missing required argument: seconds") }
        return await command("Seek failed: ") { try await $0.hqSeek(seconds) }

    case "hqplayer_list_filters":
        return await withHub("List filters failed: ") { hub in jsonResult(try valueObject(try await hub.hqList(.filters))) }
    case "hqplayer_list_shapers":
        return await withHub("List shapers failed: ") { hub in jsonResult(try valueObject(try await hub.hqList(.shapers))) }
    case "hqplayer_list_rates":
        return await withHub("List rates failed: ") { hub in jsonResult(try valueObject(try await hub.hqList(.rates))) }
    case "hqplayer_list_modes":
        return await withHub("List modes failed: ") { hub in jsonResult(try valueObject(try await hub.hqList(.modes))) }

    case "hqplayer_list_profiles":
        return await withHub("List profiles failed: ") { hub in jsonResult(try valueObject(try await hub.hqProfiles())) }

    default:
        return err("Unknown tool: \(params.name)")
    }
}

/// Removes the hub's own failure label ("Search failed: ", "browse failed: ",
/// "HQPlayer set filter failed: ", ...) from an upstream error message.
private func stripHubLabel(_ message: String) -> String {
    for label in ["Search failed: ", "Browse failed: ", "browse failed: ", "playlists failed: ",
                  "play failed: ", "library query failed: "] where message.hasPrefix(label) {
        return String(message.dropFirst(label.count))
    }
    if message.hasPrefix("HQPlayer "), let r = message.range(of: " failed: ") {
        return String(message[r.upperBound...])
    }
    return message
}

private func invalidAction(_ s: String) -> String {
    "Invalid action '\(s)'. Allowed: play_now, queue_next, add_to_queue, start_radio."
}

// MARK: - Helpers

/// A hub model as a `Value` object: its endpoint JSON (snake_case keys,
/// explicit nulls) decoded back, ready to be reshaped or printed.
private func valueObject<T: Encodable>(_ model: T) throws -> [String: Value] {
    do {
        let data = try HubJSON.encoder.encode(model)
        guard case .object(let o) = try JSONDecoder().decode(Value.self, from: data) else {
            throw HubClientError.hub(HubError(.upstreamError, "unexpected response from hub"))
        }
        return o
    } catch let e as HubClientError {
        throw e
    } catch {
        throw HubClientError.hub(HubError(.upstreamError, "unexpected response from hub"))
    }
}

/// `value` (an array of objects) with `keys` removed from each element.
private func stripKeys(_ value: Value?, _ keys: [String]) -> [Value] {
    (value?.arrayValue ?? []).map { item in
        guard case .object(var o) = item else { return item }
        for k in keys { o[k] = nil }
        return .object(o)
    }
}

/// Builds a `CallTool.Result` from a `[String: Value]` dictionary rendered as JSON text.
private func jsonResult(_ fields: [String: Value]) -> CallTool.Result {
    jsonText(.object(fields))
}

private func jsonText(_ value: Value) -> CallTool.Result {
    let json = try? JSONSerialization.data(withJSONObject: valueToAny(value), options: [.sortedKeys])
    let text = json.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    return .init(content: [.text(text: text, annotations: nil, _meta: nil)])
}

/// Recursively converts a `Value` to a Foundation JSON-compatible `Any`.
private func valueToAny(_ v: Value) -> Any {
    switch v {
    case .null:               return NSNull()
    case .bool(let b):        return b
    case .int(let i):         return i
    case .double(let d):      return d
    case .string(let s):      return s
    case .data(_, let d):     return d.base64EncodedString()
    case .array(let a):       return a.map { valueToAny($0) }
    case .object(let o):
        var dict: [String: Any] = [:]
        for (k, val) in o { dict[k] = valueToAny(val) }
        return dict
    }
}
