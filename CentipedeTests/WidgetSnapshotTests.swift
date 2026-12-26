import XCTest
@testable import CentipedeUITestHost
import CentipedeCore
import RoonKit

final class WidgetSnapshotTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("widget-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func snapshot(_ status: NowPlayingSnapshot.Status = .playing,
                          updatedAt: Date = Date(timeIntervalSince1970: 1_800_000_000)) -> NowPlayingSnapshot {
        NowPlayingSnapshot(status: status, zone: "HQPlayer", title: "Nivedan",
                           artist: "Debashish Bhattacharya", album: "Calcutta Chronicles",
                           coverKey: "k1", updatedAt: updatedAt)
    }

    private func mode(_ url: URL) throws -> Int {
        try (FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as! NSNumber).intValue
    }

    func testRoundTrip() throws {
        let s = snapshot()
        try WidgetFiles.writeSnapshot(s, in: dir)
        let read = try XCTUnwrap(WidgetFiles.read(in: dir))
        XCTAssertEqual(read.snapshot, s)
        XCTAssertNil(read.cover)
    }

    func testStaleAfter15Minutes() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(snapshot(updatedAt: now - 14 * 60).effectiveStatus(now: now), .playing)
        XCTAssertEqual(snapshot(updatedAt: now - 16 * 60).effectiveStatus(now: now), .notRunning)
        XCTAssertEqual(NowPlayingSnapshot.staleAfter, 15 * 60)
    }

    func testFutureUpdatedAtIsFresh() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(snapshot(updatedAt: now + 3600).effectiveStatus(now: now), .playing)
    }

    func testFileModes() throws {
        try WidgetFiles.writeCover(Data([1, 2, 3]), in: dir)
        try WidgetFiles.writeSnapshot(snapshot(), in: dir)
        XCTAssertEqual(try mode(dir), 0o700)
        XCTAssertEqual(try mode(dir.appendingPathComponent(WidgetFiles.snapshotName)), 0o600)
        XCTAssertEqual(try mode(dir.appendingPathComponent(WidgetFiles.coverName)), 0o600)
    }

    func testWriteCoverNilRemovesFile() throws {
        try WidgetFiles.writeCover(Data([1, 2, 3]), in: dir)
        try WidgetFiles.writeCover(nil, in: dir)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent(WidgetFiles.coverName).path))
    }

    func testCoverIsReadBack() throws {
        try WidgetFiles.writeCover(Data([1, 2, 3]), in: dir)
        try WidgetFiles.writeSnapshot(snapshot(), in: dir)
        XCTAssertEqual(WidgetFiles.read(in: dir)?.cover, Data([1, 2, 3]))
    }

    func testReadMissingOrCorrupt() throws {
        XCTAssertNil(WidgetFiles.read(in: dir))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: dir.appendingPathComponent(WidgetFiles.snapshotName))
        XCTAssertNil(WidgetFiles.read(in: dir))
    }

    func testSameContentIgnoresUpdatedAt() {
        let a = snapshot(updatedAt: Date(timeIntervalSince1970: 1))
        let b = snapshot(updatedAt: Date(timeIntervalSince1970: 2))
        XCTAssertTrue(a.sameContent(as: b))
        var c = b
        c.status = .paused
        XCTAssertFalse(a.sameContent(as: c))
    }

    func testPathsAgree() {
        XCTAssertTrue(CentipedePaths.widgetDir.path.hasSuffix(WidgetFiles.relativeDir))
        XCTAssertTrue(WidgetFiles.defaultDir().path.hasSuffix(WidgetFiles.relativeDir))
    }
}

/// `Player.State` → what the widget is told (`NowPlayingSnapshot.derive`).
final class WidgetSnapshotDeriveTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func zone(_ state: String = "playing", track: Bool = true, imageKey: String? = "img1",
                     seek: Int = 10, name: String = "HQPlayer") throws -> Zone {
        let key = imageKey.map { #", "image_key": "\#($0)""# } ?? ""
        let np = track ? #", "now_playing": {"three_line": {"line1": "Nivedan", "line2": "Debashish Bhattacharya", "line3": "Calcutta Chronicles"}, "length": 400, "seek_position": \#(seek)\#(key)}"# : ""
        let json = """
        {"zone_id": "z1", "display_name": "\(name)", "state": "\(state)"\(np),
         "is_seek_allowed": true, "is_pause_allowed": true, "is_play_allowed": true,
         "is_previous_allowed": true, "is_next_allowed": true, "outputs": []}
        """
        return try RoonJSON.decoder.decode(Zone.self, from: Data(json.utf8))
    }

    func testPlayingMaps() throws {
        let s = try XCTUnwrap(NowPlayingSnapshot.derive(from: .playing(Self.zone()), previous: nil, now: now))
        XCTAssertEqual(s, NowPlayingSnapshot(status: .playing, zone: "HQPlayer", title: "Nivedan",
                                             artist: "Debashish Bhattacharya", album: "Calcutta Chronicles",
                                             coverKey: "img1", updatedAt: now))
    }

    func testPausedMaps() throws {
        let s = try XCTUnwrap(NowPlayingSnapshot.derive(from: .playing(Self.zone("paused")), previous: nil, now: now))
        XCTAssertEqual(s.status, .paused)
        XCTAssertEqual(s.title, "Nivedan")
    }

    func testLoadingCountsAsPaused() throws {
        let s = try XCTUnwrap(NowPlayingSnapshot.derive(from: .playing(Self.zone("loading")), previous: nil, now: now))
        XCTAssertEqual(s.status, .paused)
    }

    func testIdleIsStopped() throws {
        let s = try XCTUnwrap(NowPlayingSnapshot.derive(from: .idle(Self.zone("stopped", track: false)), previous: nil, now: now))
        XCTAssertEqual(s, NowPlayingSnapshot(status: .stopped, zone: "HQPlayer", title: nil, artist: nil,
                                             album: nil, coverKey: nil, updatedAt: now))
    }

    func testAwayKeepsLastTrack() throws {
        let last = try XCTUnwrap(NowPlayingSnapshot.derive(from: .playing(Self.zone()), previous: nil, now: now - 60))
        let s = try XCTUnwrap(NowPlayingSnapshot.derive(from: .away, previous: last, now: now))
        var expected = last
        expected.status = .away
        expected.updatedAt = now
        XCTAssertEqual(s, expected)
        XCTAssertEqual(NowPlayingSnapshot.derive(from: .away, previous: nil, now: now)?.status, .away)
        XCTAssertNil(NowPlayingSnapshot.derive(from: .away, previous: nil, now: now)?.title)
    }

    func testTransientStatesDoNotWrite() throws {
        let last = try XCTUnwrap(NowPlayingSnapshot.derive(from: .playing(Self.zone()), previous: nil, now: now))
        for state: Player.State in [.searching, .awaitingPairing, .reconnecting] {
            XCTAssertNil(NowPlayingSnapshot.derive(from: state, previous: last, now: now), "\(state)")
        }
    }

    /// Stuck states must not leave "playing" for the heartbeat to keep fresh.
    func testFailuresShowAsAwayKeepingTheTrack() throws {
        let last = try XCTUnwrap(NowPlayingSnapshot.derive(from: .playing(Self.zone()), previous: nil, now: now - 60))
        for state: Player.State in [.failed("x"), .localNetworkBlocked] {
            let s = try XCTUnwrap(NowPlayingSnapshot.derive(from: state, previous: last, now: now), "\(state)")
            XCTAssertEqual(s.status, .away, "\(state)")
            XCTAssertEqual(s.title, "Nivedan")
        }
    }

    func testMissingZoneShowsAsStopped() throws {
        let last = try XCTUnwrap(NowPlayingSnapshot.derive(from: .playing(Self.zone()), previous: nil, now: now - 60))
        for state: Player.State in [.noZones, .zoneUnavailable(zoneName: "z1", available: [])] {
            let s = try XCTUnwrap(NowPlayingSnapshot.derive(from: state, previous: last, now: now), "\(state)")
            XCTAssertEqual(s, NowPlayingSnapshot(status: .stopped, zone: "HQPlayer", updatedAt: now), "\(state)")
        }
    }

    func testSeekOnlyChangeIsSameContent() throws {
        let a = try XCTUnwrap(NowPlayingSnapshot.derive(from: .playing(Self.zone(seek: 10)), previous: nil, now: now))
        let b = try XCTUnwrap(NowPlayingSnapshot.derive(from: .playing(Self.zone(seek: 200)), previous: nil, now: now + 5))
        XCTAssertTrue(a.sameContent(as: b))
    }

    func testFollowsWhicheverZoneIsSelected() throws {
        let s = try XCTUnwrap(NowPlayingSnapshot.derive(from: .playing(Self.zone(name: "Kitchen")), previous: nil, now: now))
        XCTAssertEqual(s.zone, "Kitchen")
    }
}
