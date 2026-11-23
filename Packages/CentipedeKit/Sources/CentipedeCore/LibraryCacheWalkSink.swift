import Foundation
import RoonKit

// Bridges RoonKit's `LibraryWalkSink` protocol to LibraryCache. Lives in
// CentipedeCore (not RoonKit) because the cache itself does — CentipedeCore
// depends on RoonKit, not the other way around.
extension LibraryCache: LibraryWalkSink {
    public func upsertWalkArtist(roonId: String, name: String, imageKey: String?, source: String) async throws {
        try upsertArtist(CachedArtist(
            roonId: roonId,
            name: name,
            sortName: nil,
            imageKey: imageKey,
            source: source,
            lastSeen: Date()
        ))
    }

    public func upsertWalkAlbum(
        roonId: String,
        title: String,
        artistId: String?,
        year: Int?,
        imageKey: String?,
        source: String
    ) async throws {
        try upsertAlbum(CachedAlbum(
            roonId: roonId,
            title: title,
            artistId: artistId,
            year: year,
            imageKey: imageKey,
            source: source,
            lastSeen: Date()
        ))
    }

    public func upsertWalkTrack(
        roonId: String,
        title: String,
        albumId: String?,
        artistId: String?,
        lengthSec: Int?,
        imageKey: String?
    ) async throws {
        try upsertTrack(CachedTrack(
            roonId: roonId,
            title: title,
            albumId: albumId,
            artistId: artistId,
            lengthSec: lengthSec,
            imageKey: imageKey,
            lastSeen: Date()
        ))
    }

    public func setWalkCompleted(at date: Date) async throws {
        try setLastWalkAt(date)
    }
}

extension LibraryCache: LibraryLookup {
    public func lookupArtistExact(name: String) async throws -> (roonId: String, name: String)? {
        let needle = name.lowercased()
        let rows = try findArtists(query: name, limit: 50)
        guard let hit = rows.first(where: { $0.name.lowercased() == needle }) else { return nil }
        return (hit.roonId, hit.name)
    }

    public func artistHasAlbums(roonId: String) async throws -> Bool {
        let rows = try albumsByArtist(roonId: roonId, limit: 1)
        return !rows.isEmpty
    }

    public func lookupAlbumExact(title: String) async throws -> (roonId: String, title: String, artistId: String?)? {
        let needle = title.lowercased()
        let rows = try findAlbums(title: title, limit: 50)
        guard let hit = rows.first(where: { $0.title.lowercased() == needle }) else { return nil }
        return (hit.roonId, hit.title, hit.artistId)
    }

    public func albumHasTracks(roonId: String) async throws -> Bool {
        let rows = try tracksByAlbum(albumId: roonId, limit: 1)
        return !rows.isEmpty
    }
}
