import ArgumentParser
import Foundation
import CentipedeHub

extension ListensType: ExpressibleByArgument {}
extension ListensPeriod: ExpressibleByArgument {}
extension ListenSource: ExpressibleByArgument {}

/// `centipede listens …`: the user's scrobble-service stats. Listed in
/// `--help` only when ListenBrainz or Last.fm is configured; typed anyway,
/// it runs and the hub's error says how to set one up.
struct Listens: ParsableCommand {
    // Computed, so `shouldDisplay` reads the config files at parse time.
    static var configuration: CommandConfiguration {
        CommandConfiguration(
            commandName: "listens",
            abstract: "Listening stats from ListenBrainz or Last.fm (your scrobble service, not Roon's history).",
            discussion: """
                Reads ~/.config/centipede/listenbrainz.json ({"username": "...", "token": "..."}, token optional)
                or lastfm.json ({"apiKey": "...", "username": "..."}). With both set up, ListenBrainz is the
                default; pick one with --source. `centipede history` is what Roon played through Centipede.
                """,
            shouldDisplay: !configuredListenSources(in: CLIRuntime.configDir).isEmpty,
            subcommands: [ListensTopCmd.self, ListensRecentCmd.self, ListensLovedCmd.self, ListensNowCmd.self]
        )
    }
}

/// `--source` and `--limit`, shared by the subcommands that take them.
struct ListensSourceOption: ParsableArguments {
    @Option(name: .customLong("source"), help: "listenbrainz | lastfm. Default: the configured one (ListenBrainz when both).")
    var source: ListenSource?
}

struct ListensLimitOption: ParsableArguments {
    @Option(name: .customLong("limit"), help: "Max items (default 50, max 200).")
    var limit: Int = 50

    var clamped: Int { max(1, min(200, limit)) }
}

struct ListensTopCmd: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "top",
        abstract: "Top artists, albums or tracks for a period."
    )

    @Option(name: .customLong("type"), help: "artists | albums | tracks.")
    var type: ListensType

    @Option(name: .customLong("period"),
            help: "week | month | quarter | half_year | year | all_time; ListenBrainz also this_week | this_month | this_year. Default month.")
    var period: ListensPeriod = .month

    @OptionGroup var limit: ListensLimitOption
    @OptionGroup var source: ListensSourceOption

    func run() async throws {
        printJSON(try await hubClient().listensTop(type: type, period: period, limit: limit.clamped, source: source.source))
    }
}

struct ListensRecentCmd: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "recent", abstract: "Recent listens, newest first.")

    @OptionGroup var limit: ListensLimitOption
    @OptionGroup var source: ListensSourceOption

    func run() async throws {
        printJSON(try await hubClient().listensRecent(limit: limit.clamped, source: source.source))
    }
}

struct ListensLovedCmd: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "loved", abstract: "Loved tracks.")

    @OptionGroup var limit: ListensLimitOption
    @OptionGroup var source: ListensSourceOption

    func run() async throws {
        printJSON(try await hubClient().listensLoved(limit: limit.clamped, source: source.source))
    }
}

struct ListensNowCmd: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "now",
        abstract: "What the service shows as playing now (item is null when nothing is)."
    )

    @OptionGroup var source: ListensSourceOption

    func run() async throws {
        printJSON(try await hubClient().listensNow(source: source.source))
    }
}
