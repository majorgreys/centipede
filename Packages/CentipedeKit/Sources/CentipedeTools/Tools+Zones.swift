import Foundation
import CentipedeCore
import CentipedeHub

// MARK: - Schema helpers

/// An object schema: `{"type": "object", "properties": ..., "required": ...}`.
func objectSchema(_ properties: [String: JSONValue], required: [String] = []) -> JSONValue {
    var o: [String: JSONValue] = ["type": .string("object"), "properties": .object(properties)]
    if !required.isEmpty { o["required"] = .array(required.map { .string($0) }) }
    return .object(o)
}

/// A property schema: `{"type": type, "description": description}`.
func property(_ type: String, _ description: String, enumValues: [String]? = nil) -> JSONValue {
    var o: [String: JSONValue] = ["type": .string(type), "description": .string(description)]
    if let enumValues { o["enum"] = .array(enumValues.map { .string($0) }) }
    return .object(o)
}

let zoneIdProperty = property("string", "Optional zone id. Defaults to selected zone.")
private let outputIdProperty = property(
    "string", "Optional output id. Defaults to the selected zone's first output.")

func missing(_ name: String) -> ToolResult { .failure("Missing required argument: \(name)") }

/// A transport tool: acts on the given (or selected) zone.
private func transportTool(_ name: String, _ description: String, _ transport: TransportCommand) -> ToolDefinition {
    ToolDefinition(
        name: name, description: description,
        inputSchema: objectSchema(["zone_id": zoneIdProperty]),
        readOnly: false
    ) { args, env in
        let zone = args["zone_id"]?.stringValue
        return await command(env) { try await $0.transport(transport, zone: zone) }
    }
}

// MARK: - Definitions

extension ToolCatalog {
    static let zoneTools: [ToolDefinition] = [
        ToolDefinition(
            name: "now_playing",
            description: "Returns the currently playing track on the selected Roon zone.",
            inputSchema: objectSchema(["zone_id": zoneIdProperty]),
            readOnly: true
        ) { args, env in
            let zone = args["zone_id"]?.stringValue
            return await withHub(env) { hub in
                do {
                    return .json(.object(try valueObject(try await hub.nowPlaying(zone: zone))))
                } catch let error where ToolErrors.normalize(error)?.code == .notFound
                    && ToolErrors.normalize(error)?.message == "no zones available" {
                    return .failure("No zones available — Roon may not be playing anything.")
                }
            }
        },
        ToolDefinition(
            name: "list_zones",
            description: "Lists all active Roon zones with their playback state.",
            inputSchema: objectSchema([:]),
            readOnly: true
        ) { _, env in
            await withHub(env) { hub in
                let zones = try await hub.zones()
                let list: [JSONValue] = try zones.map { z in
                    var f = try valueObject(z)
                    f["outputs"] = nil   // the tool has never listed outputs
                    return .object(f)
                }
                return .json(.array(list))
            }
        },
        ToolDefinition(
            name: "select_zone",
            description: "Selects a zone as the default for subsequent commands.",
            inputSchema: objectSchema(
                ["zone_id": property("string", "The Roon zone id to select.")], required: ["zone_id"]),
            readOnly: false
        ) { args, env in
            guard let id = args["zone_id"]?.stringValue else { return missing("zone_id") }
            return await command(env) { try await $0.selectZone(id) }
        },
        transportTool("pause", "Pauses playback in the specified zone (or the selected zone).", .pause),
        transportTool("resume", "Resumes playback in the specified zone (or the selected zone).", .play),
        transportTool("next", "Skips to the next track in the specified zone (or the selected zone).", .next),
        transportTool("previous", "Goes back to the previous track in the specified zone (or the selected zone).", .previous),
        ToolDefinition(
            name: "set_volume",
            description: "Sets the volume for an output (or the selected zone's first output).",
            inputSchema: objectSchema([
                "value": property("integer", "Volume level as an integer."),
                "output_id": outputIdProperty,
            ], required: ["value"]),
            readOnly: false
        ) { args, env in
            guard let v = args["value"]?.intValue else { return missing("value") }
            let output = args["output_id"]?.stringValue
            return await outputCommand(env, output: output) { try await $0.setVolume(.absolute(v), zone: nil, output: output) }
        },
        ToolDefinition(
            name: "mute",
            description: "Mute or unmute an output. Specify output_id or it defaults to the selected zone's first output.",
            inputSchema: objectSchema([
                "muted": property("boolean", "True to mute, false to unmute."),
                "output_id": outputIdProperty,
            ], required: ["muted"]),
            readOnly: false
        ) { args, env in
            guard let muted = args["muted"]?.boolValue else { return missing("muted") }
            let output = args["output_id"]?.stringValue
            return await outputCommand(env, output: output) { try await $0.setMute(muted, zone: nil, output: output) }
        },
        ToolDefinition(
            name: "set_repeat",
            description: "Set the repeat mode for a zone. Modes: 'off' (no repeat), 'one' (loop the current track), 'all' (loop the queue).",
            inputSchema: objectSchema([
                "mode": property("string", "Repeat mode.", enumValues: ["off", "one", "all"]),
                "zone_id": zoneIdProperty,
            ], required: ["mode"]),
            readOnly: false
        ) { args, env in
            guard let modeStr = args["mode"]?.stringValue else { return missing("mode") }
            guard let mode = RepeatMode(rawValue: modeStr) else {
                return .failure("Invalid mode '\(modeStr)'. Allowed: off, one, all.")
            }
            let zone = args["zone_id"]?.stringValue
            return await command(env) { try await $0.setRepeat(mode, zone: zone) }
        },
        ToolDefinition(
            name: "set_shuffle",
            description: "Enable or disable shuffle for a zone.",
            inputSchema: objectSchema([
                "enabled": property("boolean", "True to enable shuffle, false to disable."),
                "zone_id": zoneIdProperty,
            ], required: ["enabled"]),
            readOnly: false
        ) { args, env in
            guard let on = args["enabled"]?.boolValue else { return missing("enabled") }
            let zone = args["zone_id"]?.stringValue
            return await command(env) { try await $0.setShuffle(on, zone: zone) }
        },
        ToolDefinition(
            name: "set_auto_radio",
            description: "Enable or disable Roon Radio for a zone. When enabled, Roon extends an empty queue with similar tracks. Disable to stop adding tracks after the queue ends.",
            inputSchema: objectSchema([
                "enabled": property("boolean", "True to enable Roon Radio, false to disable."),
                "zone_id": zoneIdProperty,
            ], required: ["enabled"]),
            readOnly: false
        ) { args, env in
            guard let on = args["enabled"]?.boolValue else { return missing("enabled") }
            let zone = args["zone_id"]?.stringValue
            return await command(env) { try await $0.setAutoRadio(on, zone: zone) }
        },
        ToolDefinition(
            name: "adjust_volume",
            description: "Adjust volume by a relative delta. Positive = louder, negative = quieter. Example: delta=-5 for 'turn it down a little'.",
            inputSchema: objectSchema([
                "delta": property("integer", "Volume change. Positive louder, negative quieter. Typical step is 5."),
                "output_id": outputIdProperty,
            ], required: ["delta"]),
            readOnly: false
        ) { args, env in
            guard let d = args["delta"]?.intValue else { return missing("delta") }
            let output = args["output_id"]?.stringValue
            return await outputCommand(env, output: output) { try await $0.setVolume(.delta(d), zone: nil, output: output) }
        },
        ToolDefinition(
            name: "seek",
            description: "Jump to a position (in seconds) in the current track.",
            inputSchema: objectSchema([
                "seconds": property("integer", "Absolute position in seconds from track start."),
                "zone_id": zoneIdProperty,
            ], required: ["seconds"]),
            readOnly: false
        ) { args, env in
            guard let seconds = args["seconds"]?.intValue else { return missing("seconds") }
            let zone = args["zone_id"]?.stringValue
            return await command(env) { try await $0.seek(seconds: seconds, zone: zone) }
        },
        groupTool(
            "group_outputs",
            "Combine multiple outputs into a single synchronized zone for multi-room playback. Each output_id comes from list_zones (each zone's `outputs` array). After grouping, list_zones reflects the new combined zone.",
            idsDescription: "Output ids to combine. Get them from list_zones.", group: true),
        groupTool(
            "ungroup_outputs", "Split the named outputs back into separate zones. Inverse of group_outputs.",
            idsDescription: "Output ids to ungroup.", group: false),
        ToolDefinition(
            name: "transfer_zone",
            description: "Move playback (queue + position + state) from one zone to another. The source zone stops; the destination zone starts where the source left off. Useful for 'move the music to the living room'.",
            inputSchema: objectSchema([
                "from_zone_id": property("string", "Source zone to move playback FROM."),
                "to_zone_id": property("string", "Destination zone to move playback TO."),
            ], required: ["from_zone_id", "to_zone_id"]),
            readOnly: false
        ) { args, env in
            guard let from = args["from_zone_id"]?.stringValue else { return missing("from_zone_id") }
            guard let to = args["to_zone_id"]?.stringValue else { return missing("to_zone_id") }
            return await command(env) { try await $0.transfer(from: from, to: to) }
        },
        ToolDefinition(
            name: "play_from_queue",
            description: "Jump to a specific item already in the queue. The queue_item_id comes from get_queue's items.",
            inputSchema: objectSchema([
                "queue_item_id": property("integer", "Queue item ID returned by get_queue."),
                "zone_id": zoneIdProperty,
            ], required: ["queue_item_id"]),
            readOnly: false
        ) { args, env in
            guard let qid = args["queue_item_id"]?.intValue else { return missing("queue_item_id") }
            let zone = args["zone_id"]?.stringValue
            return await command(env) { try await $0.playFromQueue(id: qid, zone: zone) }
        },
        ToolDefinition(
            name: "get_queue",
            description: "Returns the upcoming tracks in a zone's playback queue. Useful for 'what's next?' / 'how long until X?'.",
            inputSchema: objectSchema([
                "zone_id": zoneIdProperty,
                "limit": property("integer", "Max queue items to return (default 100)."),
            ]),
            readOnly: true
        ) { args, env in
            let zone = args["zone_id"]?.stringValue
            let limit = args["limit"]?.intValue ?? 100
            return await withHub(env) { hub in
                .json(.object(try valueObject(try await hub.queue(zone: zone, limit: limit))))
            }
        },
    ]
}

private func groupTool(_ name: String, _ description: String, idsDescription: String, group: Bool) -> ToolDefinition {
    ToolDefinition(
        name: name, description: description,
        inputSchema: objectSchema([
            "output_ids": .object([
                "type": .string("array"),
                "items": .object(["type": .string("string")]),
                "description": .string(idsDescription),
            ]),
        ], required: ["output_ids"]),
        readOnly: false
    ) { args, env in
        guard let arr = args["output_ids"]?.arrayValue, !arr.isEmpty else {
            return .failure("Missing required argument: output_ids (non-empty array)")
        }
        let ids = arr.compactMap { $0.stringValue }
        guard ids.count == arr.count else { return .failure("output_ids must be an array of strings") }
        return await command(env) { hub in
            if group { try await hub.group(outputs: ids) } else { try await hub.ungroup(outputs: ids) }
        }
    }
}
