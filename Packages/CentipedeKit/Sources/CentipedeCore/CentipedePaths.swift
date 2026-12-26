import Foundation
import RoonKit

/// Where Centipede keeps its files: `~/.config/centipede/` (XDG-style).
/// RoonKit and HQPlayerKit take explicit paths; this is the one place that
/// knows the Centipede layout.
public enum CentipedePaths {
    /// `~/.config/centipede/`
    public static let configDir: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config", isDirectory: true)
        .appendingPathComponent("centipede", isDirectory: true)

    /// `~/.config/centipede/config.json`
    public static let configFile: URL = configDir.appendingPathComponent("config.json", isDirectory: false)

    /// `~/.config/centipede/hqplayer.json`
    public static let hqplayerConfig: URL = configDir.appendingPathComponent("hqplayer.json", isDirectory: false)

    /// Name of the ChatGPT credentials file inside a config directory.
    public static let chatGPTFileName = "chatgpt.json"

    /// `~/.config/centipede/chatgpt.json` — ChatGPT sign-in credentials (0600).
    public static let chatGPTFile: URL = configDir.appendingPathComponent(chatGPTFileName, isDirectory: false)

    /// Name of the hub's address + token file inside a config directory.
    public static let hubFileName = "hub.json"

    /// `~/.config/centipede/hub.json` — `{url, token}` of the running hub
    /// (0600). The hub itself writes `<configDir>/hubFileName` for its
    /// injected directory; clients read this path.
    public static let hubFile: URL = configDir.appendingPathComponent(hubFileName, isDirectory: false)

    /// `~/.config/centipede/widget/` — what the app tells the Now Playing
    /// widget (`now-playing.json`, `cover.jpg`). The widget's sandbox
    /// exception names this path; keep them in step.
    public static let widgetDir: URL = configDir.appendingPathComponent("widget", isDirectory: true)

    /// `~/.config/centipede/moods/` — one `<name>.md` prompt per mood.
    public static let moodsDir: URL = configDir.appendingPathComponent("moods", isDirectory: true)

    /// Pairing token for the Mac app: `~/.config/centipede/token`.
    public static let appToken: URL = pathForToken(named: "token")

    /// Path inside `~/.config/centipede/` for a named token file. Use distinct
    /// filenames per consumer so each (extensionId → token) mapping has its
    /// own home — Roon kicks duplicate extensionId registrations.
    public static func pathForToken(named name: String) -> URL {
        configDir.appendingPathComponent(name, isDirectory: false)
    }

    /// Token file for the Mac app: `~/.config/centipede/token`.
    public static func forApp() -> FileTokenPersistence {
        FileTokenPersistence(path: appToken)
    }

    /// Token file for the `centipede` CLI: `~/.config/centipede/token.cli`.
    public static func forCLI() -> FileTokenPersistence {
        FileTokenPersistence(path: pathForToken(named: "token.cli"))
    }

    /// Token file for `centipede-mcp`: `~/.config/centipede/token.mcp`. A file, not
    /// the Keychain: the MCP is launched by Claude with no UI, and a Keychain
    /// ACL bound to an older cdhash would prompt after every update.
    public static func forMCP() -> FileTokenPersistence {
        FileTokenPersistence(path: pathForToken(named: "token.mcp"))
    }
}
