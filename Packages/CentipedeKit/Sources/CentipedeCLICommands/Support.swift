import ArgumentParser
import CentipedeCore
import CentipedeHub
import CentipedeHubClient
import Foundation

// MARK: - Errors

/// Client-side failures (bad arguments, nothing to do). Hub failures arrive as
/// `HubClientError` and are mapped by `CentipedeCLIEntry.run`.
enum CLIError: Error, CustomStringConvertible {
    case message(String)

    var description: String {
        switch self {
        case .message(let m): return m
        }
    }
}

/// Builds a client from `hub.json` now (never cached across invocations).
/// Throws `HubClientError.notRunning` when there is no hub to talk to.
func hubClient() throws -> HubClient {
    try HubClient.fromConfig(CLIRuntime.configDir)
}

// MARK: - Entry point

/// Exit code for "the hub isn't reachable" (BSD EX_UNAVAILABLE).
let exitUnavailable: Int32 = 69

public enum CentipedeCLIEntry {
    /// Runs the process's arguments and exits.
    public static func main() async -> Never {
        let code = await run(arguments: Array(CommandLine.arguments.dropFirst()))
        exit(code)
    }

    /// Runs one invocation and returns its exit code. `notRunning` is exit 69
    /// with the fixed message; a hub error is `centipede: <message>`, exit 1;
    /// everything else follows ArgumentParser (help/version to stdout).
    public static func run(arguments: [String]) async -> Int32 {
        do {
            var command = try Centipede.parseAsRoot(arguments)
            if var asyncCommand = command as? AsyncParsableCommand {
                try await asyncCommand.run()
            } else {
                try command.run()
            }
            return 0
        } catch HubClientError.notRunning {
            warn("centipede: Centipede isn't running (start the app)")
            return exitUnavailable
        } catch HubClientError.hub(let e) {
            warn("centipede: \(e.message)")
            return 1
        } catch {
            let code = Centipede.exitCode(for: error)
            let message = Centipede.fullMessage(for: error)
            if !message.isEmpty {
                if code == .success { emit(message) } else { warn(message) }
            }
            return code.rawValue
        }
    }
}
