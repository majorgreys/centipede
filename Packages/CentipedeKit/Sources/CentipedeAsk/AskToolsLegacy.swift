import Foundation
import CentipedeCore
import CentipedeTools

/// Which catalog tools an ask offers the model, how they are sent, and how a
/// call is pinned to the ask's zone before it is classified and run.
public enum AskToolsLegacy {
    /// Never offered: images are no use to the model, the zone is pinned for
    /// the whole ask, and a library rebuild is not something an ask should start.
    public static let excluded: Set<String> = ["get_image", "select_zone", "library_rebuild"]

    /// Tools that act on an output; they get the pinned zone's output when the
    /// model names none, so the classifier judges the output the hub acts on.
    public static let outputScoped: Set<String> = ["set_volume", "adjust_volume", "mute"]

    /// `ToolCatalog.visible(configDir:)` (which already gates `listens_*`),
    /// minus `excluded`, and minus `hqplayer_*` unless `hqplayer.json` has a
    /// non-empty host.
    public static func offered(configDir: URL) -> [ToolDefinition] {
        let hqplayer = hqplayerConfigured(configDir)
        return ToolCatalog.visible(configDir: configDir).filter { tool in
            !excluded.contains(tool.name) && (hqplayer || !tool.name.hasPrefix("hqplayer_"))
        }
    }

    /// The tools as the model sees them. Not strict: their schemas have optional properties.
    public static func specs(_ tools: [ToolDefinition]) -> [ToolSpec] {
        tools.map { ToolSpec(name: $0.name, description: $0.description, parameters: $0.inputSchema, strict: false) }
    }

    /// `args` with the pinned `zone` as `zone_id` when the tool's schema has a
    /// `zone_id` property and the model gave none, and with `output` as
    /// `output_id` for the `outputScoped` tools when they have none.
    public static func injectZone(
        _ args: [String: JSONValue], zone: String, output: String? = nil, into tool: ToolDefinition
    ) -> [String: JSONValue] {
        var args = args
        let properties = tool.inputSchema["properties"]
        if properties?["zone_id"] != nil, args["zone_id"] == nil {
            args["zone_id"] = .string(zone)
        }
        if outputScoped.contains(tool.name), let output, properties?["output_id"] != nil, args["output_id"] == nil {
            args["output_id"] = .string(output)
        }
        return args
    }

    /// The pinned zone's first output (what the hub picks for an output tool
    /// given only that zone), from the snapshot taken at ask start.
    public static func pinnedOutput(zone: String, in snapshot: ZoneSnapshot) -> String? {
        snapshot.zones.first { $0.id == zone }?.outputs.first?.id
    }

    /// The kind of a call for the confirm rule. A tool the classifier doesn't
    /// know (it returns nil) counts as `.interrupt`, so it is held, never run
    /// unasked. The loop rejects tools that weren't offered before this.
    ///
    /// Also held: a call whose `zone_id`, `from_zone_id` or `to_zone_id`
    /// isn't a zone in the snapshot (the hub also takes output ids there, so
    /// the classifier can't judge it), an `output_id` that isn't an output in
    /// the snapshot (same reason), and an output tool with no `output_id`
    /// (the pinned zone had no outputs, so the hub would pick one itself).
    /// Same for an `output_ids` array with any id not in the snapshot.
    public static func kind(
        _ name: String, _ args: [String: JSONValue], in snapshot: ZoneSnapshot, ledger: VolumeLedger
    ) -> CallKind {
        guard let kind = ToolClassifier.classify(name, args, in: snapshot, ledger: ledger) else { return .interrupt }
        if kind == .read { return .read }
        let zoneIds = Set(snapshot.zones.map(\.id))
        for key in ["zone_id", "from_zone_id", "to_zone_id"] {
            if let id = args[key]?.stringValue, !zoneIds.contains(id) { return .interrupt }
        }
        if let id = args["output_id"]?.stringValue,
           !snapshot.zones.contains(where: { $0.outputs.contains { $0.id == id } }) { return .interrupt }
        if let ids = args["output_ids"]?.arrayValue,
           ids.contains(where: { v in
               !snapshot.zones.contains { $0.outputs.contains { $0.id == v.stringValue } }
           }) { return .interrupt }
        if outputScoped.contains(name), args["output_id"] == nil { return .interrupt }
        return kind
    }

    static func hqplayerConfigured(_ configDir: URL) -> Bool {
        let file = configDir.appendingPathComponent("hqplayer.json", isDirectory: false)
        guard let data = try? Data(contentsOf: file),
              let json = try? JSONDecoder().decode(JSONValue.self, from: data),
              let host = json["host"]?.stringValue else { return false }
        return !host.isEmpty
    }
}
