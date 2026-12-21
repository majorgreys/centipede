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

/// The catalog as MCP tools, with the tools still defined here put where they
/// have always been listed: `get_image` right after `get_queue`, the HQPlayer
/// tools before the `listens_*` ones.
private func served(_ catalog: [ToolDefinition]) -> [Tool] {
    var tools = catalog.map(mcpTool)
    if let i = tools.firstIndex(where: { $0.name == "get_queue" }) { tools.insert(getImageTool, at: i + 1) }
    let at = tools.firstIndex { $0.name.hasPrefix("listens_") } ?? tools.endIndex
    tools.insert(contentsOf: hqplayerTools, at: at)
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

private let hqplayerTools: [Tool] = [
    Tool(
        name: "hqplayer_status",
        description: "Returns HQPlayer's live state: active filter, shaping, mode, rate, bits, channels, transport state, position, length, volume.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([:]),
        ]),
        annotations: readsOnly
    ),
    Tool(
        name: "hqplayer_info",
        description: "Returns HQPlayer build info: engine, name, platform, product, version.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([:]),
        ]),
        annotations: readsOnly
    ),
    Tool(
        name: "hqplayer_apply_profile",
        description: "Apply a named HQPlayer profile from ~/.config/centipede/hqplayer.json. Replays the profile's filter / shaping / mode / rate / volume settings on the connected HQPlayer instance.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "name": .object([
                    "type": .string("string"),
                    "description": .string("Profile name (must exist in hqplayer.json profiles array)."),
                ]),
            ]),
            "required": .array([.string("name")]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "hqplayer_set_filter",
        description: "Set the upsampling filter on HQPlayer. Use hqplayer_list_filters to discover valid values.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "value": .object([
                    "type": .string("string"),
                    "description": .string("Filter value (from hqplayer_list_filters)."),
                ]),
            ]),
            "required": .array([.string("value")]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "hqplayer_set_shaping",
        description: "Set the noise shaper on HQPlayer. Use hqplayer_list_shapers to discover valid values.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "value": .object([
                    "type": .string("string"),
                    "description": .string("Shaper value (from hqplayer_list_shapers)."),
                ]),
            ]),
            "required": .array([.string("value")]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "hqplayer_set_rate",
        description: "Set the output sample rate (Hz) on HQPlayer. Use hqplayer_list_rates to discover valid values.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "value": .object([
                    "type": .string("integer"),
                    "description": .string("Sample rate in Hz (e.g. 705600, 768000, 11289600)."),
                ]),
            ]),
            "required": .array([.string("value")]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "hqplayer_set_mode",
        description: "Set the output mode (PCM, DSD, etc.) on HQPlayer. Use hqplayer_list_modes to discover valid values.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "value": .object([
                    "type": .string("string"),
                    "description": .string("Mode value (from hqplayer_list_modes)."),
                ]),
            ]),
            "required": .array([.string("value")]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "hqplayer_set_volume",
        description: "Set HQPlayer's master volume in dB (typically negative; 0 is unity).",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "db": .object([
                    "type": .string("number"),
                    "description": .string("Volume in decibels. 0 is unity; HQPlayer typically operates negative (e.g. -30)."),
                ]),
            ]),
            "required": .array([.string("db")]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "hqplayer_play",
        description: "Start playback on HQPlayer.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([:]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "hqplayer_pause",
        description: "Pause playback on HQPlayer.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([:]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "hqplayer_stop",
        description: "Stop playback on HQPlayer.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([:]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "hqplayer_next",
        description: "Skip to the next track on HQPlayer.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([:]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "hqplayer_previous",
        description: "Go back to the previous track on HQPlayer.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([:]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "hqplayer_seek",
        description: "Seek to an absolute position (in seconds) within the current HQPlayer track.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "seconds": .object([
                    "type": .string("integer"),
                    "description": .string("Absolute position in seconds from track start."),
                ]),
            ]),
            "required": .array([.string("seconds")]),
        ]),
        annotations: modifies
    ),
    Tool(
        name: "hqplayer_list_filters",
        description: "List the upsampling filters HQPlayer reports as available.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([:]),
        ]),
        annotations: readsOnly
    ),
    Tool(
        name: "hqplayer_list_shapers",
        description: "List the noise shapers HQPlayer reports as available.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([:]),
        ]),
        annotations: readsOnly
    ),
    Tool(
        name: "hqplayer_list_rates",
        description: "List the output sample rates (Hz) HQPlayer reports as available.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([:]),
        ]),
        annotations: readsOnly
    ),
    Tool(
        name: "hqplayer_list_modes",
        description: "List the output modes (PCM, DSD, etc.) HQPlayer reports as available.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([:]),
        ]),
        annotations: readsOnly
    ),
    Tool(
        name: "hqplayer_list_profiles",
        description: "List named HQPlayer profiles defined in ~/.config/centipede/hqplayer.json. Each profile bundles {filter, shaping, mode, rate, volumeLimit} for one-shot application via hqplayer_apply_profile.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([:]),
        ]),
        annotations: readsOnly
    ),
]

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

    func err(_ message: String) -> CallTool.Result {
        .init(content: [.text(text: message, annotations: nil, _meta: nil)], isError: true)
    }
    func ok() -> CallTool.Result { jsonResult(["ok": true]) }

    /// Maps a hub failure to the one-line message the tools have always
    /// returned, with the tool's own prefix where it had one.
    func failure(_ error: Error, prefix: String? = nil) -> CallTool.Result {
        switch error {
        case HubClientError.notRunning:
            return err("Centipede isn't running (start the app).")
        case HubClientError.hub(let e):
            if e.message.hasPrefix("HQPlayer isn't configured") {
                return err("HQPlayer not configured. Set host in \(configDir.appendingPathComponent("hqplayer.json").path).")
            }
            if e.message == "no zones available" {
                return err("No zone available. Use select_zone or list_zones first.")
            }
            // The MCP prefix only ever fronted upstream failures; the hub
            // labels those itself, so drop its label before adding ours.
            guard e.code == .upstreamError, let prefix else { return err(e.message) }
            return err(prefix + stripHubLabel(e.message))
        default:
            return err(prefix.map { "\($0)\(error.localizedDescription)" } ?? error.localizedDescription)
        }
    }

    /// Builds the hub client now and runs `body`; any failure becomes an error result.
    func withHub(_ prefix: String? = nil, _ body: (HubClient) async throws -> CallTool.Result) async -> CallTool.Result {
        do {
            return try await body(try HubClient.fromConfig(configDir))
        } catch {
            return failure(error, prefix: prefix)
        }
    }

    /// Like `command`, for tools that default to the zone's first output.
    func outputCommand(output: String?, _ body: (HubClient) async throws -> Void) async -> CallTool.Result {
        await withHub { hub in
            do {
                try await body(hub); return ok()
            } catch HubClientError.hub(let e) where output == nil && e.code == .notFound
                && (e.message == "no zones available" || e.message.hasSuffix("has no outputs")) {
                return err("No output available. Specify output_id or select a zone.")
            }
        }
    }

    /// A tool whose result is just `{"ok": true}`.
    func command(_ prefix: String? = nil, _ body: (HubClient) async throws -> Void) async -> CallTool.Result {
        await withHub(prefix) { hub in try await body(hub); return ok() }
    }

    if let tool = ToolCatalog.named(params.name) {
        // Argument errors are reported before the hub is needed, so a missing
        // hub.json can't fail here: the unavailable client reports
        // `.notRunning` from every call.
        let hub = (try? HubClient.fromConfig(configDir)) ?? HubClient.unavailable
        return mcpResult(await tool.run(args.mapValues(jsonValue), ToolEnvironment(hub: hub, configDir: configDir)))
    }

    switch params.name {

    // MARK: images
    case "get_image":
        guard let key = args["image_key"]?.stringValue else { return err("Missing required argument: image_key") }
        // Same pixel widths as `centipede image --scale`.
        let width: Int?
        switch args["scale"]?.stringValue {
        case "small": width = 120
        case "medium": width = 240
        case "large": width = nil
        default: return err("Missing or invalid argument: scale. Must be small, medium, or large.")
        }
        return await withHub("Failed to fetch image: ") { hub in
            let data = try await hub.image(key: key, width: width, height: nil, format: .jpeg)
            return jsonResult([
                "data_base64": .string(data.base64EncodedString(options: [])),
                "content_type": .string("image/jpeg"),
            ])
        }

    // MARK: HQPlayer
    case "hqplayer_status":
        return await withHub("HQPlayer status failed: ") { hub in jsonResult(try valueObject(try await hub.hqStatus())) }

    case "hqplayer_info":
        return await withHub("HQPlayer info failed: ") { hub in jsonResult(try valueObject(try await hub.hqInfo())) }

    case "hqplayer_apply_profile":
        guard let name = args["name"]?.stringValue, !name.isEmpty else { return err("Missing required argument: name") }
        return await command("Apply profile failed: ") { try await $0.hqApplyProfile(name) }

    case "hqplayer_set_filter":
        guard let v = args["value"]?.stringValue else { return err("Missing required argument: value") }
        return await command("Set filter failed: ") { try await $0.hqSet(.filter(v)) }

    case "hqplayer_set_shaping":
        guard let v = args["value"]?.stringValue else { return err("Missing required argument: value") }
        return await command("Set shaping failed: ") { try await $0.hqSet(.shaping(v)) }

    case "hqplayer_set_rate":
        guard let v = args["value"]?.intValue else { return err("Missing required argument: value (integer Hz)") }
        return await command("Set rate failed: ") { try await $0.hqSet(.rate(v)) }

    case "hqplayer_set_mode":
        guard let v = args["value"]?.stringValue else { return err("Missing required argument: value") }
        return await command("Set mode failed: ") { try await $0.hqSet(.mode(v)) }

    case "hqplayer_set_volume":
        guard let db = args["db"]?.doubleValue ?? args["db"]?.intValue.map(Double.init) else {
            return err("Missing required argument: db (number)")
        }
        return await command("Set volume failed: ") { try await $0.hqSet(.volume(db)) }

    case "hqplayer_play":     return await command("Play failed: ") { try await $0.hqTransport(.play) }
    case "hqplayer_pause":    return await command("Pause failed: ") { try await $0.hqTransport(.pause) }
    case "hqplayer_stop":     return await command("Stop failed: ") { try await $0.hqTransport(.stop) }
    case "hqplayer_next":     return await command("Next failed: ") { try await $0.hqTransport(.next) }
    case "hqplayer_previous": return await command("Previous failed: ") { try await $0.hqTransport(.previous) }

    case "hqplayer_seek":
        guard let seconds = args["seconds"]?.intValue else { return err("Missing required argument: seconds") }
        return await command("Seek failed: ") { try await $0.hqSeek(seconds) }

    case "hqplayer_list_filters":
        return await withHub("List filters failed: ") { hub in jsonResult(try valueObject(try await hub.hqList(.filters))) }
    case "hqplayer_list_shapers":
        return await withHub("List shapers failed: ") { hub in jsonResult(try valueObject(try await hub.hqList(.shapers))) }
    case "hqplayer_list_rates":
        return await withHub("List rates failed: ") { hub in jsonResult(try valueObject(try await hub.hqList(.rates))) }
    case "hqplayer_list_modes":
        return await withHub("List modes failed: ") { hub in jsonResult(try valueObject(try await hub.hqList(.modes))) }

    case "hqplayer_list_profiles":
        return await withHub("List profiles failed: ") { hub in jsonResult(try valueObject(try await hub.hqProfiles())) }

    default:
        return err("Unknown tool: \(params.name)")
    }
}

/// Removes the hub's own failure label ("Search failed: ", "browse failed: ",
/// "HQPlayer set filter failed: ", ...) from an upstream error message.
private func stripHubLabel(_ message: String) -> String {
    for label in ["Search failed: ", "Browse failed: ", "browse failed: ", "playlists failed: ",
                  "play failed: ", "library query failed: "] where message.hasPrefix(label) {
        return String(message.dropFirst(label.count))
    }
    if message.hasPrefix("HQPlayer "), let r = message.range(of: " failed: ") {
        return String(message[r.upperBound...])
    }
    return message
}

// MARK: - Helpers

/// A hub model as a `Value` object: its endpoint JSON (snake_case keys,
/// explicit nulls) decoded back, ready to be reshaped or printed.
private func valueObject<T: Encodable>(_ model: T) throws -> [String: Value] {
    do {
        let data = try HubJSON.encoder.encode(model)
        guard case .object(let o) = try JSONDecoder().decode(Value.self, from: data) else {
            throw HubClientError.hub(HubError(.upstreamError, "unexpected response from hub"))
        }
        return o
    } catch let e as HubClientError {
        throw e
    } catch {
        throw HubClientError.hub(HubError(.upstreamError, "unexpected response from hub"))
    }
}

/// Builds a `CallTool.Result` from a `[String: Value]` dictionary rendered as JSON text.
private func jsonResult(_ fields: [String: Value]) -> CallTool.Result {
    jsonText(.object(fields))
}

private func jsonText(_ value: Value) -> CallTool.Result {
    let json = try? JSONSerialization.data(withJSONObject: valueToAny(value), options: [.sortedKeys])
    let text = json.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    return .init(content: [.text(text: text, annotations: nil, _meta: nil)])
}

/// Recursively converts a `Value` to a Foundation JSON-compatible `Any`.
private func valueToAny(_ v: Value) -> Any {
    switch v {
    case .null:               return NSNull()
    case .bool(let b):        return b
    case .int(let i):         return i
    case .double(let d):      return d
    case .string(let s):      return s
    case .data(_, let d):     return d.base64EncodedString()
    case .array(let a):       return a.map { valueToAny($0) }
    case .object(let o):
        var dict: [String: Any] = [:]
        for (k, val) in o { dict[k] = valueToAny(val) }
        return dict
    }
}
