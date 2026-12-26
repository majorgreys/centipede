import Foundation
import RoonKit

extension NowPlayingSnapshot {
    /// What the widget should be told for `state`, or nil to leave the last
    /// snapshot as it is (the brief states: searching, pairing, reconnecting).
    /// States the app can stay in must write something other than "playing":
    /// the heartbeat would otherwise keep a dead track fresh forever. Not
    /// reaching Roon (`.away`, `.failed`, `.localNetworkBlocked`) keeps the
    /// last track so the widget can still show its cover; a zone that's gone
    /// shows as stopped.
    static func derive(from state: Player.State, previous: NowPlayingSnapshot?, now: Date) -> NowPlayingSnapshot? {
        switch state {
        case .playing(let zone):
            let np = zone.nowPlaying
            return NowPlayingSnapshot(
                status: zone.state == .playing ? .playing : .paused,
                zone: zone.displayName,
                title: np?.threeLine?.line1,
                artist: np?.threeLine?.line2,
                album: np?.threeLine?.line3,
                coverKey: np?.imageKey?.rawValue,
                updatedAt: now)
        case .idle(let zone):
            return NowPlayingSnapshot(status: .stopped, zone: zone.displayName, updatedAt: now)
        case .away, .failed, .localNetworkBlocked:
            var s = previous ?? NowPlayingSnapshot(status: .away, updatedAt: now)
            s.status = .away
            s.updatedAt = now
            return s
        case .zoneUnavailable, .noZones:
            return NowPlayingSnapshot(status: .stopped, zone: previous?.zone, updatedAt: now)
        case .searching, .awaitingPairing, .reconnecting:
            return nil
        }
    }
}
