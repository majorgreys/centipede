import XCTest
@testable import CentipedeUITestHost
import CentipedeCore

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
