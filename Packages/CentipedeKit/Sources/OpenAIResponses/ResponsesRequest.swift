import Foundation
import CentipedeCore

/// A `POST /v1/responses` request body. Hand-written because the OpenAPI
/// generator drops fields of `CreateResponse`; see scripts/openai-spec.sh.
/// Nil optionals are omitted.
public struct ResponsesRequest: Encodable, Sendable {
    public var model: String
    public var instructions: String
    public var input: [InputItem]
    public var tools: [Tool]
    public var store: Bool = false
    public var stream: Bool = true
    public var reasoning: Reasoning?
    public var include: [String]?
    public var parallelToolCalls: Bool?
    /// `"auto"`, `"required"`, or a tool object; nil leaves the server default.
    public var toolChoice: JSONValue?

    public init(
        model: String, instructions: String, input: [InputItem], tools: [Tool],
        store: Bool = false, stream: Bool = true, reasoning: Reasoning? = nil,
        include: [String]? = nil, parallelToolCalls: Bool? = nil, toolChoice: JSONValue? = nil
    ) {
        self.model = model; self.instructions = instructions; self.input = input
        self.tools = tools; self.store = store; self.stream = stream
        self.reasoning = reasoning; self.include = include
        self.parallelToolCalls = parallelToolCalls
        self.toolChoice = toolChoice
    }

    enum CodingKeys: String, CodingKey {
        case model, instructions, input, tools, store, stream, reasoning, include
        case parallelToolCalls = "parallel_tool_calls"
        case toolChoice = "tool_choice"
    }
}

public struct Reasoning: Encodable, Sendable {
    public var effort: String
    public init(effort: String) { self.effort = effort }
}

public enum InputItem: Encodable, Sendable {
    case userText(String)
    case functionCall(callId: String, namespace: String?, name: String, arguments: String)
    case functionCallOutput(callId: String, output: String)
    case raw(JSONValue)

    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(_ s: String) { stringValue = s }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    private struct TextPart: Encodable {
        let type = "input_text"
        let text: String
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .raw(let v):
            try v.encode(to: encoder)
        case .userText(let text):
            var c = encoder.container(keyedBy: Key.self)
            try c.encode("message", forKey: Key("type"))
            try c.encode("user", forKey: Key("role"))
            try c.encode([TextPart(text: text)], forKey: Key("content"))
        case .functionCall(let callId, let namespace, let name, let arguments):
            var c = encoder.container(keyedBy: Key.self)
            try c.encode("function_call", forKey: Key("type"))
            try c.encode(callId, forKey: Key("call_id"))
            try c.encodeIfPresent(namespace, forKey: Key("namespace"))
            try c.encode(name, forKey: Key("name"))
            try c.encode(arguments, forKey: Key("arguments"))
        case .functionCallOutput(let callId, let output):
            var c = encoder.container(keyedBy: Key.self)
            try c.encode("function_call_output", forKey: Key("type"))
            try c.encode(callId, forKey: Key("call_id"))
            try c.encode(output, forKey: Key("output"))
        }
    }
}

public enum Tool: Encodable, Sendable {
    case namespace(name: String, description: String, tools: [FunctionTool])

    private enum CodingKeys: String, CodingKey { case type, name, description, tools }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .namespace(let name, let description, let tools):
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode("namespace", forKey: .type)
            try c.encode(name, forKey: .name)
            try c.encode(description, forKey: .description)
            try c.encode(tools, forKey: .tools)
        }
    }
}

public struct FunctionTool: Encodable, Sendable {
    public var name: String
    public var description: String
    public var parameters: JSONValue
    public var strict: Bool

    public init(name: String, description: String, parameters: JSONValue, strict: Bool = true) {
        self.name = name; self.description = description
        self.parameters = parameters; self.strict = strict
    }

    private enum CodingKeys: String, CodingKey { case type, name, description, parameters, strict }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode("function", forKey: .type)
        try c.encode(name, forKey: .name)
        try c.encode(description, forKey: .description)
        try c.encode(parameters, forKey: .parameters)
        try c.encode(strict, forKey: .strict)
    }
}
