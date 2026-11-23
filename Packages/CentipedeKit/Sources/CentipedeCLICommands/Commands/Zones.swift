import ArgumentParser
import Foundation
import CentipedeHub

// `ZoneCmd` rather than `Zone`, matching the other `*Cmd` names here.
struct ZoneCmd: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "zone",
        abstract: "Manage Roon zones (list, select, group, transfer).",
        subcommands: [
            ZoneList.self,
            ZoneSelect.self,
            ZoneGroup.self,
            ZoneUngroup.self,
            ZoneTransfer.self,
        ]
    )
}

struct ZoneList: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "List active Roon zones with their playback state."
    )

    @Flag(name: .customLong("pretty"), help: "Print a human-friendly table instead of JSON.")
    var pretty: Bool = false

    func run() async throws {
        let zones = try await hubClient().zones()
        if pretty {
            if zones.isEmpty {
                emit("(no zones)")
                return
            }
            for z in zones {
                let title = z.nowPlaying?.track ?? ""
                let artist = z.nowPlaying?.artist ?? ""
                let outs = z.outputs.map(\.id).joined(separator: ",")
                emit("\(z.state.padding(toLength: 8, withPad: " ", startingAt: 0))  \(z.displayName)  [\(z.id)]")
                if !title.isEmpty {
                    emit("    -> \(title)\(artist.isEmpty ? "" : " — \(artist)")")
                }
                if !outs.isEmpty {
                    emit("    outputs: \(outs)")
                }
            }
            return
        }
        printJSON(zones)
    }
}

struct ZoneSelect: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "select",
        abstract: "Make a zone the default for every client (CLI, MCP and the app)."
    )

    @Argument(help: "The Roon zone id to select.")
    var zoneId: String

    func run() async throws {
        try await hubClient().selectZone(zoneId)
    }
}

struct ZoneGroup: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "group",
        abstract: "Combine multiple outputs into one synchronized zone."
    )

    @Argument(help: "Two or more output ids to combine.")
    var outputIds: [String]

    func run() async throws {
        guard !outputIds.isEmpty else {
            throw CLIError.message("Provide at least one output id (typically two or more).")
        }
        try await hubClient().group(outputs: outputIds)
    }
}

struct ZoneUngroup: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "ungroup",
        abstract: "Split the named outputs back into separate zones."
    )

    @Argument(help: "Output ids to ungroup.")
    var outputIds: [String]

    func run() async throws {
        guard !outputIds.isEmpty else {
            throw CLIError.message("Provide at least one output id.")
        }
        try await hubClient().ungroup(outputs: outputIds)
    }
}

struct ZoneTransfer: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "transfer",
        abstract: "Move playback (queue + position + state) from one zone to another."
    )

    @Argument(help: "Source zone id.")
    var fromZoneId: String

    @Argument(help: "Destination zone id.")
    var toZoneId: String

    func run() async throws {
        try await hubClient().transfer(from: fromZoneId, to: toZoneId)
    }
}
