import Foundation
import os
import CentipedeCore
import RoonKit

private let log = Logger(subsystem: CentipedeLog.subsystem, category: "hub")

// The local library cache (`configDir/library.db`) and its background rebuild.
// Queries read the cache only; `libraryAlbumTracks` asks Roon (read-only).

/// Progress of the one library walk the hub runs at a time.
struct RebuildState {
    var status: LibraryRebuildStatus.Status = .idle
    var sessionId: String?
    var artists = 0
    var albums = 0
    var tracks = 0
    var error: String?
}

extension Hub {
    static let allLibraryTypes: Set<String> = ["artist", "album", "track"]

    private func cache() throws -> LibraryCache {
        guard let library else { throw HubError(.upstreamError, "library cache unavailable") }
        return library
    }

    private func cacheFailure<T>(_ op: () async throws -> T) async throws -> T {
        do {
            return try await op()
        } catch let e as HubError {
            throw e
        } catch {
            throw HubError(.upstreamError, "library query failed: \(error.localizedDescription)")
        }
    }

    public func librarySearch(query: String, types: [String]?, limit: Int) async throws -> LibrarySearchResult {
        let cache = try cache()
        // Unknown or empty type lists mean all types, like the CLI.
        let requested = Set((types ?? []).map { $0.trimmingCharacters(in: .whitespaces) })
            .intersection(Self.allLibraryTypes)
        let selected = requested.isEmpty ? Self.allLibraryTypes : requested
        return try await cacheFailure {
            LibrarySearchResult(
                artists: selected.contains("artist")
                    ? try await cache.findArtists(query: query, limit: limit).map(Self.libraryArtist) : [],
                albums: selected.contains("album")
                    ? try await cache.findAlbums(title: query, limit: limit).map(Self.libraryAlbum) : [],
                tracks: selected.contains("track")
                    ? try await cache.findTracks(query: query, limit: limit).map(Self.libraryTrack) : []
            )
        }
    }

    public func libraryArtist(name: String) async throws -> LibraryArtistResult {
        let cache = try cache()
        return try await cacheFailure {
            guard let artist = try await cache.findArtists(query: name, limit: 1).first else {
                return LibraryArtistResult(artist: nil, albums: [])
            }
            let albums = try await cache.albumsByArtist(roonId: artist.roonId)
            return LibraryArtistResult(artist: Self.libraryArtist(artist), albums: albums.map(Self.libraryAlbum))
        }
    }

    public func libraryAlbum(title: String, artist: String?) async throws -> LibraryAlbumResult {
        let cache = try cache()
        return try await cacheFailure {
            guard let album = try await cache.findAlbums(title: title, artist: artist, limit: 1).first else {
                return LibraryAlbumResult(album: nil, tracks: [])
            }
            let tracks = try await cache.tracksByAlbum(albumId: album.roonId)
            return LibraryAlbumResult(album: Self.libraryAlbum(album), tracks: tracks.map(Self.libraryTrack))
        }
    }

    /// Read-only: Roon's browse API, never plays or queues anything.
    public func libraryAlbumTracks(title: String, artist: String?, imageKey: String?) async throws -> AlbumTracksResult {
        let list = try await upstream {
            try await roon.albumTracks(title: title, artist: artist, imageKey: imageKey.map { ImageKey(rawValue: $0) })
        }
        guard let list else { return AlbumTracksResult(matched: false) }
        return AlbumTracksResult(
            matched: true, title: list.title,
            tracks: list.tracks.map { AlbumTrackInfo(position: $0.position, title: $0.title) }
        )
    }

    public func libraryRandom(limit: Int) async throws -> LibraryTracks {
        let cache = try cache()
        return try await cacheFailure {
            LibraryTracks(tracks: try await cache.randomTracks(limit: max(1, limit)).map(Self.libraryTrack))
        }
    }

    public func libraryStats() async throws -> LibraryStats {
        let cache = try cache()
        return try await cacheFailure {
            let s = try await cache.stats()
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime]
            return LibraryStats(
                artistCount: s.artistCount, albumCount: s.albumCount, trackCount: s.trackCount,
                dbBytes: Int(s.dbBytes), lastWalkAtIso: s.lastWalkAt.map { iso.string(from: $0) }
            )
        }
    }

    // MARK: rebuild

    /// Starts a background walk, or returns the running one (never two at
    /// once; an automatic walk is joined too). A walk that completes with no
    /// failed drills prunes the library rows it didn't see; one with failures
    /// or one that throws prunes nothing.
    public func libraryRebuild() async throws -> LibraryRebuildStarted {
        let cache = try cache()
        if rebuild.status == .running, let id = rebuild.sessionId {
            return LibraryRebuildStarted(sessionId: id)
        }
        let id = UUID().uuidString
        // The cache stores whole seconds; rows the walk upserts are stamped
        // at or after this, so `last_seen < start` means unseen.
        let start = Date(timeIntervalSince1970: timing.wallClock().timeIntervalSince1970.rounded(.down))
        rebuild = RebuildState(status: .running, sessionId: id)
        let client = roon
        rebuildTask = Task { [weak self] in
            let hub = self
            // The latest progress, read synchronously at the end: the hops
            // that update `rebuild` can land after the walk returns.
            let latest = OSAllocatedUnfairLock<LibraryWalkProgress?>(initialState: nil)
            do {
                try await client.walkLibrary(into: cache) { progress in
                    latest.withLock { $0 = progress }
                    Task { await hub?.rebuildProgress(id, progress) }
                }
                await hub?.rebuildFinished(id, start: start, last: latest.withLock { $0 }, error: nil)
            } catch {
                await hub?.rebuildFinished(id, start: start, last: latest.withLock { $0 }, error: error)
            }
        }
        return LibraryRebuildStarted(sessionId: id)
    }

    /// Starts a walk on connect when the cache was never walked, still holds
    /// RoonKit 0.2.x browse-key ids, or its last complete walk is older than
    /// `timing.autoWalkAfter`. Never a second
    /// walk: a running one (automatic or `library rebuild`) is left alone.
    func startAutoWalkIfNeeded() async {
        guard rebuild.status != .running, let library else { return }
        let lastWalkAt: Date?
        let legacy: Bool
        do {
            lastWalkAt = try await library.stats().lastWalkAt
            // A RoonKit 0.2.x walk left browse-key ids: walk again now
            // rather than up to a week later.
            legacy = try await library.hasLegacyLibraryRows()
        } catch {
            log.error("library auto-walk check failed: \(String(describing: type(of: error)), privacy: .public)")
            return
        }
        let reason: String
        if legacy {
            reason = "legacy ids"
        } else if let lastWalkAt {
            guard timing.wallClock().timeIntervalSince(lastWalkAt) > timing.autoWalkAfter else { return }
            reason = "last walk too old"
        } else {
            reason = "never walked"
        }
        // Re-checked by `libraryRebuild` itself after the awaits above.
        guard rebuild.status != .running else { return }
        log.info("library auto-walk: \(reason, privacy: .public)")
        _ = try? await libraryRebuild()
    }

    public func libraryRebuildStatus() async throws -> LibraryRebuildStatus {
        var r = rebuild
        if r.status == .idle, let library, let s = try? await library.stats() {
            (r.artists, r.albums, r.tracks) = (s.artistCount, s.albumCount, s.trackCount)
        }
        return LibraryRebuildStatus(
            status: r.status, sessionId: r.sessionId,
            artists: r.artists, albums: r.albums, tracks: r.tracks, error: r.error
        )
    }

    private func rebuildProgress(_ id: String, _ p: LibraryWalkProgress) {
        guard rebuild.sessionId == id, rebuild.status == .running else { return }
        // Progress hops can arrive out of order; counts only grow.
        rebuild.artists = max(rebuild.artists, p.artistsUpserted)
        rebuild.albums = max(rebuild.albums, p.albumsUpserted)
        rebuild.tracks = max(rebuild.tracks, p.tracksUpserted)
    }

    private func rebuildFinished(_ id: String, start: Date, last: LibraryWalkProgress?, error: Error?) async {
        guard rebuild.sessionId == id else { return }
        // Counts only: never a name or key in the log.
        let counts = "artists=\(last?.artistsUpserted ?? 0) albums=\(last?.albumsUpserted ?? 0) "
            + "tracks=\(last?.tracksUpserted ?? 0) failures=\(last?.failures ?? 0)"
        if let error {
            if error is CancellationError {
                // Idle again, but not a completed walk: say so for clients.
                rebuild.status = .idle
                rebuild.error = "cancelled"
                log.info("library walk cancelled: \(counts, privacy: .public)")
            } else {
                rebuild.status = .failed
                rebuild.error = error.localizedDescription
                log.error("library walk failed: \(counts, privacy: .public) error=\(String(describing: type(of: error)), privacy: .public)")
            }
            return
        }
        // Any complete walk re-keyed what it saw under `synth:` ids, so the
        // 0.2.x rows can go even when the full prune is skipped below;
        // otherwise they would trigger a re-walk on every connect.
        do {
            let dropped = try await library?.dropLegacyLibraryRows() ?? 0
            if dropped > 0 { log.info("library legacy rows dropped=\(dropped, privacy: .public)") }
        } catch {
            log.error("library legacy drop failed: \(String(describing: type(of: error)), privacy: .public)")
        }
        if let failures = last?.failures, failures > 0 {
            // Rows under a failed drill weren't re-seen: pruning would drop
            // them. The walk still counts as complete (RoonKit records it).
            log.info("library walk complete: \(counts, privacy: .public) prune skipped")
        } else {
            var pruned = 0
            do {
                pruned = try await library?.pruneLibraryRows(seenBefore: start) ?? 0
            } catch {
                log.error("library prune failed: \(String(describing: type(of: error)), privacy: .public)")
            }
            log.info("library walk complete: \(counts, privacy: .public) pruned=\(pruned, privacy: .public)")
        }
        if let s = try? await library?.stats() {
            (rebuild.artists, rebuild.albums, rebuild.tracks) = (s.artistCount, s.albumCount, s.trackCount)
        }
        rebuild.status = .idle
    }

    // MARK: mapping (same fields as today's CLI output)

    static func libraryArtist(_ a: CachedArtist) -> LibraryArtist {
        LibraryArtist(roonId: a.roonId, name: a.name, imageKey: a.imageKey, source: a.source)
    }

    static func libraryAlbum(_ a: CachedAlbum) -> LibraryAlbum {
        LibraryAlbum(roonId: a.roonId, title: a.title, artistId: a.artistId, year: a.year,
                     imageKey: a.imageKey, source: a.source)
    }

    static func libraryTrack(_ t: CachedTrack) -> LibraryTrack {
        LibraryTrack(roonId: t.roonId, title: t.title, albumId: t.albumId, artistId: t.artistId,
                     lengthSec: t.lengthSec, imageKey: t.imageKey)
    }
}
