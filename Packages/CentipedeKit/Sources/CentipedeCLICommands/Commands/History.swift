import ArgumentParser
import Foundation
import CentipedeHub

struct History: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "history",
        abstract: "Query the local listening history.",
        subcommands: [
            HistoryRecent.self,
            HistoryArtist.self,
            HistoryAlbum.self,
            HistoryToday.self,
            HistoryLast.self,
        ]
    )
}

struct HistoryRecent: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "recent",
        abstract: "Recent track-change events. Newest first."
    )

    @Option(name: .customLong("window"), help: "Time window: 1h | 1d | 7d | 30d. Default 1d.")
    var window: String = "1d"

    @Option(name: .customLong("zone-id"), help: "Filter to a single zone id.")
    var zoneId: String?

    @Option(name: .customLong("limit"), help: "Max events to return (default 100).")
    var limit: Int = 100

    func run() async throws {
        printJSON(try await hubClient().historyRecent(window: window, zone: zoneId, limit: limit))
    }
}

struct HistoryArtist: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "artist",
        abstract: "History events for an artist (case-insensitive substring match)."
    )

    @Argument(help: "Artist name to match.")
    var artist: String

    @Option(name: .customLong("limit"), help: "Max events to return (default 100).")
    var limit: Int = 100

    func run() async throws {
        printJSON(try await hubClient().historyArtist(artist, limit: limit))
    }
}

struct HistoryAlbum: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "album",
        abstract: "History events for an album (case-insensitive substring match)."
    )

    @Argument(help: "Album name to match.")
    var album: String

    @Option(name: .customLong("limit"), help: "Max events to return (default 100).")
    var limit: Int = 100

    func run() async throws {
        printJSON(try await hubClient().historyAlbum(album, limit: limit))
    }
}

struct HistoryToday: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "today",
        abstract: "All track-change events from the last 24 hours."
    )

    func run() async throws {
        printJSON(try await hubClient().historyToday())
    }
}

struct HistoryLast: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "last",
        abstract: "Most-recent history event matching a track or album substring."
    )

    @Option(name: .customLong("track"), help: "Track title (case-insensitive substring).")
    var track: String?

    @Option(name: .customLong("album"), help: "Album name (case-insensitive substring).")
    var album: String?

    func run() async throws {
        if (track?.isEmpty ?? true) && (album?.isEmpty ?? true) {
            throw CLIError.message("At least one of --track or --album is required.")
        }
        printJSON(try await hubClient().historyLast(track: track, album: album))
    }
}
