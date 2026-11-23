import ArgumentParser
import Foundation
import CentipedeHub

// `Repeat` would shadow Swift's `repeat` keyword in callsites that use
// it without qualification, so we suffix `Cmd`. `Shuffle` is also
// suffixed for symmetry.

struct RepeatCmd: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "repeat",
        abstract: "Set the repeat mode: off, one (loop current track), or all (loop the queue)."
    )

    @Argument(help: "Repeat mode: off | one | all.")
    var mode: String

    @Option(name: .customLong("zone-id"), help: "Zone id. Defaults to selected zone.")
    var zoneId: String?

    func run() async throws {
        guard let m = RepeatMode(rawValue: mode) else {
            throw CLIError.message("Invalid mode '\(mode)'. Allowed: off, one, all.")
        }
        try await hubClient().setRepeat(m, zone: zoneId)
    }
}

struct ShuffleCmd: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "shuffle",
        abstract: "Toggle shuffle on or off."
    )

    @Argument(help: "Shuffle state: on | off.")
    var state: String

    @Option(name: .customLong("zone-id"), help: "Zone id. Defaults to selected zone.")
    var zoneId: String?

    func run() async throws {
        let on = try parseOnOff(state, label: "shuffle")
        try await hubClient().setShuffle(on, zone: zoneId)
    }
}

struct AutoRadio: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "auto-radio",
        abstract: "Toggle Roon Radio (auto-radio) on or off."
    )

    @Argument(help: "Auto-radio state: on | off.")
    var state: String

    @Option(name: .customLong("zone-id"), help: "Zone id. Defaults to selected zone.")
    var zoneId: String?

    func run() async throws {
        let on = try parseOnOff(state, label: "auto-radio")
        try await hubClient().setAutoRadio(on, zone: zoneId)
    }
}

private func parseOnOff(_ raw: String, label: String) throws -> Bool {
    switch raw.lowercased() {
    case "on", "true", "1", "yes":   return true
    case "off", "false", "0", "no":  return false
    default:
        throw CLIError.message("Invalid \(label) state '\(raw)'. Allowed: on, off.")
    }
}
