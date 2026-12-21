import Foundation
import OpenAIResponses

/// Splits a server-sent-event byte stream into JSON event payloads.
struct SSEParser {
    private var data: [String] = []

    /// Feeds one line (without its terminator); returns a payload when a
    /// blank line completes an event.
    mutating func feed(line: String) -> String? {
        if line.isEmpty { return flush() }
        guard line.hasPrefix("data:") else { return nil }
        var value = line.dropFirst(5)
        if value.first == " " { value = value.dropFirst() }
        data.append(String(value))
        return nil
    }

    /// The pending event at end of stream, if it had data.
    mutating func flush() -> String? {
        defer { data = [] }
        guard !data.isEmpty else { return nil }
        let payload = data.joined(separator: "\n")
        return payload == "[DONE]" ? nil : payload
    }
}

/// Accumulates one turn from decoded stream events.
struct ResponseEvents {
    private(set) var text = ""
    private(set) var calls: [FunctionCall] = []
    private(set) var reasoning: [JSONValue] = []
    private(set) var completed = false
    private var sawDelta = false

    /// Applies one event; throws for failed/incomplete/error events.
    mutating func apply(_ event: JSONValue) throws {
        guard case .string(let type)? = event["type"] else { return }
        switch type {
        case "response.output_text.delta":
            if let d = event["delta"]?.stringValue { text += d; sawDelta = true }
        case "response.completed":
            complete(event["response"])
        case "response.failed":
            throw ChatGPTError.streamFailed(code: event["response"]?["error"]?["code"]?.stringValue)
        case "response.incomplete":
            throw ChatGPTError.streamIncomplete
        case "error":
            throw ChatGPTError.streamFailed(code: event["code"]?.stringValue ?? event["error"]?["code"]?.stringValue)
        default:
            break
        }
    }

    private mutating func complete(_ response: JSONValue?) {
        completed = true
        guard case .array(let output)? = response?["output"] else { return }
        var fromMessages = ""
        for item in output {
            switch item["type"]?.stringValue {
            case "function_call":
                guard let callId = item["call_id"]?.stringValue, let name = item["name"]?.stringValue else { continue }
                calls.append(FunctionCall(callId: callId, namespace: item["namespace"]?.stringValue,
                                          name: name, arguments: item["arguments"]?.stringValue ?? ""))
            case "reasoning":
                reasoning.append(item)
            case "message":
                if case .array(let parts)? = item["content"] {
                    for p in parts where p["type"]?.stringValue == "output_text" {
                        fromMessages += p["text"]?.stringValue ?? ""
                    }
                }
            default:
                break
            }
        }
        if !sawDelta { text = fromMessages }
    }
}
