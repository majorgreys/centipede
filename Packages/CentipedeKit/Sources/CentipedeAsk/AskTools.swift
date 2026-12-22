import Foundation
import CentipedeCore
import CentipedeHub
import CentipedeTools

/// One lookup the ask offers the model: its own short, strict schema, mapped
/// onto a read-only catalog tool with limits Centipede sets.
public struct AskTool: Sendable {
    public let spec: ToolSpec
    /// The `ToolCatalog` tool that answers it.
    public let catalogName: String
    /// Merged over the model's arguments, so the model can't change them.
    public let fixedArgs: [String: JSONValue]
    /// Arrays in the result are cut to this many items.
    public let maxItems: Int
}

/// The lookups an ask offers. All are read-only: the model only finds music,
/// and `choose` (see `AskChoose`) is how it says what to play.
public enum AskTools {
    /// Always: Roon search, the library, history and playlists. With
    /// ListenBrainz or Last.fm set up: `listens_top` and `listens_loved`. With
    /// mood files: `mood`.
    public static func offered(configDir: URL, moods: [String]) -> [AskTool] {
        var tools = [
            tool("search", "Search Roon, library and streaming, for artists, albums and tracks. No years.",
                 ["query": string], catalog: "search", fixed: ["limit": .number(8)], maxItems: 8),
            tool("library_artist", "One artist in the user's library with their albums and years, newest first.",
                 ["name": string], catalog: "library_artist", maxItems: 40),
            tool("library_album", "One album in the user's library with its tracks in order.",
                 ["title": string, "artist": nullableString], catalog: "library_album", maxItems: 30),
            tool("library_random", "Random tracks from the user's library, for \"surprise me\".",
                 [:], catalog: "library_random", fixed: ["limit": .number(10)], maxItems: 10),
            tool("recent_history", "What was played here recently, newest first.",
                 ["window": enumString(["1d", "7d", "30d"])], catalog: "recent_history",
                 fixed: ["limit": .number(30)], maxItems: 30),
            tool("list_playlists", "The user's Roon playlists by name.",
                 [:], catalog: "list_playlists", fixed: ["limit": .number(50)], maxItems: 50),
        ]
        if !configuredListenSources(in: configDir).isEmpty {
            tools.append(tool(
                "listens_top", "The user's most played artists, albums or tracks over a period.",
                ["type": enumString(ListensType.allCases.map(\.rawValue)),
                 "period": enumString(["week", "month", "year", "all_time"])],
                catalog: "listens_top", fixed: ["limit": .number(30)], maxItems: 30))
            tools.append(tool("listens_loved", "Tracks the user has marked as loved.",
                              [:], catalog: "listens_loved", fixed: ["limit": .number(30)], maxItems: 30))
        }
        if !moods.isEmpty {
            tools.append(tool(
                "mood", "The user's saved instructions for a named mood. Call it when the ask names one of the Moods.",
                ["name": enumString(moods)], catalog: "apply_mood", maxItems: 30))
        }
        return tools
    }

    /// Runs one call: the model's JSON arguments (nulls dropped) with the
    /// tool's fixed arguments over them, through the catalog handler, trimmed.
    public static func run(_ tool: AskTool, arguments: String, env: ToolEnvironment) async -> String {
        guard let parsed = try? JSONDecoder().decode(JSONValue.self, from: Data(arguments.utf8)),
              let object = parsed.objectValue else {
            return AskOutputTrim.render(.failure("Arguments weren't valid JSON."), maxItems: tool.maxItems)
        }
        guard let definition = ToolCatalog.named(tool.catalogName) else {
            return AskOutputTrim.render(.failure("Unknown tool."), maxItems: tool.maxItems)
        }
        var args = object.filter { $0.value != .null }
        args.merge(tool.fixedArgs) { _, fixed in fixed }
        return AskOutputTrim.render(await definition.run(args, env), maxItems: tool.maxItems)
    }

    // MARK: schema helpers

    private static let string: JSONValue = .object(["type": .string("string")])
    private static let nullableString: JSONValue = .object(["type": .array([.string("string"), .string("null")])])

    private static func enumString(_ values: [String]) -> JSONValue {
        .object(["type": .string("string"), "enum": .array(values.map { .string($0) })])
    }

    private static func tool(
        _ name: String, _ description: String, _ properties: [String: JSONValue], catalog: String,
        fixed: [String: JSONValue] = [:], maxItems: Int
    ) -> AskTool {
        let schema: JSONValue = .object([
            "type": .string("object"), "additionalProperties": .bool(false),
            "required": .array(properties.keys.sorted().map { .string($0) }),
            "properties": .object(properties),
        ])
        return AskTool(spec: ToolSpec(name: name, description: description, parameters: schema, strict: true),
                       catalogName: catalog, fixedArgs: fixed, maxItems: maxItems)
    }
}
