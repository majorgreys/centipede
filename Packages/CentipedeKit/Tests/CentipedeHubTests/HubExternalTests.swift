import XCTest
import HQPlayerKit
import LastFM
@testable import CentipedeHub

private struct StubLastFM: LastFMFetching {
    func topArtists(window: LastFMWindow, limit: Int) async throws -> [LastFMArtistRanking] { [] }
    func topAlbums(window: LastFMWindow, limit: Int) async throws -> [LastFMAlbumRanking] { [] }
    func topTracks(window: LastFMWindow, limit: Int) async throws -> [LastFMTrackRanking] {
        [LastFMTrackRanking(name: "Song", artist: "Band", playcount: 3)]
    }
    func recentTracks(limit: Int) async throws -> [LastFMRecentTrack] { [] }
    func lovedTracks(limit: Int) async throws -> [LastFMTrackRanking] { [] }
}

final class HubExternalTests: XCTestCase {
    private var dir: URL!
    override func setUp() async throws { dir = try HubFixtures.tempDir() }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    private func hub(external: ExternalServices = .live) -> Hub {
        HubFixtures.makeHub(FakeRoon(), configDir: dir, external: external)
    }

    func test_hqplayerUnconfiguredBadRequest() async throws {
        let hub = hub()
        do {
            _ = try await hub.hqStatus()
            XCTFail("expected error")
        } catch let e as HubError {
            XCTAssertEqual(e.code, .badRequest)
            XCTAssertEqual(e.message, "HQPlayer isn't configured (~/.config/centipede/hqplayer.json)")
        }
    }

    func test_hqProfilesReadsConfigDirWithoutConnecting() async throws {
        try #"{"host":"","profiles":[{"name":"dsd","mode":"DSD","volume_limit":-6}]}"#
            .write(to: dir.appendingPathComponent("hqplayer.json"), atomically: true, encoding: .utf8)
        let p = try await hub().hqProfiles()
        XCTAssertEqual(p.profiles.map(\.name), ["dsd"])
    }

    func test_moodMissingNotFoundListsAvailable() async throws {
        let moods = dir.appendingPathComponent("moods")
        try FileManager.default.createDirectory(at: moods, withIntermediateDirectories: true)
        try "calm prompt".write(to: moods.appendingPathComponent("calm.md"), atomically: true, encoding: .utf8)
        try "x".write(to: moods.appendingPathComponent("late-night.md"), atomically: true, encoding: .utf8)
        let hub = hub()
        let ok = try await hub.mood(name: "calm")
        XCTAssertEqual(ok.prompt, "calm prompt")
        do {
            _ = try await hub.mood(name: "nope")
            XCTFail("expected error")
        } catch let e as HubError {
            XCTAssertEqual(e.code, .notFound)
            XCTAssertEqual(e.message, "Mood 'nope' not found. Available moods: calm, late-night")
        }
        do {
            _ = try await hub.mood(name: "../config")
            XCTFail("expected error")
        } catch let e as HubError {
            XCTAssertEqual(e.code, .notFound)
        }
    }

    func test_lastfmShape() async throws {
        try #"{"apiKey":"k","username":"u"}"#
            .write(to: dir.appendingPathComponent("lastfm.json"), atomically: true, encoding: .utf8)
        let ext = ExternalServices(
            makeHQPlayer: { HQPlayerClient(host: $0, port: $1) },
            makeLastFM: { _ in StubLastFM() })
        let s = try await hub(external: ext).lastfm(kind: .tracks, window: "7day", limit: 5)
        XCTAssertEqual(s.window, "7day")
        guard case .tracks(let items) = s.items else { return XCTFail("kind") }
        XCTAssertEqual(items.first?.name, "Song")
        XCTAssertEqual(items.first?.playcount, 3)
        XCTAssertNil(items.first?.url)
    }

    func test_lastfmUnconfiguredAndBadWindow() async throws {
        do { _ = try await hub().lastfm(kind: .artists, window: "3month", limit: 5); XCTFail() }
        catch let e as HubError { XCTAssertEqual(e.code, .badRequest) }
    }
}
