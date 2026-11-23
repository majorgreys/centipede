import XCTest
import CentipedeCore
import RoonKit
@testable import CentipedeHub

final class HubHistoryTests: XCTestCase {
    private var dir: URL!
    private var fake: FakeRoon!

    override func setUp() async throws {
        dir = try HubFixtures.tempDir()
        fake = FakeRoon()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func zone(_ track: String, artist: String = "Artist", album: String = "Album", state: String = "playing",
                      id: String = "z1", name: String = "Office") -> Zone {
        HubFixtures.zone(id: id, name: name, state: state, track: track, artist: artist, album: album, length: 200)
    }

    private func historyFile() -> URL { dir.appendingPathComponent("history.jsonl") }

    func test_historyRecordedWithoutAnyRequest() async throws {
        let hub = HubFixtures.makeHub(fake, configDir: dir)
        fake.setConnected()
        fake.sendZones([zone("Song A"), zone("Other", id: "z2", name: "Kitchen")])
        fake.sendZones([zone("Song B"), zone("Other", id: "z2", name: "Kitchen")])

        // No history request was made; the file fills from zone updates alone.
        await eventually {
            let text = (try? String(contentsOf: self.historyFile(), encoding: .utf8)) ?? ""
            return text.split(separator: "\n").count == 3
        }
        let events = try await hub.historyRecent(window: "1h", zone: nil, limit: 100).events
        XCTAssertEqual(Set(events.map(\.track)), ["Song A", "Song B", "Other"])
        XCTAssertTrue(events.allSatisfy { $0.event == "track_change" })
        withExtendedLifetime(hub) {}
    }

    func test_relaunchDoesNotRelogCurrentTrack() async throws {
        do {
            let hub = HubFixtures.makeHub(fake, configDir: dir)
            fake.setConnected()
            fake.sendZones([zone("Song A", state: "paused")])
            await eventually { ((try? await hub.historyRecent(window: "1h", zone: nil, limit: 10).events.count) ?? 0) == 1 }
        }

        // "Relaunch": a fresh hub over the same dir sees the same paused track.
        let fake2 = FakeRoon()
        let hub2 = HubFixtures.makeHub(fake2, configDir: dir)
        fake2.setConnected()
        fake2.sendZones([zone("Song A", state: "paused")])
        fake2.sendZones([zone("Song B", state: "playing")])
        await eventually { ((try? await hub2.historyRecent(window: "1h", zone: nil, limit: 10).events.count) ?? 0) == 2 }
        let tracks = try await hub2.historyRecent(window: "1h", zone: nil, limit: 10).events.map(\.track)
        XCTAssertEqual(tracks, ["Song B", "Song A"])   // newest first; Song A once
    }

    func test_historyQueriesShape() async throws {
        let hub = HubFixtures.makeHub(fake, configDir: dir)
        fake.setConnected()
        fake.sendZones([zone("Roygbiv", artist: "Boards of Canada", album: "MHTRTC")])
        fake.sendZones([zone("Windowlicker", artist: "Aphex Twin", album: "Windowlicker EP")])
        await eventually { ((try? await hub.historyToday().events.count) ?? 0) == 2 }

        let today = try await hub.historyToday().events
        XCTAssertEqual(today.first?.track, "Windowlicker")   // newest first
        XCTAssertEqual(today.first?.zoneId, "z1")
        XCTAssertEqual(today.first?.zone, "Office")
        XCTAssertEqual(today.first?.lengthSec, 200)
        XCTAssertNotNil(HistoryEvent.isoFractional.date(from: today[0].t))

        let byArtist = try await hub.historyArtist("boards", limit: 10).events
        XCTAssertEqual(byArtist.map(\.track), ["Roygbiv"])
        let byAlbum = try await hub.historyAlbum("EP", limit: 10).events
        XCTAssertEqual(byAlbum.map(\.track), ["Windowlicker"])
        let limited = try await hub.historyRecent(window: "1d", zone: nil, limit: 1).events
        XCTAssertEqual(limited.count, 1)
        let otherZone = try await hub.historyRecent(window: "1d", zone: "nope", limit: 10).events
        XCTAssertTrue(otherZone.isEmpty)

        let last = try await hub.historyLast(track: "roy", album: nil)
        XCTAssertEqual(last.event?.track, "Roygbiv")
        let miss = try await hub.historyLast(track: "zzz", album: nil)
        XCTAssertNil(miss.event)

        do {
            _ = try await hub.historyRecent(window: "2h", zone: nil, limit: 10)
            XCTFail("expected bad_request")
        } catch let e as HubError { XCTAssertEqual(e.code, .badRequest) }
        do {
            _ = try await hub.historyLast(track: nil, album: "")
            XCTFail("expected bad_request")
        } catch let e as HubError { XCTAssertEqual(e.code, .badRequest) }
    }
}
