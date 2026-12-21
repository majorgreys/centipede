import Foundation

/// Every tool, in the order they are listed to clients.
public enum ToolCatalog {
    public static let all: [ToolDefinition] = zoneTools

    public static func named(_ name: String) -> ToolDefinition? {
        all.first { $0.name == name }
    }
}
