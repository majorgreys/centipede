import Foundation
import CentipedeCore
import CentipedeTools

/// Shrinks a tool result before it goes to the model (the MCP keeps the full
/// output): arrays keep their first `maxItems` items plus `{"more": N}`, and
/// objects inside arrays keep only `keyFields`.
public enum AskOutputTrim {
    public static let maxItems = 20

    public static let keyFields: Set<String> = [
        "title", "subtitle", "item_key", "session_key", "hint", "id", "zone_id", "output_id",
        "queue_item_id", "display_name", "name", "artist", "album", "track", "state", "action",
        "volume", "value", "is_muted", "count", "total", "t", "year", "now_playing",
    ]

    /// Top-level objects keep every field, with their arrays (and those of
    /// nested objects) trimmed; a top-level array is trimmed itself.
    public static func trim(_ value: JSONValue) -> JSONValue {
        switch value {
        case .array(let items): return trimArray(items)
        case .object(let o): return .object(o.mapValues(trim))
        default: return value
        }
    }

    /// The text the model gets as the call's output.
    public static func render(_ result: ToolResult) -> String {
        switch result {
        case .json(let v): return encode(trim(v))
        case .failure(let message): return encode(.object(["error": .string(message)]))
        }
    }

    private static func trimArray(_ items: [JSONValue]) -> JSONValue {
        var out = items.prefix(maxItems).map(trimItem)
        if items.count > maxItems { out.append(.object(["more": .number(Double(items.count - maxItems))])) }
        return .array(out)
    }

    /// An object in an array keeps its key fields. One with none of them (a
    /// shape this list doesn't know) is kept whole rather than emptied.
    private static func trimItem(_ item: JSONValue) -> JSONValue {
        switch item {
        case .object(let o):
            let kept = o.filter { keyFields.contains($0.key) }
            return .object((kept.isEmpty ? o : kept).mapValues(trim))
        case .array(let a):
            return trimArray(a)
        default:
            return item
        }
    }

    private static func encode(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else { return #"{"error":"unencodable result"}"# }
        return String(decoding: data, as: UTF8.self)
    }
}
