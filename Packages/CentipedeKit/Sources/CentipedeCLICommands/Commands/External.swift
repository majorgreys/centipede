import ArgumentParser
import Foundation
import CentipedeHub

struct Lastfm: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "lastfm",
        abstract: "Top artists/albums/tracks (or recent/loved) for the configured Last.fm user.",
        discussion: """
            The app reads credentials from ~/.config/centipede/lastfm.json
            ({\"apiKey\": \"...\", \"username\": \"...\"}).
            """
    )

    @Option(name: .customLong("kind"), help: "What to summarize: artists | albums | tracks | recent | loved.")
    var kind: String

    @Option(name: .customLong("window"), help: "Time window (ignored for recent/loved): 7day | 1month | 3month | 6month | 12month | overall. Default 3month.")
    var window: String = "3month"

    @Option(name: .customLong("limit"), help: "Max items to return (default 50, max 200).")
    var limit: Int = 50

    func run() async throws {
        guard let k = LastFMKind(rawValue: kind) else {
            throw CLIError.message("Unknown kind '\(kind)'. Allowed: artists, albums, tracks, recent, loved")
        }
        let n = max(1, min(200, limit))
        printJSON(try await hubClient().lastfm(kind: k, window: window, limit: n))
    }
}

struct Mood: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mood",
        abstract: "Print the prompt from a named mood file (~/.config/centipede/moods/<name>.md)."
    )

    @Argument(help: "Name of the mood (filename without .md extension).")
    var name: String

    func run() async throws {
        // The MCP tool returns {"prompt": "..."}; CLI prints raw text so
        // shell pipelines (`centipede mood late-night | claude`)
        // work without further parsing.
        emit(try await hubClient().mood(name: name).prompt)
    }
}
