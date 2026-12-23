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
        // Re-driving the same names through the LibraryWalkSink conformance
        // produces no duplicate rows: the ids are minted from the names.
        let cache = try LibraryCache(path: dbPath)

        let firstWalk = Date(timeIntervalSince1970: 1_700_000_000)
        for _ in 0..<2 {
            try await cache.upsertWalkArtist(name: "Big Thief", imageKey: "img-bt")
            try await cache.upsertWalkAlbum(title: "Two Hands", artistName: "Big Thief", year: 2019, imageKey: nil)
            try await cache.upsertWalkTrack(title: "Rock and Sing", albumTitle: "Two Hands", artistName: "Big Thief", lengthSec: 222, imageKey: nil)
        }
        try await cache.setWalkCompleted(at: firstWalk)

        let stats = try await cache.stats()
        XCTAssertEqual(stats.artistCount, 1, "re-walk must not create duplicate artist rows")
        XCTAssertEqual(stats.albumCount, 1)
        XCTAssertEqual(stats.trackCount, 1)
        XCTAssertEqual(stats.lastWalkAt, firstWalk)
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
            source: "roon-live",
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

    // MARK: shared ids (HistoryLogger and the walk)

    // The expected strings were computed once from HistoryLogger's private
    // synthId before it moved into LibraryIds; played rows already on disk
    // carry these ids, so they must never change.
    func test_libraryIdsMatchHistoryLogger() {
        XCTAssertEqual(LibraryIds.artist("Big Thief"),
                       "synth:artist:537d8b5fba8251492a99e41ec74f78903201d1cc774fc92f6295ab2e5e54c97d")
        XCTAssertEqual(LibraryIds.album(artist: "Big Thief", title: "Dragon New Warm Mountain"),
                       "synth:album:ec01a38276c8dd1289f0c6c6b6dd4de8ffd9f74e50b15bf91cb26bcd9f121166")
        XCTAssertEqual(LibraryIds.track(artist: "Big Thief", album: "Dragon New Warm Mountain", title: "Simulation Swarm"),
                       "synth:track:44408aada5990523c89b6bccab408440f86ab768be9ef03e9b243707bff22861")
    }

    private let artist = "Big Thief"
    private let album = "Dragon New Warm Mountain"
    private let track = "Simulation Swarm"

    /// Writes the rows HistoryLogger writes for one play.
    private func play(into cache: LibraryCache, at t: Date) async throws {
        let ar = LibraryIds.artist(artist)
        let al = LibraryIds.album(artist: artist, title: album)
        try await cache.upsertArtist(CachedArtist(roonId: ar, name: artist, source: "roon-live", lastSeen: t))
        try await cache.upsertAlbum(CachedAlbum(roonId: al, title: album, artistId: ar, source: "roon-live", lastSeen: t))
        try await cache.upsertTrack(CachedTrack(
            roonId: LibraryIds.track(artist: artist, album: album, title: track),
            title: track, albumId: al, artistId: ar, lastSeen: t))
    }

    private func walk(into cache: LibraryCache) async throws {
        try await cache.upsertWalkArtist(name: artist, imageKey: nil)
        try await cache.upsertWalkAlbum(title: album, artistName: artist, year: 2022, imageKey: nil)
        try await cache.upsertWalkTrack(title: track, albumTitle: album, artistName: artist, lengthSec: 200, imageKey: nil)
    }

    func test_walkSinkMergesWithPlayedRows() async throws {
        let cache = try LibraryCache(path: dbPath)
        try await play(into: cache, at: now())
        try await walk(into: cache)

        let stats = try await cache.stats()
        XCTAssertEqual(stats.artistCount, 1)
        XCTAssertEqual(stats.albumCount, 1)
        XCTAssertEqual(stats.trackCount, 1)
        let artists = try await cache.findArtists(query: artist)
        XCTAssertEqual(artists.map(\.source), ["library"])
        let albums = try await cache.findAlbums(title: album)
        XCTAssertEqual(albums.map(\.source), ["library"])
        XCTAssertEqual(albums.first?.artistId, LibraryIds.artist(artist))
        let tracks = try await cache.tracksByAlbum(albumId: LibraryIds.album(artist: artist, title: album))
        XCTAssertEqual(tracks.map(\.title), [track])
        await cache.close()
    }

    func test_playedRowKeepsLibrarySource() async throws {
        let cache = try LibraryCache(path: dbPath)
        try await walk(into: cache)
        let later = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) + 3600)
        try await play(into: cache, at: later)

        let artists = try await cache.findArtists(query: artist)
        XCTAssertEqual(artists.map(\.source), ["library"])
        XCTAssertEqual(artists.first?.lastSeen, later)
        let albums = try await cache.findAlbums(title: album)
        XCTAssertEqual(albums.map(\.source), ["library"])
        XCTAssertEqual(albums.first?.lastSeen, later)
        await cache.close()
    }

    // A play carries no year or album art for the album row: it must not
    // erase what the walk saved.
    func test_playedRowKeepsWalkedYearAndImage() async throws {
        let cache = try LibraryCache(path: dbPath)
        try await cache.upsertWalkArtist(name: artist, imageKey: "img-artist")
        try await cache.upsertWalkAlbum(title: album, artistName: artist, year: 2022, imageKey: "img-album")
        try await play(into: cache, at: now())

        let artists = try await cache.findArtists(query: artist)
        XCTAssertEqual(artists.first?.imageKey, "img-artist")
        let albums = try await cache.findAlbums(title: album)
        XCTAssertEqual(albums.first?.year, 2022)
        XCTAssertEqual(albums.first?.imageKey, "img-album")
        await cache.close()
    }

    // MARK: exact lookups (RoonKit's library-first play path)

    func test_lookupArtistExactReturnsLibrarySpelling() async throws {
        let cache = try LibraryCache(path: dbPath)
        try await play(into: cache, at: now())
        let liveOnly = try await cache.lookupArtistExact(name: "big thief")
        XCTAssertNil(liveOnly, "a roon-live row alone is not in the library")

        try await walk(into: cache)
        let hit = try await cache.lookupArtistExact(name: "big thief")
        XCTAssertEqual(hit, "Big Thief")
        let miss = try await cache.lookupArtistExact(name: "big thie")
        XCTAssertNil(miss, "exact match only")
        await cache.close()
    }

    func test_lookupAlbumExactReturnsTitleAndArtist() async throws {
        let cache = try LibraryCache(path: dbPath)
        try await play(into: cache, at: now())
        let liveOnly = try await cache.lookupAlbumExact(title: "dragon new warm mountain")
        XCTAssertNil(liveOnly)

        try await walk(into: cache)
        let hit = try await cache.lookupAlbumExact(title: "dragon new warm mountain")
        XCTAssertEqual(hit?.title, "Dragon New Warm Mountain")
        XCTAssertEqual(hit?.artistName, "Big Thief")
        await cache.close()
    }

    func test_hasLegacyLibraryRows() async throws {
        let when = Date(timeIntervalSince1970: 1_700_000_000)
        let synthOnly = try LibraryCache(path: dbPath)
        let empty = try await synthOnly.hasLegacyLibraryRows()
        XCTAssertFalse(empty, "empty")
        try await synthOnly.upsertArtist(CachedArtist(roonId: "synth:artist:a", name: "A", source: "library", lastSeen: when))
        try await synthOnly.upsertAlbum(CachedAlbum(roonId: "synth:album:a", title: "LP", artistId: "synth:artist:a", source: "library", lastSeen: when))
        try await synthOnly.upsertTrack(CachedTrack(roonId: "synth:track:a", title: "Song", albumId: "synth:album:a", artistId: "synth:artist:a", lastSeen: when))
        // A played-only row with a non-synth id isn't a walked row.
        try await synthOnly.upsertArtist(CachedArtist(roonId: "live:1", name: "Live", source: "roon-live", lastSeen: when))
        let synth = try await synthOnly.hasLegacyLibraryRows()
        XCTAssertFalse(synth, "synth library rows only")

        for kind in ["artist", "album", "track"] {
            let path = dbPath.deletingLastPathComponent().appendingPathComponent("legacy-\(kind).db")
            let cache = try LibraryCache(path: path)
            switch kind {
            case "artist":
                try await cache.upsertArtist(CachedArtist(roonId: "946:74", name: "Old", source: "library", lastSeen: when))
            case "album":
                try await cache.upsertAlbum(CachedAlbum(roonId: "946:75", title: "Old LP", source: "library", lastSeen: when))
            default:
                try await cache.upsertAlbum(CachedAlbum(roonId: "synth:album:b", title: "LP", source: "library", lastSeen: when))
                try await cache.upsertTrack(CachedTrack(roonId: "946:76", title: "Old Song", albumId: "synth:album:b", lastSeen: when))
            }
            let legacy = try await cache.hasLegacyLibraryRows()
            XCTAssertTrue(legacy, "legacy \(kind) row")
        }
    }

    func test_dropLegacyLibraryRowsKeepsSynthAndLiveRows() async throws {
        let cache = try LibraryCache(path: dbPath)
        let when = Date(timeIntervalSince1970: 1_700_000_000)
        // Legacy library rows: go (the synth-id track on a legacy album too).
        try await cache.upsertArtist(CachedArtist(roonId: "946:74", name: "Legacy", source: "library", lastSeen: when))
        try await cache.upsertAlbum(CachedAlbum(roonId: "946:75", title: "Legacy LP", artistId: "946:74", source: "library", lastSeen: when))
        try await cache.upsertTrack(CachedTrack(roonId: "946:76", title: "Legacy Song", albumId: "946:75", lastSeen: when))
        try await cache.upsertTrack(CachedTrack(roonId: "synth:track:x", title: "On Legacy LP", albumId: "946:75", lastSeen: when))
        // A legacy track on a synth library album: goes.
        try await cache.upsertAlbum(CachedAlbum(roonId: "synth:album:s", title: "Synth LP", artistId: "synth:artist:s", source: "library", lastSeen: when))
        try await cache.upsertTrack(CachedTrack(roonId: "946:77", title: "Old Key Song", albumId: "synth:album:s", lastSeen: when))
        // Synth library rows: stay.
        try await cache.upsertArtist(CachedArtist(roonId: "synth:artist:s", name: "Synth", source: "library", lastSeen: when))
        try await cache.upsertTrack(CachedTrack(roonId: "synth:track:s", title: "Synth Song", albumId: "synth:album:s", lastSeen: when))
        // roon-live rows, even with non-synth ids: stay.
        try await cache.upsertArtist(CachedArtist(roonId: "live:1", name: "Live", source: "roon-live", lastSeen: when))
        try await cache.upsertAlbum(CachedAlbum(roonId: "live:2", title: "Live LP", artistId: "live:1", source: "roon-live", lastSeen: when))
        try await cache.upsertTrack(CachedTrack(roonId: "live:3", title: "Live Song", albumId: "live:2", lastSeen: when))

        let dropped = try await cache.dropLegacyLibraryRows()
        XCTAssertEqual(dropped, 5)
        let artists = try await cache.findArtists(query: "", limit: 10).map(\.roonId)
        XCTAssertEqual(Set(artists), ["synth:artist:s", "live:1"])
        let albums = try await cache.findAlbums(title: "", limit: 10).map(\.roonId)
        XCTAssertEqual(Set(albums), ["synth:album:s", "live:2"])
        let tracks = try await cache.findTracks(query: "", limit: 10).map(\.roonId)
        XCTAssertEqual(Set(tracks), ["synth:track:s", "live:3"])
        let legacy = try await cache.hasLegacyLibraryRows()
        XCTAssertFalse(legacy)
    }

    func test_pruneDeletesOnlyUnseenLibraryRows() async throws {
        let cache = try LibraryCache(path: dbPath)
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        let cutoff = Date(timeIntervalSince1970: 1_700_000_500)
        let fresh = Date(timeIntervalSince1970: 1_700_001_000)

        // Old library rows: go.
        try await cache.upsertArtist(CachedArtist(roonId: "synth:artist:old", name: "Old", source: "library", lastSeen: old))
        try await cache.upsertAlbum(CachedAlbum(roonId: "synth:album:old", title: "Old LP", artistId: "synth:artist:old", source: "library", lastSeen: old))
        try await cache.upsertTrack(CachedTrack(roonId: "synth:track:old", title: "Old Song", albumId: "synth:album:old", artistId: "synth:artist:old", lastSeen: old))
        // Fresh library rows: stay.
        try await cache.upsertArtist(CachedArtist(roonId: "synth:artist:new", name: "New", source: "library", lastSeen: fresh))
        try await cache.upsertAlbum(CachedAlbum(roonId: "synth:album:new", title: "New LP", artistId: "synth:artist:new", source: "library", lastSeen: fresh))
        try await cache.upsertTrack(CachedTrack(roonId: "synth:track:new", title: "New Song", albumId: "synth:album:new", artistId: "synth:artist:new", lastSeen: fresh))
        // Old roon-live rows: stay.
        try await cache.upsertArtist(CachedArtist(roonId: "synth:artist:live", name: "Live", source: "roon-live", lastSeen: old))
        try await cache.upsertAlbum(CachedAlbum(roonId: "synth:album:live", title: "Live LP", artistId: "synth:artist:live", source: "roon-live", lastSeen: old))
        try await cache.upsertTrack(CachedTrack(roonId: "synth:track:live", title: "Live Song", albumId: "synth:album:live", artistId: "synth:artist:live", lastSeen: old))

        let deleted = try await cache.pruneLibraryRows(seenBefore: cutoff)
        XCTAssertEqual(deleted, 3)

        let stats = try await cache.stats()
        XCTAssertEqual(stats.artistCount, 2)
        XCTAssertEqual(stats.albumCount, 2)
        XCTAssertEqual(stats.trackCount, 2)
        let oldArtist = try await cache.findArtists(query: "Old")
        XCTAssertTrue(oldArtist.isEmpty)
        let oldTracks = try await cache.findTracks(query: "Old Song")
        XCTAssertTrue(oldTracks.isEmpty)
        let liveTracks = try await cache.findTracks(query: "Live Song")
        XCTAssertEqual(liveTracks.count, 1)
        let newTracks = try await cache.findTracks(query: "New Song")
        XCTAssertEqual(newTracks.count, 1)
        await cache.close()
    }
}
