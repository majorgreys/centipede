import ArgumentParser
import Foundation
import CentipedeHub

// Library discovery commands: search, play (search-and-play), and the
// browse / playlists pair that Roon's browse hierarchies hang off of.
// `play-browse` (the third leg of the browse triplet) lives under the
// `queue` group as `queue play-browse`.

struct Search: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "search",
        abstract: "Search Roon for artists / albums / tracks WITHOUT triggering playback."
    )

    @Argument(help: "What to search for. Artist, album, track, or any combination.")
    var query: String

    @Option(name: .customLong("limit"), help: "Max items per category (default 10).")
    var limit: Int = 10

    func run() async throws {
        printJSON(try await hubClient().search(query, limit: limit))
    }
}

struct PlayCmd: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "play",
        abstract: "Search Roon and start playback of the top match."
    )

    @Argument(help: "What to play, e.g. 'Big Thief', 'Kid A', 'Dreams Fleetwood Mac'.")
    var query: String

    @Option(name: .customLong("zone-id"), help: "Zone id. Defaults to selected zone.")
    var zoneId: String?

    @Option(name: .customLong("action"), help: "Action: play_now | queue_next | add_to_queue | start_radio. Default play_now.")
    var action: String = "play_now"

    @Option(name: .customLong("kind"), help: "Play only a match of this kind, or nothing: track | album | artist.")
    var kind: String?

    @Option(name: .customLong("artist"), help: "The artist the track or album must be by; needs --kind track, album or artist.")
    var artist: String?

    func validate() throws {
        if let kind, PlayKind(rawValue: kind) == nil {
            throw ValidationError("Invalid kind '\(kind)'. Allowed: track, album, artist.")
        }
        if PlayRequest.nonBlank(artist) != nil, kind == nil {
            throw ValidationError("--artist needs --kind track, album or artist.")
        }
    }

    func run() async throws {
        let act = try parsePlayAction(action)
        printJSON(try await hubClient().play(PlayRequest(query: query, action: act, zone: zoneId,
                                                         artist: PlayRequest.nonBlank(artist),
                                                         kind: kind.flatMap(PlayKind.init(rawValue:)))))
    }
}

struct Browse: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "browse",
        abstract: "Browse Roon's library hierarchies. Without --item-key, anchors at the top of the requested hierarchy."
    )

    @Option(name: .customLong("hierarchy"), help: "Roon hierarchy. Common: browse | playlists | internet_radio | genres.")
    var hierarchy: String = "browse"

    @Option(name: .customLong("item-key"), help: "Drill into an item from a previous browse response.")
    var itemKey: String?

    @Option(name: .customLong("session-key"), help: "Reuse a session_key from a previous response when drilling.")
    var sessionKey: String?

    @Option(name: .customLong("limit"), help: "Max items to return (default 100).")
    var limit: Int = 100

    func run() async throws {
        printJSON(try await hubClient().browse(BrowseRequest(
            hierarchy: hierarchy,
            itemKey: itemKey,
            sessionKey: sessionKey,
            count: limit
        )))
    }
}

struct Playlists: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "playlists",
        abstract: "Convenience: return saved Roon playlists. Equivalent to `browse --hierarchy playlists`."
    )

    @Option(name: .customLong("limit"), help: "Max playlists to return (default 100).")
    var limit: Int = 100

    func run() async throws {
        printJSON(try await hubClient().playlists(limit: limit))
    }
}

// MARK: - shared

/// The public `play_now | queue_next | add_to_queue | start_radio` strings.
func parsePlayAction(_ raw: String) throws -> PlayAction {
    guard let action = PlayAction(rawValue: raw) else {
        throw CLIError.message("Invalid action '\(raw)'. Allowed: play_now, queue_next, add_to_queue, start_radio.")
    }
    return action
}
