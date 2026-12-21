import Foundation
import CentipedeCore
import CentipedeHub

/// What a tool handler runs against: the hub and the config directory (the
/// "not set up" messages name paths in it).
public struct ToolEnvironment: Sendable {
    public let hub: any HubAPI
    public let configDir: URL

    public init(hub: any HubAPI, configDir: URL) {
        self.hub = hub
        self.configDir = configDir
    }
}

/// What a tool hands back: a JSON value, or the one-line failure message the
/// tool reports to its caller.
public enum ToolResult: Sendable, Equatable {
    case json(JSONValue)
    case failure(String)
}

/// One tool, independent of how it is served (MCP, the ask loop).
public struct ToolDefinition: Sendable {
    public let name: String
    public let description: String
    public let inputSchema: JSONValue
    public let readOnly: Bool
    public let run: @Sendable (_ args: [String: JSONValue], _ env: ToolEnvironment) async -> ToolResult

    public init(
        name: String,
        description: String,
        inputSchema: JSONValue,
        readOnly: Bool,
        run: @escaping @Sendable (_ args: [String: JSONValue], _ env: ToolEnvironment) async -> ToolResult
    ) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
        self.readOnly = readOnly
        self.run = run
    }
}
