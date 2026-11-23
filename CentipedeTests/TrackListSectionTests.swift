import XCTest
import SwiftUI
import ViewInspector
@testable import CentipedeUITestHost  // fixture host (same Centipede/ sources); see project.yml
import RoonKit

/// Content checks for the list section (ViewInspector) and its header text.
@MainActor
final class TrackListSectionTests: XCTestCase {

    // MARK: - Builders

    private func zone(itemsRemaining: Int? = nil, timeRemaining: Int? = nil) -> Zone {
        Zone(
            id: ZoneID(rawValue: "office"), displayName: "Office", state: .playing, nowPlaying: nil,
            isSeekAllowed: true, isPauseAllowed: true, isPlayAllowed: true,
            isPreviousAllowed: true, isNextAllowed: true, outputs: [],
            queueItemsRemaining: itemsRemaining, queueTimeRemaining: timeRemaining
        )
    }

    /// 5 tracks, current = 3; every non-current row is jumpable.
    private let album: PlaybackList = {
        let rows = (1...5).map { n -> ListRow in
            let phase: ListRow.Phase = n < 3 ? .played : (n == 3 ? .current : .upcoming)
            return ListRow(id: "album-\(n - 1)", number: n, title: "Track \(n)", subtitle: nil,
                           lengthSec: 180 + n, imageKey: nil, phase: phase,
                           jump: phase == .current ? nil : .queueItem(n))
        }
        return .album(rows: rows, current: 3, total: 5)
    }()

    private func section(
        _ list: PlaybackList, showLengths: Bool = true, detail: String = "3 of 5 · 9 min left",
        pendingRowID: String? = nil, jumpFailed: Bool = false, interactive: Bool = true,
        awaitingData: Bool = false, onJump: @escaping (ListRow) -> Void = { _ in }
    ) -> TrackListSection {
        TrackListSection(
            list: list, isPlaying: true, showLengths: showLengths, detail: detail,
            pendingRowID: pendingRowID, jumpFailed: jumpFailed, interactive: interactive,
            awaitingData: awaitingData, thumbnail: { _ in nil }, onJump: onJump
        )
    }

    // MARK: - Header detail text

    func test_detail_album() {
        XCTAssertEqual(TrackListSection.detail(for: album, zone: zone(itemsRemaining: 3, timeRemaining: 38 * 60)),
                       "3 of 5 · 38 min left")
    }

    func test_detail_albumWithoutTimeOmitsIt() {
        XCTAssertEqual(TrackListSection.detail(for: album, zone: zone()), "3 of 5")
    }

    func test_detail_queue() {
        XCTAssertEqual(TrackListSection.detail(for: .queue(rows: []), zone: zone(itemsRemaining: 4, timeRemaining: 22 * 60 + 10)),
                       "4 left · 22 min")
    }

    func test_detail_queueOmitsMissingParts() {
        XCTAssertEqual(TrackListSection.detail(for: .queue(rows: []), zone: zone(itemsRemaining: 4)), "4 left")
        XCTAssertEqual(TrackListSection.detail(for: .queue(rows: []), zone: zone(timeRemaining: 600)), "10 min")
        XCTAssertEqual(TrackListSection.detail(for: .queue(rows: []), zone: zone()), "")
    }

    func test_formatMinutes() {
        XCTAssertNil(TrackListSection.formatMinutes(0))
        XCTAssertEqual(TrackListSection.formatMinutes(20), "1 min")
        XCTAssertEqual(TrackListSection.formatMinutes(59 * 60), "59 min")
        XCTAssertEqual(TrackListSection.formatMinutes(72 * 60), "1 h 12 min")
        XCTAssertEqual(TrackListSection.formatMinutes(120 * 60), "2 h")
    }

    func test_header_showsTitleAndDetail() throws {
        let view = try section(album).inspect()
        XCTAssertEqual(try view.find(viewWithAccessibilityIdentifier: "trackList.title").text().string(), "Tracks")
        XCTAssertEqual(try view.find(viewWithAccessibilityIdentifier: "trackList.detail").text().string(),
                       "3 of 5 · 9 min left")
        XCTAssertEqual(try section(.queue(rows: [])).inspect()
            .find(viewWithAccessibilityIdentifier: "trackList.title").text().string(), "Queue")
    }

    func test_header_jumpFailedReplacesDetail() throws {
        let view = try section(album, jumpFailed: true).inspect()
        XCTAssertEqual(try view.find(viewWithAccessibilityIdentifier: "trackList.detail").text().string(),
                       "Couldn't jump")
    }

    // MARK: - Clickability

    func test_interactive_jumpableRowsAreButtons() throws {
        // 4 of 5 rows have a jump target; the current row is never a button.
        XCTAssertEqual(try section(album).inspect().findAll(ViewType.Button.self).count, 4)
    }

    func test_notInteractive_noClickableRows() throws {
        let view = try section(album, interactive: false).inspect()
        XCTAssertTrue(view.findAll(ViewType.Button.self).isEmpty)
        // Rows are still shown.
        XCTAssertNoThrow(try view.find(text: "Track 1"))
    }

    func test_click_callsOnJumpOnce() throws {
        var jumped: [String] = []
        let view = try section(album, onJump: { jumped.append($0.id) }).inspect()
        try view.find(viewWithAccessibilityIdentifier: "trackList.row.album-4").find(ViewType.Button.self).tap()
        XCTAssertEqual(jumped, ["album-4"])
    }

    func test_click_ignoredWhileAnyRowPending() throws {
        var jumped: [String] = []
        let view = try section(album, pendingRowID: "album-0", onJump: { jumped.append($0.id) }).inspect()
        try view.find(viewWithAccessibilityIdentifier: "trackList.row.album-4").find(ViewType.Button.self).tap()
        XCTAssertEqual(jumped, [])
    }

    // MARK: - Lengths, empty

    private func durations(_ view: TrackListSection) throws -> Int {
        try view.inspect().findAll(where: { (try? $0.accessibilityIdentifier()) == "trackList.duration" }).count
    }

    func test_showLengthsOff_hidesDurations() throws {
        XCTAssertEqual(try durations(section(album)), 5)
        XCTAssertEqual(try durations(section(album, showLengths: false)), 0)
    }

    func test_none_rendersNoSection() throws {
        XCTAssertThrowsError(try section(.none).inspect().find(viewWithAccessibilityIdentifier: "trackList.title"))
        XCTAssertThrowsError(try section(.none).inspect().find(viewWithAccessibilityIdentifier: "trackList.loading"))
    }
}
