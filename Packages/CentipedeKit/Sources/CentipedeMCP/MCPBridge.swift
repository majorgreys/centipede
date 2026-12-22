import Foundation
import MCP
import CentipedeCore
import CentipedeTools

/// `CentipedeTools` speaks `JSONValue`; the MCP SDK speaks `Value`.
func mcpValue(_ v: JSONValue) -> Value {
    switch v {
    case .null: return .null
    case .bool(let b): return .bool(b)
    case .number:
        if let i = v.intValue { return .int(i) }
        return .double(v.doubleValue ?? 0)
    case .string(let s): return .string(s)
    case .array(let a): return .array(a.map(mcpValue))
    case .object(let o): return .object(o.mapValues(mcpValue))
    }
}

func jsonValue(_ v: Value) -> JSONValue {
    switch v {
    case .null: return .null
    case .bool(let b): return .bool(b)
    case .int(let i): return .number(Double(i))
    case .double(let d): return .number(d)
    case .string(let s): return .string(s)
    case .data(_, let d): return .string(d.base64EncodedString())
    case .array(let a): return .array(a.map(jsonValue))
    case .object(let o): return .object(o.mapValues(jsonValue))
    }
}

func mcpTool(_ d: ToolDefinition) -> Tool {
    Tool(
        name: d.name,
        description: d.description,
        inputSchema: mcpValue(d.inputSchema),
        annotations: .init(readOnlyHint: d.readOnly, destructiveHint: false)
    )
}

func mcpResult(_ r: ToolResult) -> CallTool.Result {
    switch r {
    case .json(let v):
        let json = try? JSONSerialization.data(withJSONObject: foundationValue(v), options: [.sortedKeys])
        let text = json.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return .init(content: [.text(text: text, annotations: nil, _meta: nil)])
    case .failure(let message):
        return .init(content: [.text(text: message, annotations: nil, _meta: nil)], isError: true)
    }
}

/// Recursively converts a `JSONValue` to a Foundation JSON-compatible `Any`,
/// keeping integral numbers as integers.
private func foundationValue(_ v: JSONValue) -> Any {
    switch v {
    case .null: return NSNull()
    case .bool(let b): return b
    case .number(let n): return v.intValue ?? n
    case .string(let s): return s
    case .array(let a): return a.map(foundationValue)
    case .object(let o): return o.mapValues(foundationValue)
    }
}
