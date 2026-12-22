import XCTest
import CentipedeCore

final class LibraryCacheTests: XCTestCase {

    private var tempDir: URL!
    private var dbPath: URL!

    override func setUp() async throws {
        try await super.setUp()
        tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("centipede-library-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        dbPath = tempDir.appendingPathComponent("library.db")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: tempDir)
        try await super.tearDown()
    }

    // Floor to whole seconds — schema stores Unix epoch seconds, so anything
    // sub-second drift would break Equatable comparisons after round-trip.
    private func now() -> Date {
        Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
    }

    func test_openCloseReopen_schemaPersists() async throws {
        let cache1 = try LibraryCache(path: dbPath)
        let t = now()
        try await cache1.upsertArtist(CachedArtist(roonId: "a:1", name: "Persistence Co.", lastSeen: t))
        await cache1.close()

        let cache2 = try LibraryCache(path: dbPath)
        let found = try await cache2.findArtists(query: "persistence")
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.roonId, "a:1")
        await cache2.close()
    }

    func test_upsertArtist_findIsCaseInsensitive() async throws {
        let cache = try LibraryCache(path: dbPath)
        let t = now()
        try await cache.upsertArtist(CachedArtist(roonId: "a:1", name: "Brian Eno", lastSeen: t))
        try await cache.upsertArtist(CachedArtist(roonId: "a:2", name: "Aphex Twin", lastSeen: t))

        let lower = try await cache.findArtists(query: "eno")
        let upper = try await cache.findArtists(query: "ENO")
        XCTAssertEqual(lower.map(\.roonId), ["a:1"])
        XCTAssertEqual(upper.map(\.roonId), ["a:1"])

        let limit = try await cache.findArtists(query: "", limit: 1)
        XCTAssertEqual(limit.count, 1)
        await cache.close()
    }

    func test_albumsByArtist_yearDescNullsLast() async throws {
        let cache = try LibraryCache(path: dbPath)
        let t = now()
        try await cache.upsertArtist(CachedArtist(roonId: "ar:1", name: "Test Artist", lastSeen: t))
        try await cache.upsertAlbums([
            CachedAlbum(roonId: "al:noyear", title: "Untitled",     artistId: "ar:1", year: nil,  lastSeen: t),
            CachedAlbum(roonId: "al:1990",   title: "Old Record",   artistId: "ar:1", year: 1990, lastSeen: t),
            CachedAlbum(roonId: "al:2020",   title: "Recent",       artistId: "ar:1", year: 2020, lastSeen: t),
            CachedAlbum(roonId: "al:other",  title: "Other Artist", artistId: "ar:2", year: 2010, lastSeen: t),
        ])

        let albums = try await cache.albumsByArtist(roonId: "ar:1")
        XCTAssertEqual(albums.map(\.roonId), ["al:2020", "al:1990", "al:noyear"])

        let none = try await cache.albumsByArtist(roonId: "ar:nonexistent")
        XCTAssertTrue(none.isEmpty)
        await cache.close()
    }

    func test_findAlbums_titleAndArtistFilter() async throws {
        let cache = try LibraryCache(path: dbPath)
        let t = now()
        try await cache.upsertArtists([
            CachedArtist(roonId: "ar:eno", name: "Brian Eno", lastSeen: t),
            CachedArtist(roonId: "ar:fri", name: "Fripp", lastSeen: t),
        ])
        try await cache.upsertAlbums([
            CachedAlbum(roonId: "al:1", title: "Music for Airports",  artistId: "ar:eno", year: 1978, lastSeen: t),
            CachedAlbum(roonId: "al:2", title: "Music for Films",     artistId: "ar:eno", year: 1978, lastSeen: t),
            CachedAlbum(roonId: "al:3", title: "Music",               artistId: "ar:fri", year: 1980, lastSeen: t),
        ])

        let allMusic = try await cache.findAlbums(title: "Music")
        XCTAssertEqual(allMusic.count, 3)

        let enoOnly = try await cache.findAlbums(title: "Music", artist: "Eno")
        XCTAssertEqual(Set(enoOnly.map(\.roonId)), ["al:1", "al:2"])
        await cache.close()
    }

    func test_findTracks_substringRecentTracksOrder() async throws {
        let cache = try LibraryCache(path: dbPath)
        let now = self.now()
        let earlier = Date(timeIntervalSince1970: now.timeIntervalSince1970 - 100)
        try await cache.upsertTrack(CachedTrack(roonId: "t:1", title: "Wild Horses",   lengthSec: 343, lastSeen: earlier))
        try await cache.upsertTrack(CachedTrack(roonId: "t:2", title: "Wild Thing",    lengthSec: 156, lastSeen: now))
        try await cache.upsertTrack(CachedTrack(roonId: "t:3", title: "Mild Mannered", lengthSec: 200, lastSeen: now))

        let wild = try await cache.findTracks(query: "wild")
        XCTAssertEqual(wild.map(\.roonId), ["t:2", "t:1"])

        let recent = try await cache.recentTracks(limit: 2)
        XCTAssertEqual(recent.map(\.roonId).count, 2)
        XCTAssertEqual(recent.first?.lastSeen, now)
        await cache.close()
    }

    func test_bulkInsert_thousandAlbumsUnderOneSecond() async throws {
        let cache = try LibraryCache(path: dbPath)
        let t = now()
        let albums = (0..<1000).map { i in
            CachedAlbum(
                roonId: "bulk:\(i)",
                title: "Album \(i)",
                artistId: "ar:bulk",
                year: 1970 + (i % 50),
                lastSeen: t
            )
        }

        let start = Date()
        try await cache.upsertAlbums(albums)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 1.0, "1000 album upserts should complete under 1s; took \(elapsed)s")

        let count = try await cache.stats().albumCount
        XCTAssertEqual(count, 1000)
        await cache.close()
    }

    func test_stats_countsAndLastWalkAt() async throws {
        let cache = try LibraryCache(path: dbPath)
        let t = now()

        let pre = try await cache.stats()
        XCTAssertEqual(pre.artistCount, 0)
        XCTAssertEqual(pre.albumCount, 0)
        XCTAssertEqual(pre.trackCount, 0)
        XCTAssertNil(pre.lastWalkAt)
        XCTAssertGreaterThan(pre.dbBytes, 0)

        try await cache.upsertArtist(CachedArtist(roonId: "ar:1", name: "A", lastSeen: t))
        try await cache.upsertAlbum(CachedAlbum(roonId: "al:1", title: "T", artistId: "ar:1", lastSeen: t))
        try await cache.upsertTrack(CachedTrack(roonId: "tr:1", title: "X", albumId: "al:1", lastSeen: t))

        let walk = Date(timeIntervalSince1970: 1_700_000_000)
        try await cache.setLastWalkAt(walk)

        let post = try await cache.stats()
        XCTAssertEqual(post.artistCount, 1)
        XCTAssertEqual(post.albumCount, 1)
        XCTAssertEqual(post.trackCount, 1)
        XCTAssertEqual(post.lastWalkAt, walk)
        await cache.close()
    }

    func test_tracksByAlbum_returnsAlbumTracksAndEmptyForUnknown() async throws {
        let cache = try LibraryCache(path: dbPath)
        let t = now()
        try await cache.upsertAlbum(CachedAlbum(roonId: "al:1", title: "Side A", lastSeen: t))
        try await cache.upsertAlbum(CachedAlbum(roonId: "al:2", title: "Side B", lastSeen: t))
        try await cache.upsertTracks([
            CachedTrack(roonId: "tr:1", title: "Opener", albumId: "al:1", lastSeen: t),
            CachedTrack(roonId: "tr:2", title: "Bridge", albumId: "al:1", lastSeen: t),
            CachedTrack(roonId: "tr:3", title: "Closer", albumId: "al:1", lastSeen: t),
            CachedTrack(roonId: "tr:b1", title: "B-Side One", albumId: "al:2", lastSeen: t),
        ])

        let albumA = try await cache.tracksByAlbum(albumId: "al:1")
        XCTAssertEqual(Set(albumA.map(\.roonId)), ["tr:1", "tr:2", "tr:3"])
        // Sort order is intentionally loose; only correctness of membership
        // is contractual until disc_num / track_num land in the schema.
        let albumB = try await cache.tracksByAlbum(albumId: "al:2")
        XCTAssertEqual(albumB.map(\.roonId), ["tr:b1"])

        let none = try await cache.tracksByAlbum(albumId: "al:nonexistent")
        XCTAssertTrue(none.isEmpty)

        let limited = try await cache.tracksByAlbum(albumId: "al:1", limit: 2)
        XCTAssertEqual(limited.count, 2)
        await cache.close()
    }

    func test_randomTracks_emptyCacheReturnsEmpty() async throws {
        let cache = try LibraryCache(path: dbPath)
        let none = try await cache.randomTracks(limit: 5)
        XCTAssertTrue(none.isEmpty, "Empty cache must yield [], not error.")
        await cache.close()
    }

    func test_randomTracks_respectsLimit() async throws {
        let cache = try LibraryCache(path: dbPath)
        let t = now()
        let tracks = (0..<10).map { i in
            CachedTrack(roonId: "rt:\(i)", title: "Track \(i)", lastSeen: t)
        }
        try await cache.upsertTracks(tracks)

        let three = try await cache.randomTracks(limit: 3)
        XCTAssertEqual(three.count, 3)
        // Limit > available rows should clamp to available, not error.
        let twenty = try await cache.randomTracks(limit: 20)
        XCTAssertEqual(twenty.count, 10)
        // All returned ids must come from the inserted set.
        let inserted = Set(tracks.map(\.roonId))
        XCTAssertTrue(twenty.allSatisfy { inserted.contains($0.roonId) })
        await cache.close()
    }

    func test_walkSinkConformance_idempotentReruns() async throws {
        // Validates that the LibraryWalkSink conformance routes through the
        // existing UPSERT path so re-driving the same data produces no
        // duplicate rows. Mirrors the contract the library walk needs but exercises
        // it through the protocol surface that BrowseService.walkLibrary
        // calls — without spinning up a mock transport.
        let cache = try LibraryCache(path: dbPath)

        let firstWalk = Date(timeIntervalSince1970: 1_700_000_000)
        try await cache.upsertWalkArtist(roonId: "ar:1", name: "Big Thief",  imageKey: "img-bt", source: "library")
        try await cache.upsertWalkAlbum(roonId: "al:1", title: "Two Hands", artistId: "ar:1", year: 2019, imageKey: nil, source: "library")
        try await cache.upsertWalkTrack(roonId: "tr:1", title: "Rock and Sing", albumId: "al:1", artistId: "ar:1", lengthSec: 222, imageKey: nil)
        try await cache.setWalkCompleted(at: firstWalk)

        let preStats = try await cache.stats()
        XCTAssertEqual(preStats.artistCount, 1)
        XCTAssertEqual(preStats.albumCount, 1)
        XCTAssertEqual(preStats.trackCount, 1)
        XCTAssertEqual(preStats.lastWalkAt, firstWalk)

        let secondWalk = Date(timeIntervalSince1970: firstWalk.timeIntervalSince1970 + 600)
        try await cache.upsertWalkArtist(roonId: "ar:1", name: "Big Thief", imageKey: "img-bt", source: "library")
        try await cache.upsertWalkAlbum(roonId: "al:1", title: "Two Hands", artistId: "ar:1", year: 2019, imageKey: nil, source: "library")
        try await cache.upsertWalkTrack(roonId: "tr:1", title: "Rock and Sing", albumId: "al:1", artistId: "ar:1", lengthSec: 222, imageKey: nil)
        try await cache.setWalkCompleted(at: secondWalk)

        let postStats = try await cache.stats()
        XCTAssertEqual(postStats.artistCount, 1, "re-walk must not create duplicate artist rows")
        XCTAssertEqual(postStats.albumCount, 1)
        XCTAssertEqual(postStats.trackCount, 1)
        XCTAssertEqual(postStats.lastWalkAt, secondWalk, "last_walk_at must advance on rerun")
        await cache.close()
    }

    func test_reupsert_updatesFieldsNoDuplicate() async throws {
        let cache = try LibraryCache(path: dbPath)
        let t1 = now()
        let t2 = Date(timeIntervalSince1970: t1.timeIntervalSince1970 + 60)

        try await cache.upsertArtist(CachedArtist(
            roonId: "ar:1",
            name: "Original Name",
            sortName: "Original",
            imageKey: "img:1",
            source: "library",
            lastSeen: t1
        ))
        try await cache.upsertArtist(CachedArtist(
            roonId: "ar:1",
            name: "Updated Name",
            sortName: "Updated",
            imageKey: "img:2",
            source: "qobuz",
            lastSeen: t2
        ))

        let stats = try await cache.stats()
        XCTAssertEqual(stats.artistCount, 1, "Re-upsert must not create a duplicate row.")

        let found = try await cache.findArtists(query: "Updated")
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.name, "Updated Name")
        XCTAssertEqual(found.first?.sortName, "Updated")
        XCTAssertEqual(found.first?.imageKey, "img:2")
        XCTAssertEqual(found.first?.source, "qobuz")
        XCTAssertEqual(found.first?.lastSeen, t2)
        await cache.close()
    }

    // MARK: exact lookups (RoonKit's library-first play path)

    // A `synth:` id is HistoryLogger's placeholder for something played but
    // not yet walked; Roon doesn't know it, so playing it does nothing.
    func test_lookupArtistExact_skipsPlaceholderIds() async throws {
        let cache = try LibraryCache(path: dbPath)
        try await cache.upsertArtist(CachedArtist(roonId: "synth:artist:abc", name: "Kali Malone", lastSeen: now()))
        let hit = try await cache.lookupArtistExact(name: "Kali Malone")
        XCTAssertNil(hit)
        await cache.close()
    }

    func test_lookupArtistExact_prefersRealIdOverPlaceholder() async throws {
        let cache = try LibraryCache(path: dbPath)
        try await cache.upsertArtist(CachedArtist(roonId: "synth:artist:abc", name: "Kali Malone", lastSeen: now()))
        try await cache.upsertArtist(CachedArtist(roonId: "a:7", name: "Kali Malone", lastSeen: now()))
        let hit = try await cache.lookupArtistExact(name: "kali malone")
        XCTAssertEqual(hit?.roonId, "a:7")
        await cache.close()
    }

    func test_lookupAlbumExact_skipsPlaceholderIds() async throws {
        let cache = try LibraryCache(path: dbPath)
        try await cache.upsertAlbum(CachedAlbum(roonId: "synth:album:def", title: "Sacrifice", lastSeen: now()))
        let hit = try await cache.lookupAlbumExact(title: "Sacrifice")
        XCTAssertNil(hit)
        await cache.close()
    }
}
