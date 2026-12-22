import Foundation
import RoonKit

// Bridges RoonKit's `LibraryWalkSink` protocol to LibraryCache. Lives in
// CentipedeCore (not RoonKit) because the cache itself does — CentipedeCore
// depends on RoonKit, not the other way around.
//
// The walk hands over names only; the ids come from `LibraryIds`, the same
// ones HistoryLogger writes for a play, so a walked track and a played one
// share a row. Every walked artist and album is stamped `source = 'library'`.
extension LibraryCache: LibraryWalkSink {
    public func upsertWalkArtist(name: String, imageKey: String?) async throws {
        try upsertArtist(CachedArtist(
            roonId: LibraryIds.artist(name),
            name: name,
            imageKey: imageKey,
            source: "library",
            lastSeen: Date()
        ))
    }

    public func upsertWalkAlbum(title: String, artistName: String, year: Int?, imageKey: String?) async throws {
        try upsertAlbum(CachedAlbum(
            roonId: LibraryIds.album(artist: artistName, title: title),
            title: title,
            artistId: LibraryIds.artist(artistName),
            year: year,
            imageKey: imageKey,
            source: "library",
            lastSeen: Date()
        ))
    }

    public func upsertWalkTrack(
        title: String,
        albumTitle: String,
        artistName: String,
        lengthSec: Int?,
        imageKey: String?
    ) async throws {
        try upsertTrack(CachedTrack(
            roonId: LibraryIds.track(artist: artistName, album: albumTitle, title: title),
            title: title,
            albumId: LibraryIds.album(artist: artistName, title: albumTitle),
            artistId: LibraryIds.artist(artistName),
            lengthSec: lengthSec,
            imageKey: imageKey,
            lastSeen: Date()
        ))
    }

    public func setWalkCompleted(at date: Date) async throws {
        try setLastWalkAt(date)
    }
}

/// RoonKit's library-first play: a library hit decides which search
/// category to open and which title to pick there. Only rows the walk saw
/// count; something merely played (`roon-live`) may not be in the library.
extension LibraryCache: LibraryLookup {
    public func lookupArtistExact(name: String) async throws -> String? {
        try libraryArtistName(equalTo: name)
    }

    public func lookupAlbumExact(title: String) async throws -> (title: String, artistName: String?)? {
        try libraryAlbum(titled: title)
    }
}
