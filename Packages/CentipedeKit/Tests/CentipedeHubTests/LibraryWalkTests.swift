import XCTest
import CentipedeCore
import RoonKit
@testable import CentipedeHub

/// The hub walks the library by itself on connect (never walked, or a week
/// old), at most one walk at a time, and prunes only after a complete walk.
final class LibraryWalkTests: XCTestCase {
    private var dir: URL!
    private var fake: FakeRoon!
    private var hub: Hub!
    /// The hub's wall clock: fixed, a little before the walk's own stamps.
    private let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 1)

    override func setUp() async throws {
        dir = try HubFixtures.tempDir()
        fake = FakeRoon()
        let now = self.now
        hub = HubFixtures.makeHub(fake, configDir: dir, timing: .init(wallClock: { now }))
    }

    override func tearDown() async throws {
        hub = nil
        try? FileManager.default.removeItem(at: dir)
    }

    private var cache: LibraryCache {
        get async { await hub.library! }
    }

    /// Sends `.connected` and waits until the hub has run that connect's
    /// auto-walk check.
    private func connect() async {
        let before = await hub.autoWalkCheck
        fake.setConnected()
        await eventually { await self.hub.autoWalkCheck != before }
        await hub.autoWalkCheck?.value
    }

    private func walkCount() async -> Int { await fake.walkCount }

    private func artistNames() async throws -> Set<String> {
        Set(try await cache.findArtists(query: "", limit: 100).map(\.name))
    }

    /// A library row no walk will see again, and a played-only one.
    private func seedOldRows() async throws {
        let old = now.addingTimeInterval(-24 * 3600)
        try await cache.upsertArtist(CachedArtist(
            roonId: LibraryIds.artist("Gone Artist"), name: "Gone Artist", source: "library", lastSeen: old))
        try await cache.upsertArtist(CachedArtist(
            roonId: LibraryIds.artist("Played Artist"), name: "Played Artist", source: "roon-live", lastSeen: old))
    }

    func test_autoWalkStartsWhenNeverWalked() async throws {
        await connect()
        await eventually { await self.walkCount() == 1 }
        await eventually { (try? await self.hub.libraryRebuildStatus().status) == .idle }
        let walks = await walkCount()
        XCTAssertEqual(walks, 1)
    }

    func test_autoWalkStartsWhenStale() async throws {
        try await cache.setLastWalkAt(now.addingTimeInterval(-8 * 24 * 3600))
        await connect()
        await eventually { await self.walkCount() == 1 }
    }

    func test_autoWalkSkippedWhenFresh() async throws {
        try await cache.setLastWalkAt(now.addingTimeInterval(-24 * 3600))
        await connect()
        let walks = await walkCount()
        XCTAssertEqual(walks, 0)
        let status = try await hub.libraryRebuildStatus()
        XCTAssertEqual(status.status, .idle)
        XCTAssertNil(status.sessionId)
    }

    func test_autoWalkNotRestartedOnReconnect() async throws {
        await fake.setHoldWalk(true)
        await connect()
        await eventually { await self.walkCount() == 1 }
        await connect()
        await connect()
        let walks = await walkCount()
        XCTAssertEqual(walks, 1)
        let status = try await hub.libraryRebuildStatus()
        XCTAssertEqual(status.status, .running)
        await fake.setHoldWalk(false)
        await eventually { (try? await self.hub.libraryRebuildStatus().status) == .idle }
    }

    func test_autoWalkStartsWhenLegacyKeyRowsExist() async throws {
        // A 0.2.x walk: recent, but its rows carry browse keys.
        try await cache.upsertArtist(CachedArtist(
            roonId: "946:74", name: "Legacy Artist", source: "library", lastSeen: now.addingTimeInterval(-3600)))
        try await cache.setLastWalkAt(now.addingTimeInterval(-3600))
        await connect()
        await eventually { await self.walkCount() == 1 }
        await eventually { (try? await self.hub.libraryRebuildStatus().status) == .idle }
    }

    func test_walkWithFailuresStillDropsLegacyRows() async throws {
        try await seedOldRows()   // a stale synth library row and a roon-live one
        let old = now.addingTimeInterval(-3600)
        try await cache.upsertArtist(CachedArtist(roonId: "946:74", name: "Legacy Artist", source: "library", lastSeen: old))
        try await cache.upsertAlbum(CachedAlbum(roonId: "946:75", title: "Legacy LP", artistId: "946:74", source: "library", lastSeen: old))
        try await cache.upsertTrack(CachedTrack(roonId: "946:76", title: "Legacy Song", albumId: "946:75", artistId: "946:74", lastSeen: old))
        try await cache.setLastWalkAt(old)
        await fake.setWalkFailures(1)

        await connect()
        await eventually { await self.walkCount() == 1 }
        await eventually { (try? await self.hub.libraryRebuildStatus().status) == .idle }
        let names = try await artistNames()
        XCTAssertEqual(names, ["Boards of Canada", "Gone Artist", "Played Artist"])
        let legacyAlbums = try await cache.findAlbums(title: "Legacy", limit: 10)
        XCTAssertTrue(legacyAlbums.isEmpty)
        let legacyTracks = try await cache.findTracks(query: "Legacy", limit: 10)
        XCTAssertTrue(legacyTracks.isEmpty)
        let legacy = try await cache.hasLegacyLibraryRows()
        XCTAssertFalse(legacy)

        // Fresh and re-keyed now: the next connect doesn't walk again.
        await connect()
        let walks = await walkCount()
        XCTAssertEqual(walks, 1)
    }

    func test_walkWithFailuresDoesNotPrune() async throws {
        try await seedOldRows()
        await fake.setWalkFailures(1)
        await connect()
        await eventually { await self.walkCount() == 1 }
        await eventually { (try? await self.hub.libraryRebuildStatus().status) == .idle }
        let names = try await artistNames()
        XCTAssertEqual(names, ["Boards of Canada", "Gone Artist", "Played Artist"])
        // Still a completed walk: RoonKit records it.
        let stats = try await cache.stats()
        XCTAssertNotNil(stats.lastWalkAt)
    }

    func test_rebuildJoinsAutoWalk() async throws {
        await fake.setHoldWalk(true)
        await connect()
        await eventually { await self.walkCount() == 1 }
        let running = try await hub.libraryRebuildStatus()
        XCTAssertEqual(running.status, .running)
        let joined = try await hub.libraryRebuild()
        XCTAssertEqual(joined.sessionId, running.sessionId)
        await fake.setHoldWalk(false)
        await eventually { (try? await self.hub.libraryRebuildStatus().status) == .idle }
        let walks = await walkCount()
        XCTAssertEqual(walks, 1)
    }

    func test_completedWalkPrunesUnseenRows() async throws {
        try await seedOldRows()
        await fake.setHoldWalk(true)
        await connect()
        await eventually { await self.walkCount() == 1 }
        // Still there while the walk runs.
        let during = try await artistNames()
        XCTAssertEqual(during, ["Gone Artist", "Played Artist"])

        await fake.setHoldWalk(false)
        await eventually { (try? await self.hub.libraryRebuildStatus().status) == .idle }
        let after = try await artistNames()
        XCTAssertEqual(after, ["Boards of Canada", "Played Artist"])
        let stats = try await cache.stats()
        XCTAssertNotNil(stats.lastWalkAt)
        let status = try await hub.libraryRebuildStatus()
        XCTAssertEqual([status.artists, status.albums, status.tracks], [2, 1, 1])
    }

    func test_interruptedWalkDoesNotPrune() async throws {
        try await seedOldRows()
        await fake.setWalkError(URLError(.networkConnectionLost))
        await connect()
        await eventually { (try? await self.hub.libraryRebuildStatus().status) == .failed }
        let names = try await artistNames()
        XCTAssertEqual(names, ["Gone Artist", "Played Artist"])
        let stats = try await cache.stats()
        XCTAssertNil(stats.lastWalkAt)
    }

    func test_cancelledWalkDoesNotPrune() async throws {
        try await seedOldRows()
        await fake.setHoldWalk(true)
        await connect()
        await eventually { await self.walkCount() == 1 }
        let walk = await hub.rebuildTask
        walk?.cancel()
        await eventually { (try? await self.hub.libraryRebuildStatus().error) == "cancelled" }
        let names = try await artistNames()
        XCTAssertEqual(names, ["Gone Artist", "Played Artist"])
        let stats = try await cache.stats()
        XCTAssertNil(stats.lastWalkAt)
    }
}
