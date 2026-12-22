import Foundation
import CentipedeCore
import CentipedeTools

/// Shrinks a lookup result before it goes to the model (the MCP keeps the
/// full output).
public enum AskOutputTrim {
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

    private static func encode(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else { return #"{"error":"unencodable result"}"# }
        return String(decoding: data, as: UTF8.self)
    }
}
