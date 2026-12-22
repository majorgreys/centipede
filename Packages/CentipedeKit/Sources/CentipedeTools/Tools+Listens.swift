import Foundation
import CentipedeCore
import CentipedeHub

private let listensScope = "Reads the user's scrobble service (ListenBrainz or Last.fm: every player they use), " +
    "not Roon's own history in Centipede (use recent_history / history_for_artist for that)."

private struct BadArgument: Error { let message: String }

private func choice<T: RawRepresentable & CaseIterable>(
    _ args: [String: JSONValue], _ name: String, _: T.Type
) throws -> T? where T.RawValue == String {
    guard let raw = args[name]?.stringValue else { return nil }
    guard let v = T(rawValue: raw) else {
        let allowed = T.allCases.map(\.rawValue).joined(separator: ", ")
        throw BadArgument(message: "Unknown \(name) '\(raw)'. Allowed: \(allowed)")
    }
    return v
}

/// A `listens_*` tool: refuses when no listening service is configured,
/// validates the shared `source` / `type` / `period` / `limit` arguments, then
/// hands them to `body`.
private func listensTool(
    _ name: String, _ description: String, properties: [String: JSONValue], required: [String] = [],
    _ body: @escaping @Sendable (
        _ hub: any HubAPI, _ type: ListensType?, _ period: ListensPeriod, _ limit: Int, _ source: ListenSource?
    ) async throws -> ToolResult
) -> ToolDefinition {
    ToolDefinition(
        name: name, description: description,
        inputSchema: objectSchema(properties, required: required), readOnly: true
    ) { args, env in
        guard !configuredListenSources(in: env.configDir).isEmpty else {
            let hints = ListenSource.allCases.map { env.configDir.appendingPathComponent($0.configFile).path }
            return .failure(
                "Listening stats aren't set up. Create \(hints[0]) ({\"username\": \"...\", \"token\": \"...\"}, token optional) " +
                "or \(hints[1]) ({\"apiKey\": \"...\", \"username\": \"...\"}). The listens_* tools appear once " +
                "the client refreshes its tool list (or restart the MCP server).")
        }
        let source: ListenSource?, type: ListensType?, period: ListensPeriod
        do {
            source = try choice(args, "source", ListenSource.self)
            type = try choice(args, "type", ListensType.self)
            period = try choice(args, "period", ListensPeriod.self) ?? .month
        } catch let e as BadArgument {
            return .failure(e.message)
        } catch {
            return .failure(error.localizedDescription)
        }
        let limit = args["limit"]?.intValue.map { max(1, min(200, $0)) } ?? 50
        return await withHub(env) { hub in try await body(hub, type, period, limit, source) }
    }
}

extension ToolCatalog {
    /// The four `listens_*` tools with `source` limited to `sources`.
    static func listens(sources: [ListenSource]) -> [ToolDefinition] {
        guard !sources.isEmpty else { return [] }
        let defaultNote = sources.count > 1
            ? "Default: \(sources[0].rawValue) (both are set up)."
            : "Default and only choice: \(sources[0].rawValue)."
        let source = property(
            "string", "Which service to read. \(defaultNote)", enumValues: sources.map(\.rawValue))
        let limit = property("integer", "Max items to return (default 50, max 200).")
        return [
            listensTool(
                "listens_top",
                "Top artists, albums or tracks the user listened to over a period, with play counts. \(listensScope)",
                properties: [
                    "type": property("string", "What to rank.", enumValues: ListensType.allCases.map(\.rawValue)),
                    "period": property(
                        "string",
                        "Time window, default month. this_week, this_month and this_year are ListenBrainz only. " +
                        "ListenBrainz may answer pending: true (stats not calculated yet) for short periods.",
                        enumValues: ListensPeriod.allCases.map(\.rawValue)),
                    "limit": limit, "source": source,
                ],
                required: ["type"]
            ) { hub, type, period, limit, source in
                guard let type else { return missing("type") }
                return .json(.object(try valueObject(
                    try await hub.listensTop(type: type, period: period, limit: limit, source: source))))
            },
            listensTool(
                "listens_recent",
                "The user's most recent listens, newest first, with when each was played. \(listensScope)",
                properties: ["limit": limit, "source": source]
            ) { hub, _, _, limit, source in
                .json(.object(try valueObject(try await hub.listensRecent(limit: limit, source: source))))
            },
            listensTool(
                "listens_loved", "Tracks the user has loved. \(listensScope)",
                properties: ["limit": limit, "source": source]
            ) { hub, _, _, limit, source in
                .json(.object(try valueObject(try await hub.listensLoved(limit: limit, source: source))))
            },
            listensTool(
                "listens_now",
                "What the user's scrobble service shows as playing now, on any player (item is null when nothing is). " +
                "For Roon's own zones use now_playing. \(listensScope)",
                properties: ["source": source]
            ) { hub, _, _, _, source in
                .json(.object(try valueObject(try await hub.listensNow(source: source))))
            },
        ]
    }

    /// The tools to list given what is configured in `configDir`: the base
    /// tools, plus `listens_*` only when ListenBrainz or Last.fm is set up.
    public static func visible(configDir: URL) -> [ToolDefinition] {
        let sources = configuredListenSources(in: configDir)
        return base + (sources.isEmpty ? [] : listens(sources: sources))
    }
}
