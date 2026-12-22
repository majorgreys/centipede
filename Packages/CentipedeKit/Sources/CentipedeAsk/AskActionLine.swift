import Foundation
import CentipedeCore
import CentipedeTools

/// Names learned from this ask's tool results, for the action lines:
/// `item_key` → `title`, and zone id → display name.
public struct AskTitles: Sendable, Equatable {
    private var titles: [String: String] = [:]
    private var zones: [String: String] = [:]

    public init() {}

    /// Records every object in `value` (at any depth) that has a string
    /// `item_key` and `title`, and every one with `display_name` and a
    /// `zone_id` (or an `id`, as `list_zones` returns).
    public mutating func learn(from value: JSONValue) {
        switch value {
        case .object(let o):
            if let key = o["item_key"]?.stringValue, let title = o["title"]?.stringValue {
                titles[key] = title
            }
            if let name = o["display_name"]?.stringValue,
               let id = o["zone_id"]?.stringValue ?? o["id"]?.stringValue {
                zones[id] = name
            }
            for v in o.values { learn(from: v) }
        case .array(let a):
            for v in a { learn(from: v) }
        default:
            break
        }
    }

    /// Records a zone name known some other way (the snapshot's zones).
    public mutating func learnZone(id: String, name: String) {
        zones[id] = name
    }

    public func title(forKey key: String) -> String? { titles[key] }

    public func zoneName(forId id: String) -> String? { zones[id] }
}

/// One line saying what a call does, for the actions list and the pending plan.
public enum AskActionLine {
    /// With a `snapshot`, a call that acts on a zone other than the pinned one
    /// (`snapshot.targetZone`) ends " in <zone name>", so the user sees where
    /// it lands.
    public static func describe(
        _ name: String, _ args: [String: JSONValue], titles: AskTitles, interruptsPlaying: Bool,
        snapshot: ZoneSnapshot? = nil
    ) -> String {
        if name == "transfer_zone" {
            guard let to = args["to_zone_id"]?.stringValue else { return generic(name) }
            let toName = titles.zoneName(forId: to) ?? to
            if let snapshot, let from = args["from_zone_id"]?.stringValue,
               let pinned = snapshot.targetZone, zoneOf(from, in: snapshot) != pinned {
                let fromName = zoneOf(from, in: snapshot).flatMap(titles.zoneName(forId:)) ?? "another zone"
                return "Move playback from \(fromName) to \(toName)"
            }
            return "Move playback to \(toName)"
        }
        let line = base(name, args, titles: titles, interruptsPlaying: interruptsPlaying)
        guard let snapshot, let pinned = snapshot.targetZone else { return line }
        // The output decides where an output call lands; otherwise the zone.
        guard let target = args["output_id"]?.stringValue ?? args["zone_id"]?.stringValue else { return line }
        let zone = zoneOf(target, in: snapshot)
        if zone == pinned { return line }
        return "\(line) in \(zone.flatMap(titles.zoneName(forId:)) ?? "another zone")"
    }

    /// The zone an id names: a zone id as is, an output id as its zone; nil
    /// when the snapshot has neither.
    private static func zoneOf(_ id: String, in snapshot: ZoneSnapshot) -> String? {
        if snapshot.zones.contains(where: { $0.id == id }) { return id }
        return snapshot.zones.first { $0.outputs.contains { $0.id == id } }?.id
    }

    private static func base(
        _ name: String, _ args: [String: JSONValue], titles: AskTitles, interruptsPlaying: Bool
    ) -> String {
        switch name {
        case "play", "play_browse_item":
            let t = args["item_key"]?.stringValue.flatMap(titles.title(forKey:))
                ?? args["query"]?.stringValue
                ?? "the selected item"
            switch args["action"]?.stringValue ?? "play_now" {
            case "play_now":
                return interruptsPlaying ? "Play “\(t)” now, replacing what's playing" : "Play “\(t)”"
            case "queue_next": return "Queue “\(t)” after the current track"
            case "add_to_queue": return "Add “\(t)” to the end of the queue"
            case "start_radio": return "Start radio from “\(t)”"
            default: return generic(name)
            }
        case "next":
            return "Skip to the next track"
        case "previous":
            return "Go back a track"
        case "seek":
            guard let s = args["seconds"]?.intValue, s >= 0 else { return generic(name) }
            return "Jump to \(s / 60):\(String(format: "%02d", s % 60))"
        case "set_volume":
            guard let v = args["value"]?.intValue else { return generic(name) }
            return "Set the volume to \(v)"
        case "adjust_volume":
            guard let d = args["delta"]?.intValue else { return generic(name) }
            return "Turn the volume \(d < 0 ? "down" : "up") by \(abs(d))"
        case "mute":
            guard let muted = args["muted"]?.boolValue else { return generic(name) }
            return muted ? "Mute" : "Unmute"
        default:
            return generic(name)
        }
    }

    /// The tool name with underscores as spaces, first letter capitalized.
    private static func generic(_ name: String) -> String {
        let words = name.replacingOccurrences(of: "_", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }
}
