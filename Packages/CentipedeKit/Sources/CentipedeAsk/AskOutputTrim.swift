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

    /// Fields the model never needs: Roon keys go stale, ids mean nothing to
    /// it, and images are no use.
    static func isDropped(_ key: String) -> Bool {
        key == "id" || key == "hint" || key.hasSuffix("_key") || key.hasSuffix("_id")
    }

    /// The text the model gets from an ask lookup: keys, ids and images
    /// dropped at every level, Roon's `[[id|Name]]` markup reduced to `Name`,
    /// and every array cut to `maxItems` plus `{"more": N}`.
    public static func render(_ result: ToolResult, maxItems: Int) -> String {
        switch result {
        case .json(let v): return encode(lookup(v, maxItems: maxItems))
        case .failure(let message): return encode(.object(["error": .string(message)]))
        }
    }

    private static func lookup(_ value: JSONValue, maxItems: Int) -> JSONValue {
        switch value {
        case .object(let o):
            return .object(o.filter { !isDropped($0.key) }.mapValues { lookup($0, maxItems: maxItems) })
        case .array(let items):
            var out = items.prefix(maxItems).map { lookup($0, maxItems: maxItems) }
            if items.count > maxItems { out.append(.object(["more": .number(Double(items.count - maxItems))])) }
            return .array(out)
        case .string(let s):
            return .string(stripMarkup(s))
        default:
            return value
        }
    }

    /// `[[123|Kali Malone]]` → `Kali Malone`.
    static func stripMarkup(_ s: String) -> String {
        guard s.contains("[[") else { return s }
        return s.replacingOccurrences(of: #"\[\[[^\]|]*\|([^\]]*)\]\]"#, with: "$1", options: .regularExpression)
    }

    /// The text the model gets as the call's output.
    public static func renderLegacy(_ result: ToolResult) -> String {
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
