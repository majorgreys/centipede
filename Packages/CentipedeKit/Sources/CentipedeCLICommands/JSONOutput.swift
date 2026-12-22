import CentipedeCore
import CentipedeHub
import Foundation

/// Where the CLI reads and writes. Production uses the real stdout/stderr and
/// `~/.config/centipede`; tests swap the sinks and the config directory to
/// run commands in-process against a temp hub.
public enum CLIRuntime {
    /// Directory holding `hub.json`. `CENTIPEDE_CONFIG_DIR` overrides it (used
    /// by the process-level tests so they never read `~/.config`).
    public static var configDir: URL = {
        if let p = ProcessInfo.processInfo.environment["CENTIPEDE_CONFIG_DIR"], !p.isEmpty {
            return URL(fileURLWithPath: p, isDirectory: true)
        }
        return CentipedePaths.configDir
    }()

    public static var writeStdout: (String) -> Void = { FileHandle.standardOutput.write(Data($0.utf8)) }
    public static var writeStderr: (String) -> Void = { FileHandle.standardError.write(Data($0.utf8)) }

    /// Whether `ask` may prompt: both stdin and stdout are terminals.
    public static var isInteractive: () -> Bool = { isatty(STDIN_FILENO) == 1 && isatty(STDOUT_FILENO) == 1 }
    /// Reads one line of the answer to a prompt; nil at end of input.
    public static var readLine: () -> String? = { Swift.readLine() }

    /// Delay between `GET /library/rebuild` polls.
    public static var rebuildPollInterval: Duration = .seconds(1)
}

/// Print one JSON document to stdout: the endpoint's model encoded with
/// `HubJSON.encoder` (sorted keys, unescaped slashes), plus a newline.
func printJSON<T: Encodable>(_ value: T) {
    do {
        let data = try HubJSON.encoder.encode(value)
        CLIRuntime.writeStdout(String(decoding: data, as: UTF8.self) + "\n")
    } catch {
        warn("failed to encode JSON: \(error.localizedDescription)")
    }
}

/// Print a line to stdout.
func emit(_ line: String) {
    CLIRuntime.writeStdout(line + "\n")
}

/// Write a line to stderr, keeping machine-readable stdout clean.
func warn(_ message: String) {
    CLIRuntime.writeStderr(message + "\n")
}
