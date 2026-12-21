import Foundation
import CentipedeHub

/// Every tool, in the order they are listed to clients.
public enum ToolCatalog {
    /// The tools that are always offered.
    public static let base: [ToolDefinition] = zoneTools + libraryTools + hqplayerTools

    /// Everything, with `listens_*` for every service.
    public static let all: [ToolDefinition] = base + listens(sources: ListenSource.allCases)

    public static func named(_ name: String) -> ToolDefinition? {
        all.first { $0.name == name }
    }
}
