import Foundation
import CentipedeCore
import RoonKit

// Zones, now playing, the shared selected zone, grouping and transfer.

extension Hub {
    public func zones() async throws -> [ZoneInfo] {
        if let e = connectionError() { throw e }
        return zoneList.map(Self.zoneInfo)
    }

    /// `zone` nil: the selected zone, else a playing zone, else the first
    /// (today's `centipede now-playing` precedence).
    public func nowPlaying(zone: String?) async throws -> NowPlaying {
        if let e = connectionError() { throw e }
        if let zone {
            return Self.nowPlaying(try knownZone(zone))
        }
        guard let z = defaultNowPlayingZone() else { throw lookupError(Self.noZones) }
        return Self.nowPlaying(z)
    }

    /// Persists `selectedZoneId` in `configDir/config.json` and tells every
    /// subscriber (the app included) through a `hub` event.
    public func selectZone(_ zone: String) async throws {
        let z = try knownZone(zone)
        do {
            try CentipedeConfig.update(at: configFile) { $0.selectedZoneId = z.id.rawValue }
        } catch {
            throw HubError(.upstreamError, "couldn't save the selected zone: \(error.localizedDescription)")
        }
        selectedZoneId = z.id.rawValue
        events.publish(.hub(state()))
        publishNowPlayingIfChanged()
        followQueueOfDefaultZone()
    }

    /// Forgets the selected zone (Settings → "None"): the first zone is the
    /// default again. Persisted and announced like `selectZone`.
    public func clearSelectedZone() async throws {
        do {
            try CentipedeConfig.update(at: configFile) { $0.selectedZoneId = nil }
        } catch {
            throw HubError(.upstreamError, "couldn't save the selected zone: \(error.localizedDescription)")
        }
        selectedZoneId = nil
        events.publish(.hub(state()))
        publishNowPlayingIfChanged()
        followQueueOfDefaultZone()
    }

    public func group(outputs: [String]) async throws {
        guard !outputs.isEmpty else { throw HubError(.badRequest, "outputs must not be empty") }
        try await upstream { try await roon.groupOutputs(outputs) }
    }

    public func ungroup(outputs: [String]) async throws {
        guard !outputs.isEmpty else { throw HubError(.badRequest, "outputs must not be empty") }
        try await upstream { try await roon.ungroupOutputs(outputs) }
    }

    public func transfer(from: String, to: String) async throws {
        let source = try knownZone(from).id
        let destination = try knownZone(to).id
        try await upstream { try await roon.transferZone(from: source, to: destination) }
    }

    // MARK: resolution

    static var noZones: HubError { HubError(.notFound, "no zones available") }

    /// A zone the Core currently reports, by zone id or by the id of one of
    /// its outputs (Roon takes `zone_or_output_id`, and today's CLI/MCP pass
    /// either straight through); else `not_found`.
    func knownZone(_ id: String) throws -> Zone {
        if let z = zoneList.first(where: { $0.id.rawValue == id }) { return z }
        if let z = zoneList.first(where: { $0.outputs.contains { $0.id == id } }) { return z }
        throw lookupError(HubError(.notFound, "unknown zone or output '\(id)'"))
    }

    /// Explicit zone (must exist), else the selected zone if the Core still
    /// reports it, else the first zone (today's `resolveZone`).
    func resolveZone(_ zone: String?) throws -> Zone {
        if let zone { return try knownZone(zone) }
        if let z = selectedZone() { return z }
        guard let first = zoneList.first else { throw lookupError(Self.noZones) }
        return first
    }

    /// A zone lookup that failed while Roon isn't connected (zones are
    /// cleared when away) reports the connection, not `not_found`.
    func lookupError(_ notFound: HubError) -> HubError {
        connectionError() ?? notFound
    }

    /// Explicit output, else the resolved zone's first output.
    func resolveOutput(zone: String?, output: String?) throws -> String {
        if let output, !output.isEmpty { return output }
        // A "zone" that is really an output id means that output.
        if let zone, !zoneList.contains(where: { $0.id.rawValue == zone }),
           zoneList.contains(where: { $0.outputs.contains { $0.id == zone } }) {
            return zone
        }
        let z = try resolveZone(zone)
        guard let first = z.outputs.first else {
            throw HubError(.notFound, "zone '\(z.displayName)' has no outputs")
        }
        return first.id
    }

    func selectedZone() -> Zone? {
        guard let selectedZoneId else { return nil }
        return zoneList.first { $0.id.rawValue == selectedZoneId }
    }

    func defaultNowPlayingZone() -> Zone? {
        selectedZone() ?? zoneList.first { $0.state == .playing } ?? zoneList.first
    }

    /// Runs a Roon call (failing fast while not connected, see `roonCall`),
    /// reporting non-hub errors as `upstream_error`.
    func upstream<T>(_ op: () async throws -> T) async throws -> T {
        do {
            return try await roonCall(op)
        } catch let e as HubError {
            throw e
        } catch {
            throw HubError(.upstreamError, error.localizedDescription)
        }
    }

    // MARK: mapping (same fields as today's CLI output)

    /// Track/artist/album lines of a zone's now playing ("" when absent).
    static func lines(_ z: Zone) -> (track: String, artist: String, album: String) {
        let np = z.nowPlaying
        let track = np?.threeLine?.line1 ?? np?.twoLine?.line1 ?? np?.oneLine?.line1 ?? ""
        let artist = np?.threeLine?.line2 ?? np?.twoLine?.line2 ?? ""
        let album = np?.threeLine?.line3 ?? ""
        return (track, artist, album)
    }

    static func zoneInfo(_ z: Zone) -> ZoneInfo {
        let l = lines(z)
        let np = z.nowPlaying == nil ? nil : ZoneNowPlaying(track: l.track, artist: l.artist, album: l.album)
        return ZoneInfo(
            id: z.id.rawValue,
            displayName: z.displayName,
            state: z.state.rawValue,
            outputs: z.outputs.map { o in
                OutputInfo(
                    id: o.id,
                    displayName: o.displayName,
                    volume: o.volume.map { VolumeInfo(value: $0.value, min: $0.min, max: $0.max, isMuted: $0.isMuted) }
                )
            },
            nowPlaying: np
        )
    }

    static func nowPlaying(_ z: Zone) -> NowPlaying {
        let l = lines(z)
        return NowPlaying(
            zone: z.displayName,
            track: l.track,
            artist: l.artist,
            album: l.album,
            positionSec: z.nowPlaying?.seekPosition ?? 0,
            lengthSec: z.nowPlaying?.length ?? 0,
            state: z.state.rawValue,
            imageKey: z.nowPlaying?.imageKey?.rawValue
        )
    }
}
