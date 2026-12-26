import XCTest
import AppKit
import ImageIO
@testable import CentipedeUITestHost
import RoonKit

@MainActor
final class WidgetFeedTests: XCTestCase {
    private var dir: URL!
    private var reloads = 0
    private var art: [String: Data] = [:]
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("widgetfeed-\(UUID().uuidString)", isDirectory: true)
        reloads = 0
        art = [:]
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func feed(heartbeat: Duration = .seconds(300)) -> WidgetFeed {
        WidgetFeed(dir: dir, debounce: .milliseconds(20), heartbeat: heartbeat,
                   now: { [unowned self] in self.clock },
                   artwork: { [unowned self] in self.art[$0] },
                   reload: { [unowned self] in self.reloads += 1 })
    }

    private func zone(_ state: String = "playing", title: String = "Nivedan", imageKey: String? = "img1",
                      seek: Int = 10) throws -> Zone {
        let key = imageKey.map { #", "image_key": "\#($0)""# } ?? ""
        let json = """
        {"zone_id": "z1", "display_name": "HQPlayer", "state": "\(state)",
         "now_playing": {"three_line": {"line1": "\(title)", "line2": "Artist", "line3": "Album"}, "seek_position": \(seek)\(key)},
         "is_seek_allowed": true, "is_pause_allowed": true, "is_play_allowed": true,
         "is_previous_allowed": true, "is_next_allowed": true, "outputs": []}
        """
        return try RoonJSON.decoder.decode(Zone.self, from: Data(json.utf8))
    }

    private func png(side: Int) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.representation(using: .png, properties: [:])!
    }

    private func settle() async throws { try await Task.sleep(for: .milliseconds(150)) }

    private var written: NowPlayingSnapshot? { WidgetFiles.read(in: dir)?.snapshot }
    private var coverExists: Bool {
        FileManager.default.fileExists(atPath: dir.appendingPathComponent(WidgetFiles.coverName).path)
    }

    func testRapidChangesWriteOnceWithFinalTrack() async throws {
        let f = feed()
        f.stateDidChange(.playing(try zone(title: "A")))
        f.stateDidChange(.playing(try zone("paused", title: "A")))
        f.stateDidChange(.playing(try zone(title: "B", imageKey: nil)))
        try await settle()
        XCTAssertEqual(reloads, 1)
        XCTAssertEqual(written?.title, "B")
        XCTAssertEqual(written?.status, .playing)
    }

    func testSeekOnlyChangeDoesNotWrite() async throws {
        let f = feed()
        f.stateDidChange(.playing(try zone(seek: 10)))
        try await settle()
        f.stateDidChange(.playing(try zone(seek: 20)))
        try await settle()
        XCTAssertEqual(reloads, 1)
    }

    func testFastSeekTicksDoNotPostponeTheWrite() async throws {
        let f = feed()
        for i in 0..<15 {
            f.stateDidChange(.playing(try zone(seek: i)))
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(reloads, 1)
    }

    func testCoverWrittenAndDownscaled() async throws {
        art["img1"] = png(side: 1024)
        let f = feed()
        f.stateDidChange(.playing(try zone()))
        try await settle()
        let cover = try XCTUnwrap(WidgetFiles.read(in: dir)?.cover)
        let src = try XCTUnwrap(CGImageSourceCreateWithData(cover as CFData, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])
        XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, 512)
        XCTAssertEqual(CGImageSourceGetType(src) as String?, "public.jpeg")
        XCTAssertEqual(written?.coverKey, "img1")
    }

    func testLateArtworkWritesCoverThenReloads() async throws {
        let f = feed()
        f.stateDidChange(.playing(try zone()))
        try await settle()
        XCTAssertNil(written?.coverKey)
        XCTAssertEqual(reloads, 1)
        art["img1"] = png(side: 64)
        f.artworkDidArrive(key: "img1")
        XCTAssertEqual(reloads, 2)
        XCTAssertEqual(written?.coverKey, "img1")
        XCTAssertTrue(coverExists)
    }

    func testArtworkForAnotherTrackIsIgnored() async throws {
        let f = feed()
        f.stateDidChange(.playing(try zone()))
        try await settle()
        art["other"] = png(side: 64)
        f.artworkDidArrive(key: "other")
        XCTAssertEqual(reloads, 1)
        XCTAssertFalse(coverExists)
    }

    func testTrackWithoutImageRemovesCover() async throws {
        art["img1"] = png(side: 64)
        let f = feed()
        f.stateDidChange(.playing(try zone(title: "A")))
        try await settle()
        XCTAssertTrue(coverExists)
        f.stateDidChange(.playing(try zone(title: "B", imageKey: nil)))
        try await settle()
        XCTAssertFalse(coverExists)
        XCTAssertNil(written?.coverKey)
    }

    func testHeartbeatRefreshesUpdatedAtWithoutReload() async throws {
        let f = feed(heartbeat: .milliseconds(50))
        f.start()
        f.stateDidChange(.playing(try zone()))
        try await settle()
        let first = try XCTUnwrap(written?.updatedAt)
        clock += 300
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(written?.updatedAt, first + 300)
        XCTAssertEqual(reloads, 1)
    }

    func testTerminateWritesNotRunning() async throws {
        let f = feed()
        f.stateDidChange(.playing(try zone()))
        try await settle()
        f.appWillTerminate()
        XCTAssertEqual(written?.status, .notRunning)
        XCTAssertEqual(written?.title, "Nivedan")
        XCTAssertEqual(reloads, 2)
    }

    func testTerminateFlushesAPendingChange() async throws {
        let f = feed()
        f.stateDidChange(.playing(try zone(title: "A")))
        try await settle()
        f.stateDidChange(.playing(try zone(title: "B")))
        f.appWillTerminate()
        XCTAssertEqual(written?.title, "B")
        XCTAssertEqual(written?.status, .notRunning)
    }

    func testWakeWritesAndReloads() async throws {
        let f = feed()
        f.stateDidChange(.playing(try zone()))
        try await settle()
        clock += 3600
        f.systemDidWake()
        XCTAssertEqual(written?.updatedAt, clock)
        XCTAssertEqual(reloads, 2)
    }

    func testNothingWrittenBeforeFirstState() async throws {
        let f = feed(heartbeat: .milliseconds(20))
        f.start()
        f.systemDidWake()
        try await settle()
        XCTAssertNil(written)
        XCTAssertEqual(reloads, 0)
    }

    func testPlayerHooksFire() throws {
        let player = Player()
        var states = 0
        var covers: [ImageKey] = []
        player.onStateChange = { _ in states += 1 }
        player.onLargeArtwork = { covers.append($0) }
        player.apply([try zone()], selectedZone: nil)
        XCTAssertEqual(states, 1)
        player.setArtwork(Data([1]), for: ImageKey(rawValue: "a"), scale: .large)
        player.setArtwork(Data([1]), for: ImageKey(rawValue: "b"), scale: .small)
        XCTAssertEqual(covers, [ImageKey(rawValue: "a")])
    }
}
