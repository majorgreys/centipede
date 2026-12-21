import Foundation
import MCP
import CentipedeCore
import CentipedeHub
import CentipedeHubClient
import CentipedeTools

// MARK: - Tool Annotations

// Hints surfaced to MCP clients (Claude Code, Claude Desktop, others). Clients
// use these to render confirm-before-acting affordances. None of our tools are
// genuinely destructive (no library deletes, no irreversible mutation), so
// `destructiveHint` is `false` everywhere — but reads are clearly distinguishable
// from writes after this annotation pass.
private let readsOnly = Tool.Annotations(readOnlyHint: true,  destructiveHint: false)
private let modifies  = Tool.Annotations(readOnlyHint: false, destructiveHint: false)

// MARK: - Tool Definitions

/// Every tool, as `tools/list` shows it when everything is configured.
let allTools: [Tool] = served(ToolCatalog.all)

/// What `tools/list` returns: the `listens_*` tools only when ListenBrainz or
/// Last.fm is configured, with `source` narrowed to the configured ones.
/// Computed per request, so a config added mid-session shows up on the
/// client's next fetch (the config watcher in main.swift prompts one).
func visibleTools(configDir: URL) -> [Tool] {
    served(ToolCatalog.visible(configDir: configDir))
}

/// The catalog as MCP tools, with `get_image` (still defined here) put where
/// it has always been listed, right after `get_queue`.
private func served(_ catalog: [ToolDefinition]) -> [Tool] {
    var tools = catalog.map(mcpTool)
    if let i = tools.firstIndex(where: { $0.name == "get_queue" }) { tools.insert(getImageTool, at: i + 1) }
    return tools
}

private let getImageTool: Tool =
    Tool(
        name: "get_image",
        description: "Fetches album art as base64-encoded JPEG.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "image_key": .object([
                    "type": .string("string"),
                    "description": .string("The Roon image key from now_playing.image_key."),
                ]),
                "scale": .object([
                    "type": .string("string"),
                    "enum": .array([.string("small"), .string("medium"), .string("large")]),
                    "description": .string("Image size: small (120px), medium (240px), large (480px)."),
                ]),
            ]),
            "required": .array([.string("image_key"), .string("scale")]),
        ]),
        annotations: readsOnly
    )

// MARK: - Tool Dispatch

/// Where the MCP finds `hub.json`. `CENTIPEDE_CONFIG` (the path of a
/// config.json, as before) moves the directory; tests pass `configDir`
/// straight to `dispatch`.
enum MCPRuntime {
    static let configDir: URL = {
        if let p = ProcessInfo.processInfo.environment["CENTIPEDE_CONFIG"], !p.isEmpty {
            return URL(fileURLWithPath: p).deletingLastPathComponent()
        }
        return CentipedePaths.configDir
    }()
}

/// Dispatches a `tools/call` to the embedded hub. A fresh `HubClient` is built
/// from `<configDir>/hub.json` for every call: the app mints a new token (and
/// may pick a new port) on each launch, so nothing is cached.
func dispatch(params: CallTool.Parameters, configDir: URL = MCPRuntime.configDir) async -> CallTool.Result {
    let args = params.arguments ?? [:]

    if let tool = ToolCatalog.named(params.name) {
        // Argument errors are reported before the hub is needed, so a missing
        // hub.json can't fail here: the unavailable client reports
        // `.notRunning` from every call.
        let hub = (try? HubClient.fromConfig(configDir)) ?? HubClient.unavailable
        return mcpResult(await tool.run(args.mapValues(jsonValue), ToolEnvironment(hub: hub, configDir: configDir)))
    }

    switch params.name {
    case "get_image":
        guard let key = args["image_key"]?.stringValue else { return mcpResult(.failure("Missing required argument: image_key")) }
        // Same pixel widths as `centipede image --scale`.
        let width: Int?
        switch args["scale"]?.stringValue {
        case "small": width = 120
        case "medium": width = 240
        case "large": width = nil
        default: return mcpResult(.failure("Missing or invalid argument: scale. Must be small, medium, or large."))
        }
        do {
            let hub = try HubClient.fromConfig(configDir)
            let data = try await hub.image(key: key, width: width, height: nil, format: .jpeg)
            return mcpResult(.json(.object([
                "data_base64": .string(data.base64EncodedString(options: [])),
                "content_type": .string("image/jpeg"),
            ])))
        } catch {
            return mcpResult(.failure(failureMessage(error, prefix: "Failed to fetch image: ", configDir: configDir)))
        }

    default:
        return mcpResult(.failure("Unknown tool: \(params.name)"))
    }
}
