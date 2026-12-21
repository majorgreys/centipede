import Foundation
import CentipedeCore
import OpenAIResponses

/// Splits a server-sent-event byte stream into event payloads, per the SSE
/// spec: LF, CRLF and bare CR end lines, a leading UTF-8 BOM is dropped,
/// `data` lines (also a bare `data`) accumulate until a blank line, and every
/// other field, comments and a `[DONE]` payload are ignored.
struct SSEParser {
    private var line: [UInt8] = []
    private var data: [String] = []
    private var afterCR = false
    private var atStart = true

    /// Feeds one byte; returns a payload when it completes an event.
    mutating func feed(byte: UInt8) -> String? {
        if afterCR { afterCR = false; if byte == 0x0A { return nil } }
        if byte == 0x0A || byte == 0x0D {
            afterCR = byte == 0x0D
            return endLine()
        }
        line.append(byte)
        return nil
    }

    /// End of stream: an unterminated last line counts, and a pending event
    /// with data is dispatched.
    mutating func finish() -> String? {
        if !line.isEmpty, let payload = endLine() { return payload }
        return dispatch()
    }

    private mutating func endLine() -> String? {
        var bytes = line
        line.removeAll(keepingCapacity: true)
        if atStart {
            atStart = false
            if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
        }
        if bytes.isEmpty { return dispatch() }
        let text = String(decoding: bytes, as: UTF8.self)
        let field: Substring, value: Substring
        if let colon = text.firstIndex(of: ":") {
            field = text[..<colon]
            var v = text[text.index(after: colon)...]
            if v.first == " " { v = v.dropFirst() }
            value = v
        } else {
            field = Substring(text); value = ""
        }
        if field == "data" { data.append(String(value)) }
        return nil
    }

    private mutating func dispatch() -> String? {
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
