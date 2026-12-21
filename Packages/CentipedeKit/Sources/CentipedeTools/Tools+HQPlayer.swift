import Foundation
import CentipedeCore
import CentipedeHub

private let noArguments = objectSchema([:])

/// A tool that takes no arguments and returns one hub model as JSON.
private func hqRead<T: Encodable>(
    _ name: String, _ description: String, failed prefix: String? = nil,
    _ fetch: @escaping @Sendable (any HubAPI) async throws -> T
) -> ToolDefinition {
    ToolDefinition(name: name, description: description, inputSchema: noArguments, readOnly: true) { _, env in
        await withHub(env, prefix) { hub in .json(.object(try valueObject(try await fetch(hub)))) }
    }
}

/// A tool that takes one required string `value` and applies it.
private func hqSetString(
    _ name: String, _ description: String, valueDescription: String, failed prefix: String,
    _ request: @escaping @Sendable (String) -> HQSetRequest
) -> ToolDefinition {
    ToolDefinition(
        name: name, description: description,
        inputSchema: objectSchema(["value": property("string", valueDescription)], required: ["value"]),
        readOnly: false
    ) { args, env in
        guard let v = args["value"]?.stringValue else { return missing("value") }
        return await command(env, prefix) { try await $0.hqSet(request(v)) }
    }
}

private func hqTransportTool(
    _ name: String, _ description: String, failed prefix: String, _ transport: HQTransportCommand
) -> ToolDefinition {
    ToolDefinition(name: name, description: description, inputSchema: noArguments, readOnly: false) { _, env in
        await command(env, prefix) { try await $0.hqTransport(transport) }
    }
}

private func hqListTool(
    _ name: String, _ description: String, failed prefix: String, _ kind: HQListKind
) -> ToolDefinition {
    hqRead(name, description, failed: prefix) { try await $0.hqList(kind) }
}

extension ToolCatalog {
    static let hqplayerTools: [ToolDefinition] = [
        hqRead(
            "hqplayer_status",
            "Returns HQPlayer's live state: active filter, shaping, mode, rate, bits, channels, transport state, position, length, volume.",
            failed: "HQPlayer status failed: "
        ) { try await $0.hqStatus() },
        hqRead(
            "hqplayer_info", "Returns HQPlayer build info: engine, name, platform, product, version.",
            failed: "HQPlayer info failed: "
        ) { try await $0.hqInfo() },
        ToolDefinition(
            name: "hqplayer_apply_profile",
            description: "Apply a named HQPlayer profile from ~/.config/centipede/hqplayer.json. Replays the profile's filter / shaping / mode / rate / volume settings on the connected HQPlayer instance.",
            inputSchema: objectSchema(
                ["name": property("string", "Profile name (must exist in hqplayer.json profiles array).")],
                required: ["name"]),
            readOnly: false
        ) { args, env in
            guard let name = args["name"]?.stringValue, !name.isEmpty else { return missing("name") }
            return await command(env, "Apply profile failed: ") { try await $0.hqApplyProfile(name) }
        },
        hqSetString(
            "hqplayer_set_filter",
            "Set the upsampling filter on HQPlayer. Use hqplayer_list_filters to discover valid values.",
            valueDescription: "Filter value (from hqplayer_list_filters).", failed: "Set filter failed: ", { .filter($0) }),
        hqSetString(
            "hqplayer_set_shaping",
            "Set the noise shaper on HQPlayer. Use hqplayer_list_shapers to discover valid values.",
            valueDescription: "Shaper value (from hqplayer_list_shapers).", failed: "Set shaping failed: ", { .shaping($0) }),
        ToolDefinition(
            name: "hqplayer_set_rate",
            description: "Set the output sample rate (Hz) on HQPlayer. Use hqplayer_list_rates to discover valid values.",
            inputSchema: objectSchema(
                ["value": property("integer", "Sample rate in Hz (e.g. 705600, 768000, 11289600).")],
                required: ["value"]),
            readOnly: false
        ) { args, env in
            guard let v = args["value"]?.intValue else { return .failure("Missing required argument: value (integer Hz)") }
            return await command(env, "Set rate failed: ") { try await $0.hqSet(.rate(v)) }
        },
        hqSetString(
            "hqplayer_set_mode",
            "Set the output mode (PCM, DSD, etc.) on HQPlayer. Use hqplayer_list_modes to discover valid values.",
            valueDescription: "Mode value (from hqplayer_list_modes).", failed: "Set mode failed: ", { .mode($0) }),
        ToolDefinition(
            name: "hqplayer_set_volume",
            description: "Set HQPlayer's master volume in dB (typically negative; 0 is unity).",
            inputSchema: objectSchema(
                ["db": property("number", "Volume in decibels. 0 is unity; HQPlayer typically operates negative (e.g. -30).")],
                required: ["db"]),
            readOnly: false
        ) { args, env in
            guard let db = args["db"]?.doubleValue else { return .failure("Missing required argument: db (number)") }
            return await command(env, "Set volume failed: ") { try await $0.hqSet(.volume(db)) }
        },
        hqTransportTool("hqplayer_play", "Start playback on HQPlayer.", failed: "Play failed: ", .play),
        hqTransportTool("hqplayer_pause", "Pause playback on HQPlayer.", failed: "Pause failed: ", .pause),
        hqTransportTool("hqplayer_stop", "Stop playback on HQPlayer.", failed: "Stop failed: ", .stop),
        hqTransportTool("hqplayer_next", "Skip to the next track on HQPlayer.", failed: "Next failed: ", .next),
        hqTransportTool(
            "hqplayer_previous", "Go back to the previous track on HQPlayer.", failed: "Previous failed: ", .previous),
        ToolDefinition(
            name: "hqplayer_seek",
            description: "Seek to an absolute position (in seconds) within the current HQPlayer track.",
            inputSchema: objectSchema(
                ["seconds": property("integer", "Absolute position in seconds from track start.")],
                required: ["seconds"]),
            readOnly: false
        ) { args, env in
            guard let seconds = args["seconds"]?.intValue else { return missing("seconds") }
            return await command(env, "Seek failed: ") { try await $0.hqSeek(seconds) }
        },
        hqListTool(
            "hqplayer_list_filters", "List the upsampling filters HQPlayer reports as available.",
            failed: "List filters failed: ", .filters),
        hqListTool(
            "hqplayer_list_shapers", "List the noise shapers HQPlayer reports as available.",
            failed: "List shapers failed: ", .shapers),
        hqListTool(
            "hqplayer_list_rates", "List the output sample rates (Hz) HQPlayer reports as available.",
            failed: "List rates failed: ", .rates),
        hqListTool(
            "hqplayer_list_modes", "List the output modes (PCM, DSD, etc.) HQPlayer reports as available.",
            failed: "List modes failed: ", .modes),
        hqRead(
            "hqplayer_list_profiles",
            "List named HQPlayer profiles defined in ~/.config/centipede/hqplayer.json. Each profile bundles {filter, shaping, mode, rate, volumeLimit} for one-shot application via hqplayer_apply_profile.",
            failed: "List profiles failed: "
        ) { try await $0.hqProfiles() },
    ]
}
