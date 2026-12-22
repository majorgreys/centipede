import Foundation
import CentipedeCore

/// How a proposed tool call affects what is playing.
public enum CallKind: Sendable, Equatable {
    case read
    case change
    /// Would disturb playback that is going on right now.
    case interrupt
}

public struct OutputState: Sendable {
    public var id: String
    public var volume: Int?

    public init(id: String, volume: Int?) {
        self.id = id
        self.volume = volume
    }
}

public struct ZoneState: Sendable {
    public var id: String
    public var playing: Bool
    public var outputs: [OutputState]

    public init(id: String, playing: Bool, outputs: [OutputState]) {
        self.id = id
        self.playing = playing
        self.outputs = outputs
    }
}

/// What the zones were doing when the ask started.
public struct ZoneSnapshot: Sendable {
    public var zones: [ZoneState]
    public var targetZone: String?
    public var hqplayerPlaying: Bool

    public init(zones: [ZoneState], targetZone: String?, hqplayerPlaying: Bool) {
        self.zones = zones
        self.targetZone = targetZone
        self.hqplayerPlaying = hqplayerPlaying
    }
}

/// Sorts a proposed tool call into read, change or interrupt. Pure: no hub calls.
public enum ToolClassifier {
    /// Volume moves within this many steps of the current level count as a change.
    private static let volumeWindow = 10

    private static let reads: Set<String> = [
        "now_playing", "list_zones", "get_queue", "search", "browse_library", "list_playlists",
        "library_search", "library_artist", "library_album", "library_stats", "library_random",
        "recent_history", "history_for_artist", "history_for_album", "played_today", "last_played",
        "apply_mood", "listens_top", "listens_recent", "listens_loved", "listens_now",
        "hqplayer_status", "hqplayer_info",
    ]

    private static let changes: Set<String> = [
        "resume", "pause", "mute", "set_shuffle", "set_repeat", "set_auto_radio", "hqplayer_pause",
        "select_zone", "library_rebuild",
    ]

    private static let zoneInterrupts: Set<String> = [
        "next", "previous", "seek", "play_from_queue",
    ]

    private static let hqplayerInterrupts: Set<String> = [
        "hqplayer_play", "hqplayer_stop", "hqplayer_next", "hqplayer_previous", "hqplayer_seek",
        "hqplayer_set_filter", "hqplayer_set_shaping", "hqplayer_set_rate", "hqplayer_set_mode",
        "hqplayer_apply_profile", "hqplayer_set_volume",
    ]

    /// nil only for an unknown tool.
    public static func classify(
        _ name: String, _ args: [String: JSONValue], in snapshot: ZoneSnapshot
    ) -> CallKind? {
        if reads.contains(name) || name.hasPrefix("hqplayer_list_") { return .read }
        if changes.contains(name) { return .change }

        switch name {
        case "play", "play_browse_item":
            let action = args["action"]?.stringValue ?? "play_now"
            if action == "queue_next" || action == "add_to_queue" { return .change }
            return interrupt(if: zonePlaying(args["zone_id"]?.stringValue ?? snapshot.targetZone, snapshot))
        case "set_volume":
            return volume(args, target: args["value"]?.intValue, relative: false, snapshot)
        case "adjust_volume":
            return volume(args, target: args["delta"]?.intValue, relative: true, snapshot)
        case "transfer_zone":
            let ids = [args["from_zone_id"]?.stringValue, args["to_zone_id"]?.stringValue].compactMap { $0 }
            return interrupt(if: ids.contains { zonePlaying($0, snapshot) })
        case "group_outputs", "ungroup_outputs":
            let outputs = args["output_ids"]?.arrayValue?.compactMap { $0.stringValue } ?? []
            let zones = snapshot.zones.filter { z in z.outputs.contains { outputs.contains($0.id) } }
            return interrupt(if: zones.contains { $0.playing })
        default:
            break
        }

        if zoneInterrupts.contains(name) {
            return interrupt(if: zonePlaying(args["zone_id"]?.stringValue ?? snapshot.targetZone, snapshot))
        }
        if name == "hqplayer_set_volume" { return interrupt(if: snapshot.hqplayerPlaying) }
        if hqplayerInterrupts.contains(name) { return interrupt(if: snapshot.hqplayerPlaying) }
        return nil
    }

    private static func interrupt(if playing: Bool) -> CallKind { playing ? .interrupt : .change }

    private static func zonePlaying(_ id: String?, _ snapshot: ZoneSnapshot) -> Bool {
        guard let id else { return false }
        return snapshot.zones.first { $0.id == id }?.playing ?? false
    }

    /// Volume is a plain change when the new level is within the window of the current one;
    /// otherwise (or when the current level is unknown) it interrupts if its zone is playing.
    private static func volume(
        _ args: [String: JSONValue], target: Int?, relative: Bool, _ snapshot: ZoneSnapshot
    ) -> CallKind {
        var zone: ZoneState?
        var output: OutputState?
        if let outputId = args["output_id"]?.stringValue {
            zone = snapshot.zones.first { $0.outputs.contains { $0.id == outputId } }
            output = zone?.outputs.first { $0.id == outputId }
        }
        if zone == nil {
            // No (known) output given: the target zone's first output, or its unknown level.
            zone = snapshot.zones.first { $0.id == snapshot.targetZone }
            output = args["output_id"] == nil ? zone?.outputs.first : nil
        }
        let playing = zone?.playing ?? false
        guard let target else { return interrupt(if: playing) }
        let step: Int?
        if relative {
            step = abs(target)
        } else if let current = output?.volume {
            step = abs(target - current)
        } else {
            step = nil
        }
        if let step, step <= volumeWindow { return .change }
        return interrupt(if: playing)
    }
}
