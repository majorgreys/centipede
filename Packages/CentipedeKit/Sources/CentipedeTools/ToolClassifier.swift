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

/// Net volume change per output since the ask started, so a run of small steps
/// is judged as the one big jump it adds up to. Pure value type: the caller records
/// each call it lets through.
public struct VolumeLedger: Sendable {
    private struct Entry: Sendable {
        var net: Int
        var unknown: Bool
    }

    private var entries: [String: Entry] = [:]

    public init() {}

    /// Notes a volume call that went ahead. Other tools are ignored.
    public mutating func record(name: String, args: [String: JSONValue], in snapshot: ZoneSnapshot) {
        guard let target = VolumeTarget(name, args, snapshot, self) else { return }
        entries[target.key] = Entry(net: target.net ?? 0, unknown: target.net == nil)
    }

    fileprivate func entry(_ key: String) -> (net: Int, unknown: Bool) {
        let e = entries[key]
        return (e?.net ?? 0, e?.unknown ?? false)
    }
}

/// The output a volume call touches and the net change from the start level it leaves behind.
private struct VolumeTarget {
    var key: String
    var zone: ZoneState?
    /// nil when the change can't be measured (unknown level or missing value).
    var net: Int?

    init?(_ name: String, _ args: [String: JSONValue], _ snapshot: ZoneSnapshot, _ ledger: VolumeLedger) {
        guard name == "set_volume" || name == "adjust_volume" else { return nil }
        var zone: ZoneState?
        var output: OutputState?
        var key: String
        if let outputId = args["output_id"]?.stringValue {
            zone = snapshot.zones.first { $0.outputs.contains { $0.id == outputId } }
            output = zone?.outputs.first { $0.id == outputId }
            key = output?.id ?? "unknown:\(outputId)"
            if zone == nil { zone = snapshot.zones.first { $0.id == snapshot.targetZone } }
        } else {
            zone = snapshot.zones.first { $0.id == snapshot.targetZone }
            output = zone?.outputs.first
            key = output?.id ?? "zone:\(snapshot.targetZone ?? "")"
        }
        self.key = key
        self.zone = zone
        let prior = ledger.entry(key)
        if name == "adjust_volume" {
            if prior.unknown { net = nil } else if let d = args["delta"]?.intValue { net = prior.net + d } else { net = nil }
        } else if let v = args["value"]?.intValue, let current = output?.volume {
            net = v - current
        } else {
            net = nil
        }
    }
}

/// Sorts a proposed tool call into read, change or interrupt. Pure: no hub calls.
public enum ToolClassifier {
    /// Volume moves within this many steps of the start level count as a change.
    private static let volumeWindow = 10

    private static let reads: Set<String> = [
        "now_playing", "list_zones", "get_queue", "search", "browse_library", "list_playlists",
        "library_search", "library_artist", "library_album", "library_stats", "library_random",
        "recent_history", "history_for_artist", "history_for_album", "played_today", "last_played",
        "apply_mood", "listens_top", "listens_recent", "listens_loved", "listens_now",
        "hqplayer_status", "hqplayer_info",
        "hqplayer_list_filters", "hqplayer_list_shapers", "hqplayer_list_rates",
        "hqplayer_list_modes", "hqplayer_list_profiles",
    ]

    private static let changes: Set<String> = [
        "resume", "pause", "mute", "set_shuffle", "set_repeat", "set_auto_radio", "hqplayer_pause",
        "select_zone", "library_rebuild",
    ]

    private static let zoneInterrupts: Set<String> = [
        "next", "previous", "seek", "play_from_queue",
    ]

    /// `hqplayer_set_volume` is here too: the snapshot has no HQPlayer level, so it can't be
    /// judged against a window and always counts as a big move.
    private static let hqplayerInterrupts: Set<String> = [
        "hqplayer_play", "hqplayer_stop", "hqplayer_next", "hqplayer_previous", "hqplayer_seek",
        "hqplayer_set_filter", "hqplayer_set_shaping", "hqplayer_set_rate", "hqplayer_set_mode",
        "hqplayer_apply_profile", "hqplayer_set_volume",
    ]

    /// nil only for an unknown tool.
    public static func classify(
        _ name: String, _ args: [String: JSONValue], in snapshot: ZoneSnapshot,
        ledger: VolumeLedger = VolumeLedger()
    ) -> CallKind? {
        if reads.contains(name) { return .read }
        if changes.contains(name) { return .change }

        switch name {
        case "play", "play_browse_item":
            let action = args["action"]?.stringValue ?? "play_now"
            if action == "queue_next" || action == "add_to_queue" { return .change }
            return interrupt(if: zonePlaying(args["zone_id"]?.stringValue, snapshot))
        case "set_volume", "adjust_volume":
            guard let t = VolumeTarget(name, args, snapshot, ledger) else { return nil }
            let playing = t.zone?.playing ?? anyPlaying(snapshot)
            if let net = t.net, abs(net) <= volumeWindow { return .change }
            return interrupt(if: playing)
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
            return interrupt(if: zonePlaying(args["zone_id"]?.stringValue, snapshot))
        }
        if hqplayerInterrupts.contains(name) { return interrupt(if: snapshot.hqplayerPlaying) }
        return nil
    }

    private static func interrupt(if playing: Bool) -> CallKind { playing ? .interrupt : .change }

    private static func anyPlaying(_ snapshot: ZoneSnapshot) -> Bool {
        snapshot.zones.contains { $0.playing }
    }

    /// The named zone, else the target zone; with neither, any playing zone counts.
    private static func zonePlaying(_ id: String?, _ snapshot: ZoneSnapshot) -> Bool {
        guard let id = id ?? snapshot.targetZone else { return anyPlaying(snapshot) }
        return snapshot.zones.first { $0.id == id }?.playing ?? false
    }
}
