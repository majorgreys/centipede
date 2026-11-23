import Foundation
import RoonKit

// Transport, seek, volume, mute and zone settings. `zone` nil means the
// selected zone (then the first); `output` nil means the zone's first output.

extension Hub {
    public func transport(_ command: TransportCommand, zone: String?) async throws {
        let id = try resolveZone(zone).id
        let action = Self.transportAction(command)
        try await upstream { try await roon.control(action, in: id) }
    }

    public func seek(seconds: Int, zone: String?) async throws {
        guard seconds >= 0 else { throw HubError(.badRequest, "seconds must be >= 0") }
        let id = try resolveZone(zone).id
        try await upstream { try await roon.seek(toSeconds: seconds, in: id) }
    }

    public func setVolume(_ change: VolumeChange, zone: String?, output: String?) async throws {
        let out = try resolveOutput(zone: zone, output: output)
        switch change {
        case .absolute(let v): try await upstream { try await roon.setVolume(v, outputId: out) }
        case .delta(let d): try await upstream { try await roon.adjustVolume(d, outputId: out) }
        }
    }

    public func setMute(_ muted: Bool, zone: String?, output: String?) async throws {
        let out = try resolveOutput(zone: zone, output: output)
        try await upstream { try await roon.setMute(muted, outputId: out) }
    }

    public func setRepeat(_ mode: RepeatMode, zone: String?) async throws {
        let id = try resolveZone(zone).id
        let loop = Self.roonLoop(mode)
        try await upstream { try await roon.changeSettings(in: id, shuffle: nil, loop: loop, autoRadio: nil) }
    }

    public func setShuffle(_ on: Bool, zone: String?) async throws {
        let id = try resolveZone(zone).id
        try await upstream { try await roon.changeSettings(in: id, shuffle: on, loop: nil, autoRadio: nil) }
    }

    public func setAutoRadio(_ on: Bool, zone: String?) async throws {
        let id = try resolveZone(zone).id
        try await upstream { try await roon.changeSettings(in: id, shuffle: nil, loop: nil, autoRadio: on) }
    }

    public func playFromQueue(id: Int, zone: String?) async throws {
        let zid = try resolveZone(zone).id
        try await upstream { try await roon.playFromQueue(queueItemId: id, in: zid) }
    }

    static func transportAction(_ c: TransportCommand) -> TransportAction {
        switch c {
        case .play: return .play
        case .pause: return .pause
        case .playpause: return .playPause
        case .next: return .next
        case .previous: return .previous
        case .stop: return .stop
        }
    }

    /// Roon's `loop` setting for `centipede repeat off|one|all`.
    static func roonLoop(_ mode: RepeatMode) -> String {
        switch mode {
        case .off: return "disabled"
        case .one: return "loop_one"
        case .all: return "loop"
        }
    }
}
