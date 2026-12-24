import Foundation
import CentipedeCore
import CentipedeHub
import CentipedeHubClient

/// What a tool reports when the app (the hub) isn't running. Callers that
/// build their own `HubClient` return this when `HubClient.fromConfig` throws.
let notRunningMessage = "Centipede isn't running (start the app)."

/// The hub's own error, from either form a handler sees it in (thrown by an
/// in-process hub, or wrapped by the HTTP client). Nil for anything else.
enum ToolErrors {
    static func normalize(_ error: Error) -> HubError? {
        switch error {
        case let e as HubError: return e
        case HubClientError.hub(let e): return e
        default: return nil
        }
    }
}

/// Maps a hub failure to the one-line message the tools have always
/// returned, with the tool's own prefix where it had one. A hub that isn't
/// running reads the same for every tool, prefix or not.
public func failureMessage(_ error: Error, prefix: String? = nil, configDir: URL) -> String {
    if case HubClientError.notRunning = error { return notRunningMessage }
    if let e = ToolErrors.normalize(error) {
        if e.message.hasPrefix("HQPlayer isn't configured") {
            return "HQPlayer not configured. Set host in \(configDir.appendingPathComponent("hqplayer.json").path)."
        }
        if e.message == "no zones available" {
            return "No zone available. Use select_zone or list_zones first."
        }
        // Already a whole sentence about HQPlayer; a "HQPlayer status
        // failed: " prefix would only repeat it.
        if e == HubError.hqplayerTimedOut { return e.message }
        // The prefix only ever fronted upstream failures; the hub labels
        // those itself, so drop its label before adding ours.
        guard e.code == .upstreamError, let prefix else { return e.message }
        return prefix + stripHubLabel(e.message)
    }
    return prefix.map { "\($0)\(error.localizedDescription)" } ?? error.localizedDescription
}

/// Runs `body` against the environment's hub; any failure becomes a failure result.
func withHub(
    _ env: ToolEnvironment, _ prefix: String? = nil,
    _ body: (any HubAPI) async throws -> ToolResult
) async -> ToolResult {
    do {
        return try await body(env.hub)
    } catch {
        return .failure(failureMessage(error, prefix: prefix, configDir: env.configDir))
    }
}

/// A tool whose result is just `{"ok": true}`.
func command(
    _ env: ToolEnvironment, _ prefix: String? = nil,
    _ body: (any HubAPI) async throws -> Void
) async -> ToolResult {
    await withHub(env, prefix) { hub in
        try await body(hub)
        return .json(.object(["ok": .bool(true)]))
    }
}

/// Like `command`, for tools that default to the zone's first output.
func outputCommand(
    _ env: ToolEnvironment, output: String?,
    _ body: (any HubAPI) async throws -> Void
) async -> ToolResult {
    await withHub(env) { hub in
        do {
            try await body(hub)
            return .json(.object(["ok": .bool(true)]))
        } catch let error where output == nil {
            if let e = ToolErrors.normalize(error), e.code == .notFound,
               e.message == "no zones available" || e.message.hasSuffix("has no outputs") {
                return .failure("No output available. Specify output_id or select a zone.")
            }
            throw error
        }
    }
}
