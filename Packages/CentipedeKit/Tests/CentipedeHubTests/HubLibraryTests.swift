import XCTest
import CentipedeCore
import RoonKit
@testable import CentipedeHub

final class HubLibraryTests: XCTestCase {
    private var dir: URL!
    private var fake: FakeRoon!
    private var hub: Hub!
    private static let seededWalk = Date().addingTimeInterval(-3600)

    override func setUp() async throws {
        dir = try HubFixtures.tempDir()
        fake = FakeRoon()
        hub = HubFixtures.makeHub(fake, configDir: dir)
        // A recent walk, so connecting starts no automatic one
        // (LibraryWalkTests covers that): these tests start their own.
        try await hub.library!.setLastWalkAt(Self.seededWalk)
        fake.setConnected()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func rebuildAndWait() async throws {
        _ = try await hub.libraryRebuild()
        await eventually {
            (try? await self.hub.libraryRebuildStatus().status) == .idle
        }
    }

    func test_libraryRebuildAccepted202ThenStatusIdleWithCounts() async throws {
        await fake.setHoldWalk(true)
        let started = try await hub.libraryRebuild()
        XCTAssertEqual(started.status, "started")
        XCTAssertFalse(started.sessionId.isEmpty)

        let running = try await hub.libraryRebuildStatus()
        XCTAssertEqual(running.status, .running)
        XCTAssertEqual(running.sessionId, started.sessionId)

        // A second rebuild while running returns the same session; no second walk.
        let again = try await hub.libraryRebuild()
        XCTAssertEqual(again.sessionId, started.sessionId)

        await fake.setHoldWalk(false)
        await eventually { (try? await self.hub.libraryRebuildStatus().status) == .idle }
        let done = try await hub.libraryRebuildStatus()
        XCTAssertEqual([done.artists, done.albums, done.tracks], [1, 1, 1])
        XCTAssertNil(done.error)
        let walks = await fake.walkCount
        XCTAssertEqual(walks, 1)

        let stats = try await hub.libraryStats()
        XCTAssertEqual(stats.artistCount, 1)
        let seeded = ISO8601DateFormatter().string(from: Self.seededWalk)
        XCTAssertNotNil(stats.lastWalkAtIso)
        XCTAssertNotEqual(stats.lastWalkAtIso, seeded, "the walk records its completion")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("library.db").path))
    }

    func test_libraryRebuildFailureReportedAsFailed() async throws {
        await fake.setWalkError(URLError(.networkConnectionLost))
        _ = try await hub.libraryRebuild()
        await eventually { (try? await self.hub.libraryRebuildStatus().status) == .failed }
        let s = try await hub.libraryRebuildStatus()
        XCTAssertNotNil(s.error)
        // A new rebuild is allowed after a failure.
        await fake.setWalkError(nil)
        try await rebuildAndWait()
    }

    func test_librarySearchShape() async throws {
        try await rebuildAndWait()

        let all = try await hub.librarySearch(query: "boards", types: nil, limit: 25)
        XCTAssertEqual(all.artists.map(\.name), ["Boards of Canada"])
        XCTAssertEqual(all.artists.first?.roonId, LibraryIds.artist("Boards of Canada"))
        XCTAssertTrue(all.albums.isEmpty)   // album title doesn't match "boards"

        let albums = try await hub.librarySearch(query: "music has", types: ["album", "bogus"], limit: 25)
        XCTAssertEqual(albums.albums.first?.title, "Music Has the Right to Children")
        XCTAssertEqual(albums.albums.first?.year, 1998)
        XCTAssertTrue(albums.artists.isEmpty)
        XCTAssertTrue(albums.tracks.isEmpty)

        // Unknown types fall back to all types, like the CLI.
        let fallback = try await hub.librarySearch(query: "roygbiv", types: ["bogus"], limit: 25)
        XCTAssertEqual(fallback.tracks.map(\.title), ["Roygbiv"])
    }

    func test_libraryArtistAlbumRandomAndMisses() async throws {
        try await rebuildAndWait()

        let artist = try await hub.libraryArtist(name: "boards")
        XCTAssertEqual(artist.artist?.name, "Boards of Canada")
        XCTAssertEqual(artist.albums.count, 1)
        let none = try await hub.libraryArtist(name: "zzz")
        XCTAssertNil(none.artist)
        XCTAssertTrue(none.albums.isEmpty)

        let album = try await hub.libraryAlbum(title: "music has", artist: "boards")
        XCTAssertEqual(album.album?.roonId, LibraryIds.album(artist: "Boards of Canada", title: "Music Has the Right to Children"))
        XCTAssertEqual(album.tracks.map(\.title), ["Roygbiv"])
        let noAlbum = try await hub.libraryAlbum(title: "nope", artist: nil)
        XCTAssertNil(noAlbum.album)

        let random = try await hub.libraryRandom(limit: 0)   // clamped to 1
        XCTAssertEqual(random.tracks.count, 1)
    }

    func test_libraryAlbumTracksMatchedAndUnmatched() async throws {
        let none = try await hub.libraryAlbumTracks(title: "x", artist: nil, imageKey: nil)
        XCTAssertFalse(none.matched)
        XCTAssertNil(none.tracks)

        await fake.setAlbumTrackList(AlbumTrackList(title: "Album", tracks: [AlbumTrack(position: 1, title: "One")]))
        let r = try await hub.libraryAlbumTracks(title: "Album", artist: nil, imageKey: nil)
        XCTAssertTrue(r.matched)
        XCTAssertEqual(r.title, "Album")
        XCTAssertEqual(r.tracks, [AlbumTrackInfo(position: 1, title: "One")])
    }
}
