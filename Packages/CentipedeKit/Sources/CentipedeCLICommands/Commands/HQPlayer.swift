import ArgumentParser
import Foundation
import CentipedeHub

struct HQPlayer: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "hqplayer",
        abstract: "Drive HQPlayer through the app (configured in ~/.config/centipede/hqplayer.json).",
        subcommands: [
            HQStatus.self,
            HQInfo.self,
            HQApplyProfile.self,
            HQVolume.self,
            HQFilter.self,
            HQShaping.self,
            HQRate.self,
            HQMode.self,
            HQPlay.self,
            HQPause.self,
            HQStop.self,
            HQNext.self,
            HQPrevious.self,
            HQSeek.self,
            HQList.self,
        ]
    )
}

// MARK: - status / info

struct HQStatus: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "status",
        abstract: "HQPlayer live state (filter, shaping, mode, rate, position, volume, …)."
    )

    func run() async throws {
        printJSON(try await hubClient().hqStatus())
    }
}

struct HQInfo: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "info",
        abstract: "HQPlayer build info (engine, name, platform, product, version)."
    )

    func run() async throws {
        printJSON(try await hubClient().hqInfo())
    }
}

// MARK: - apply-profile

struct HQApplyProfile: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "apply-profile",
        abstract: "Apply a named profile from hqplayer.json (filter / shaping / mode / rate / volume)."
    )

    @Argument(help: "Profile name (must exist in hqplayer.json `profiles`).")
    var name: String

    func run() async throws {
        try await hubClient().hqApplyProfile(name)
    }
}

// MARK: - mutators

struct HQVolume: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "volume",
        abstract: "Set HQPlayer master volume in dB (0 unity; usually negative)."
    )

    @Argument(help: "Volume in decibels. Bare integer or decimal (e.g. -30, -25.5).")
    var db: Double

    func run() async throws {
        try await hubClient().hqSet(.volume(db))
    }
}

struct HQFilter: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "filter",
        abstract: "Set the upsampling filter (use `hqplayer list filters` for valid values)."
    )

    @Argument(help: "Filter value.")
    var value: String

    func run() async throws {
        try await hubClient().hqSet(.filter(value))
    }
}

struct HQShaping: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "shaping",
        abstract: "Set the noise shaper (use `hqplayer list shapers` for valid values)."
    )

    @Argument(help: "Shaper value.")
    var value: String

    func run() async throws {
        try await hubClient().hqSet(.shaping(value))
    }
}

struct HQRate: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "rate",
        abstract: "Set the output sample rate in Hz (use `hqplayer list rates` for valid values)."
    )

    @Argument(help: "Sample rate in Hz, e.g. 705600 / 768000 / 11289600.")
    var value: Int

    func run() async throws {
        try await hubClient().hqSet(.rate(value))
    }
}

struct HQMode: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mode",
        abstract: "Set the output mode (use `hqplayer list modes` for valid values)."
    )

    @Argument(help: "Mode value.")
    var value: String

    func run() async throws {
        try await hubClient().hqSet(.mode(value))
    }
}

// MARK: - transport

struct HQPlay: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "play", abstract: "Start HQPlayer playback.")
    func run() async throws {
        try await hubClient().hqTransport(.play)
    }
}

struct HQPause: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "pause", abstract: "Pause HQPlayer.")
    func run() async throws {
        try await hubClient().hqTransport(.pause)
    }
}

struct HQStop: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "stop", abstract: "Stop HQPlayer.")
    func run() async throws {
        try await hubClient().hqTransport(.stop)
    }
}

struct HQNext: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "next", abstract: "Skip to the next track.")
    func run() async throws {
        try await hubClient().hqTransport(.next)
    }
}

struct HQPrevious: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "previous", abstract: "Go back to the previous track.")
    func run() async throws {
        try await hubClient().hqTransport(.previous)
    }
}

struct HQSeek: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "seek", abstract: "Seek to an absolute position (seconds).")

    @Argument(help: "Absolute position in seconds from track start.")
    var seconds: Int

    func run() async throws {
        try await hubClient().hqSeek(seconds)
    }
}

// MARK: - list (nested group)

struct HQList: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "List filters / shapers / rates / modes / profiles HQPlayer reports.",
        subcommands: [
            HQListFilters.self,
            HQListShapers.self,
            HQListRates.self,
            HQListModes.self,
            HQListProfiles.self,
        ]
    )
}

struct HQListFilters: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "filters", abstract: "List available upsampling filters.")
    func run() async throws {
        printJSON(try await hubClient().hqList(.filters))
    }
}

struct HQListShapers: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "shapers", abstract: "List available noise shapers.")
    func run() async throws {
        printJSON(try await hubClient().hqList(.shapers))
    }
}

struct HQListRates: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "rates", abstract: "List available output sample rates (Hz).")
    func run() async throws {
        printJSON(try await hubClient().hqList(.rates))
    }
}

struct HQListModes: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "modes", abstract: "List available output modes.")
    func run() async throws {
        printJSON(try await hubClient().hqList(.modes))
    }
}

struct HQListProfiles: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "profiles", abstract: "List named profiles from hqplayer.json.")
    func run() async throws {
        printJSON(try await hubClient().hqProfiles())
    }
}
