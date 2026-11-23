import ArgumentParser
import Foundation
import CentipedeHub
import CentipedeHubClient

// Local-library commands. The hub reads its SQLite cache (library.db,
// populated by library walks); the existing `browse` / `search` commands live
// against Roon's live browse hierarchies, `library` is the offline mirror.
struct Library: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "library",
        abstract: "Query the local library cache.",
        subcommands: [
            LibrarySearch.self,
            LibraryArtist.self,
            LibraryAlbum.self,
            LibraryRandom.self,
            LibraryStats.self,
            LibraryRebuild.self,
            LibraryAlbumTracks.self,
        ]
    )
}

struct LibrarySearch: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "search",
        abstract: "Local-first search across cached artists / albums / tracks."
    )

    @Argument(help: "Substring to match (case-insensitive).")
    var query: String

    @Option(
        name: .customLong("types"),
        help: "Comma-separated subset of result types: artist,album,track. Default: all."
    )
    var types: String?

    @Option(name: .customLong("limit"), help: "Max items per type (default 25).")
    var limit: Int = 25

    func run() async throws {
        let allTypes: Set<String> = ["artist", "album", "track"]
        var selected: [String]?
        if let raw = types {
            let parts = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            let requested = Set(parts).intersection(allTypes)
            // Nothing valid asked for means all, as before.
            if !requested.isEmpty { selected = requested.sorted() }
        }
        printJSON(try await hubClient().librarySearch(query: query, types: selected, limit: limit))
    }
}

struct LibraryArtist: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "artist",
        abstract: "Fuzzy artist lookup; returns the matched artist + their cached albums (year DESC)."
    )

    @Argument(help: "Artist name (case-insensitive substring).")
    var name: String

    func run() async throws {
        printJSON(try await hubClient().libraryArtist(name: name))
    }
}

struct LibraryAlbum: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "album",
        abstract: "Album lookup; returns the matched album + its cached tracks."
    )

    @Argument(help: "Album title (case-insensitive substring).")
    var title: String

    @Option(name: .customLong("artist"), help: "Optional artist filter to disambiguate same-title albums.")
    var artist: String?

    func run() async throws {
        printJSON(try await hubClient().libraryAlbum(title: title, artist: artist))
    }
}

struct LibraryRandom: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "random",
        abstract: "Return random tracks from the cache. Genre / year-range / played-before filters are not implemented yet."
    )

    @Option(name: .customLong("limit"), help: "Max tracks to return (default 1).")
    var limit: Int = 1

    func run() async throws {
        printJSON(try await hubClient().libraryRandom(limit: max(1, limit)))
    }
}

struct LibraryStats: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "stats",
        abstract: "Print counts + last-walk timestamp + db size from the local library cache."
    )

    func run() async throws {
        printJSON(try await hubClient().libraryStats())
    }
}

struct LibraryRebuild: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "rebuild",
        abstract: "Walk the entire Roon library and refresh the local cache. Prints progress to stderr, then the final status as JSON."
    )

    func run() async throws {
        let client = try hubClient()
        _ = try await client.libraryRebuild()
        // The walk runs inside the hub; poll until it stops running. One
        // progress line per poll on stderr keeps stdout clean for the result.
        var status = try await client.libraryRebuildStatus()
        while status.status == .running {
            warn("[walk] artists=\(status.artists) albums=\(status.albums) tracks=\(status.tracks)")
            try await Task.sleep(for: CLIRuntime.rebuildPollInterval)
            status = try await client.libraryRebuildStatus()
        }
        printJSON(status)
        // `failed`, or back to `idle` with an error (the hub cancelled the walk).
        if status.status == .failed || status.error != nil {
            throw HubClientError.hub(HubError(.upstreamError, "library rebuild failed: \(status.error ?? "unknown error")"))
        }
    }
}

/// Read-only: searches Roon (not the local cache) and prints an album's
/// ordered track list. Never plays or queues anything.
struct LibraryAlbumTracks: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "album-tracks",
        abstract: "Look up an album's track list over Roon's browse API (read-only)."
    )

    @Argument(help: "Album title.")
    var title: String

    @Option(name: .customLong("artist"), help: "Artist name, used to disambiguate when no --image-key is given.")
    var artist: String?

    @Option(name: .customLong("image-key"), help: "Image key of the album (from now-playing's image_key). Preferred match.")
    var imageKey: String?

    func run() async throws {
        printJSON(try await hubClient().libraryAlbumTracks(title: title, artist: artist, imageKey: imageKey))
    }
}
