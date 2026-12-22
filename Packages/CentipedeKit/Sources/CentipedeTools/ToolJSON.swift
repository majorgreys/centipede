import Foundation
import CentipedeCore
import CentipedeHub
import CentipedeHubClient

/// A hub model as a `JSONValue` object: its endpoint JSON (snake_case keys,
/// explicit nulls) decoded back, ready to be reshaped.
func valueObject<T: Encodable>(_ model: T) throws -> [String: JSONValue] {
    do {
        let data = try HubJSON.encoder.encode(model)
        guard case .object(let o) = try JSONDecoder().decode(JSONValue.self, from: data) else {
            throw HubClientError.hub(HubError(.upstreamError, "unexpected response from hub"))
        }
        return o
    } catch let e as HubClientError {
        throw e
    } catch {
        throw HubClientError.hub(HubError(.upstreamError, "unexpected response from hub"))
    }
}

/// `value` (an array of objects) with `keys` removed from each element.
func stripKeys(_ value: JSONValue?, _ keys: [String]) -> [JSONValue] {
    (value?.arrayValue ?? []).map { item in
        guard case .object(var o) = item else { return item }
        for k in keys { o[k] = nil }
        return .object(o)
    }
}

/// Removes the hub's own failure label ("Search failed: ", "browse failed: ",
/// "HQPlayer set filter failed: ", ...) from an upstream error message.
func stripHubLabel(_ message: String) -> String {
    for label in ["Search failed: ", "Browse failed: ", "browse failed: ", "playlists failed: ",
                  "play failed: ", "library query failed: "] where message.hasPrefix(label) {
        return String(message.dropFirst(label.count))
    }
    if message.hasPrefix("HQPlayer "), let r = message.range(of: " failed: ") {
        return String(message[r.upperBound...])
    }
    return message
}

func invalidAction(_ s: String) -> String {
    "Invalid action '\(s)'. Allowed: play_now, queue_next, add_to_queue, start_radio."
}
