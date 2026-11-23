import XCTest
import RoonKit
import CentipedeCore
@testable import CentipedeMCP

final class HistoryLoggerTests: XCTestCase {

    private var tempDir: URL!
    private var historyPath: URL!

    override func setUp() async throws {
        try await super.setUp()
        tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("centipede-history-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        historyPath = tempDir.appendingPathComponent("history.jsonl")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: tempDir)
        try await super.tearDown()
    }

    // MARK: - Helpers

    /// Builds a `Zone` by round-tripping JSON, since `NowPlaying` and its
    /// nested `ThreeLine` only expose the synthesized `init(from:)`.
    private func zone(
        id: String = "zone-A",
        name: String = "Living Room",
        state: Zone.State = .playing,
        track: String? = nil,
        artist: String? = nil,
        album: String? = nil,
        length: Int? = 240,
        imageKey: String? = nil
    ) -> Zone {
        var json: [String: Any] = [
            "zone_id": id,
            "display_name": name,
            "state": state.rawValue,
            "is_seek_allowed": true,
            "is_pause_allowed": true,
            "is_play_allowed": true,
            "is_previous_allowed": true,
            "is_next_allowed": true,
            "outputs": [],
        ]
        if let track {
            var threeLine: [String: Any] = ["line1": track]
            if let artist { threeLine["line2"] = artist }
            if let album  { threeLine["line3"] = album }
            var np: [String: Any] = ["three_line": threeLine]
            if let length   { np["length"] = length }
            if let imageKey { np["image_key"] = imageKey }
            json["now_playing"] = np
        }
        let data = try! JSONSerialization.data(withJSONObject: json)
        return try! RoonJSON.decoder.decode(Zone.self, from: data)
    }

    // MARK: - Tests

    func test_sameTrackTwice_writesNoRow() async throws {
        let logger = HistoryLogger(path: historyPath)
        let z = zone(track: "Song A", artist: "Artist X", album: "Album Y")

        await logger.observe([z])
        await logger.observe([z])

        let events = try await logger.readAll()
        XCTAssertEqual(events.count, 1, "Only the first snapshot should produce a row.")
        XCTAssertEqual(events.first?.event, "track_change")
        XCTAssertEqual(events.first?.track, "Song A")
    }

    func test_differentTrack_appendsOneRow() async throws {
        let logger = HistoryLogger(path: historyPath)

        await logger.observe([zone(track: "Song A", artist: "Artist X", album: "Album Y")])
        await logger.observe([zone(track: "Song B", artist: "Artist X", album: "Album Y")])

        let events = try await logger.readAll()
        XCTAssertEqual(events.count, 2)
        // Newest first.
        XCTAssertEqual(events[0].track, "Song B")
        XCTAssertEqual(events[1].track, "Song A")
    }

    func test_pauseThenResumeSameTrack_writesNoRow() async throws {
        let logger = HistoryLogger(path: historyPath)

        await logger.observe([zone(state: .playing, track: "Song A", album: "Album Y")])
        await logger.observe([zone(state: .paused,  track: "Song A", album: "Album Y")])
        await logger.observe([zone(state: .playing, track: "Song A", album: "Album Y")])

        let events = try await logger.readAll()
        XCTAssertEqual(events.count, 1, "Pause/resume must not log a track_change row.")
    }

    func test_playingToStopped_writesStopRow() async throws {
        let logger = HistoryLogger(path: historyPath)

        await logger.observe([zone(state: .playing, track: "Song A", album: "Album Y")])
        await logger.observe([zone(state: .stopped, track: nil)])

        let events = try await logger.readAll()
        XCTAssertEqual(events.count, 2)
        // Newest first; the stop must come first.
        XCTAssertEqual(events[0].event, "stop")
        XCTAssertNil(events[0].track, "Stop event must not carry track fields.")
        XCTAssertNil(events[0].album)
        XCTAssertEqual(events[0].state, "stopped")
    }

    func test_twoZonesChangeInSameSnapshot_appendsTwoRows() async throws {
        let logger = HistoryLogger(path: historyPath)

        await logger.observe([
            zone(id: "z1", name: "Living Room", track: "Song A", album: "Album X"),
            zone(id: "z2", name: "Kitchen",     track: "Song B", album: "Album Y"),
        ])
        await logger.observe([
            zone(id: "z1", name: "Living Room", track: "Song A2", album: "Album X"),
            zone(id: "z2", name: "Kitchen",     track: "Song B2", album: "Album Y"),
        ])

        let events = try await logger.readAll()
        XCTAssertEqual(events.count, 4)
        let zoneIds = Set(events.map(\.zoneId))
        XCTAssertEqual(zoneIds, ["z1", "z2"])
    }

    func test_readAll_returnsNewestFirst() async throws {
        let logger = HistoryLogger(path: historyPath)

        await logger.observe([zone(track: "Song A", album: "Album Y")])
        await logger.observe([zone(track: "Song B", album: "Album Y")])

        let events = try await logger.readAll()
        XCTAssertEqual(events.count, 2)
        XCTAssertGreaterThanOrEqual(events[0].t, events[1].t)
        XCTAssertEqual(events[0].track, "Song B")
    }

    func test_observe_withCache_upsertsArtistAlbumTrack() async throws {
        let cachePath = tempDir.appendingPathComponent("library.db")
        let cache = try LibraryCache(path: cachePath)
        let logger = HistoryLogger(path: historyPath, cache: cache)

        await logger.observe([zone(track: "Wagon Wheel", artist: "Old Crow", album: "OCMS")])

        let artists = try await cache.findArtists(query: "Old Crow")
        let albums  = try await cache.findAlbums(title: "OCMS")
        let tracks  = try await cache.findTracks(query: "Wagon Wheel")
        XCTAssertEqual(artists.count, 1)
        XCTAssertEqual(artists.first?.source, "roon-live")
        XCTAssertEqual(albums.count, 1)
        XCTAssertEqual(albums.first?.source, "roon-live")
        XCTAssertEqual(tracks.count, 1)
        XCTAssertEqual(tracks.first?.albumId, albums.first?.roonId)
        XCTAssertEqual(tracks.first?.artistId, artists.first?.roonId)

        // Second observe of a different track on the same artist+album: still
        // 1 artist, but a new album/track row (album hash differs because the
        // album field hasn't changed — actually same album, so just one new
        // track. We assert per-zone state instead with a different album.)
        await logger.observe([zone(track: "Down Home Girl", artist: "Old Crow", album: "Big Iron World")])

        let artistsAfter = try await cache.findArtists(query: "Old Crow")
        let allAlbums    = try await cache.findAlbums(title: "")
        let allTracks    = try await cache.findTracks(query: "")
        XCTAssertEqual(artistsAfter.count, 1, "Same artist must not duplicate.")
        XCTAssertEqual(allAlbums.count, 2, "Different album must produce a second album row.")
        XCTAssertEqual(allTracks.count, 2)

        await cache.close()
    }

    func test_observe_withoutCache_doesNotCrash() async throws {
        // Default initializer uses cache=nil — observe must still write JSONL
        // without raising.
        let logger = HistoryLogger(path: historyPath)
        await logger.observe([zone(track: "Solo", artist: "x", album: "y")])
        let events = try await logger.readAll()
        XCTAssertEqual(events.count, 1)
    }

    func test_roundTrip_preservesAllFields() async throws {
        let logger = HistoryLogger(path: historyPath)

        await logger.observe([zone(
            id: "zone-X",
            name: "Kitchen",
            track: "No Wife",
            artist: "Madduro",
            album: "No Wife",
            length: 233,
            imageKey: "abc123"
        )])
        await logger.observe([zone(
            id: "zone-X",
            name: "Kitchen",
            track: "Other Track",
            artist: "Madduro",
            album: "Other Album",
            length: 180,
            imageKey: "def456"
        )])
        await logger.observe([zone(
            id: "zone-X",
            name: "Kitchen",
            state: .stopped,
            track: nil
        )])

        let events = try await logger.readAll()
        XCTAssertEqual(events.count, 3)

        // Newest = stop
        XCTAssertEqual(events[0].event, "stop")
        XCTAssertEqual(events[0].zoneId, "zone-X")
        XCTAssertEqual(events[0].zone, "Kitchen")
        XCTAssertEqual(events[0].state, "stopped")
        XCTAssertNil(events[0].track)

        // Middle = "Other Track"
        XCTAssertEqual(events[1].event, "track_change")
        XCTAssertEqual(events[1].track, "Other Track")
        XCTAssertEqual(events[1].artist, "Madduro")
        XCTAssertEqual(events[1].album, "Other Album")
        XCTAssertEqual(events[1].imageKey, "def456")
        XCTAssertEqual(events[1].lengthSec, 180)
        XCTAssertEqual(events[1].state, "playing")

        // Oldest = "No Wife"
        XCTAssertEqual(events[2].event, "track_change")
        XCTAssertEqual(events[2].track, "No Wife")
        XCTAssertEqual(events[2].artist, "Madduro")
        XCTAssertEqual(events[2].album, "No Wife")
        XCTAssertEqual(events[2].imageKey, "abc123")
        XCTAssertEqual(events[2].lengthSec, 233)
    }
}
