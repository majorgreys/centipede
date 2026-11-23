import ArgumentParser
import Foundation
import CentipedeHub

// `Pause`, `Next`, `Previous`, etc. would all collide with other type names
// and Swift stdlib symbols, so each `*Cmd` suffix avoids the worst of those.

struct PauseCmd: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "pause",
        abstract: "Pause playback in a zone."
    )
    @Option(name: .customLong("zone-id"), help: "Zone id. Defaults to selected zone.")
    var zoneId: String?

    func run() async throws {
        try await hubClient().transport(.pause, zone: zoneId)
    }
}

struct ResumeCmd: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "resume",
        abstract: "Resume playback in a zone."
    )
    @Option(name: .customLong("zone-id"), help: "Zone id. Defaults to selected zone.")
    var zoneId: String?

    func run() async throws {
        try await hubClient().transport(.play, zone: zoneId)
    }
}

struct NextCmd: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "next",
        abstract: "Skip to the next track."
    )
    @Option(name: .customLong("zone-id"), help: "Zone id. Defaults to selected zone.")
    var zoneId: String?

    func run() async throws {
        try await hubClient().transport(.next, zone: zoneId)
    }
}

struct PreviousCmd: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "previous",
        abstract: "Go back to the previous track."
    )
    @Option(name: .customLong("zone-id"), help: "Zone id. Defaults to selected zone.")
    var zoneId: String?

    func run() async throws {
        try await hubClient().transport(.previous, zone: zoneId)
    }
}

struct Seek: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "seek",
        abstract: "Jump to a position (in seconds) in the current track."
    )
    @Argument(help: "Absolute position in seconds from track start.")
    var seconds: Int

    @Option(name: .customLong("zone-id"), help: "Zone id. Defaults to selected zone.")
    var zoneId: String?

    func run() async throws {
        try await hubClient().seek(seconds: seconds, zone: zoneId)
    }
}
