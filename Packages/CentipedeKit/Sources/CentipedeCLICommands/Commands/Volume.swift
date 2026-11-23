import ArgumentParser
import Foundation
import CentipedeHub

/// Unified volume command.
///
/// Argument disambiguation: a leading `+` or `-` means relative
/// (adjust), a bare digit string means absolute (set). Examples:
///
///   centipede volume 50    # absolute set
///   centipede volume +5    # adjust up by 5
///   centipede volume -5    # adjust down by 5
///
/// The `-5` form normally collides with ArgumentParser flag parsing,
/// so the @Argument is wrapped in an explicit value-only string and
/// parsed by hand inside `run()`.
struct Volume: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "volume",
        abstract: "Set or adjust output volume. Use 50 for absolute, +5 / -5 for relative.",
        discussion: """
            Examples:
              centipede volume 50       # absolute set
              centipede volume +5       # adjust up by 5
              centipede volume -- -5    # adjust down by 5 (use -- so the
                                      # leading dash isn't parsed as a flag)
            """
    )

    @Argument(help: "Volume. Bare integer (e.g. 50) sets absolute level; signed integer (+5 / -5) adjusts relative.")
    var value: String

    @Option(name: .customLong("output-id"), help: "Output id. Defaults to selected zone's first output.")
    var outputId: String?

    @Option(name: .customLong("zone-id"), help: "Zone id (used to default the output). Defaults to selected zone.")
    var zoneId: String?

    func run() async throws {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            throw CLIError.message("Volume value is empty.")
        }
        let isRelative = trimmed.hasPrefix("+") || trimmed.hasPrefix("-")
        guard let n = Int(trimmed) else {
            throw CLIError.message("Invalid volume '\(value)'. Use an integer (e.g. 50) or a signed delta (e.g. +5, -5).")
        }
        try await hubClient().setVolume(isRelative ? .delta(n) : .absolute(n), zone: zoneId, output: outputId)
    }
}

struct Mute: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mute",
        abstract: "Mute (default) or unmute an output."
    )

    @Flag(name: .customLong("unmute"), help: "Unmute instead of muting.")
    var unmute: Bool = false

    @Option(name: .customLong("output-id"), help: "Output id. Defaults to selected zone's first output.")
    var outputId: String?

    @Option(name: .customLong("zone-id"), help: "Zone id. Defaults to selected zone.")
    var zoneId: String?

    func run() async throws {
        try await hubClient().setMute(!unmute, zone: zoneId, output: outputId)
    }
}
