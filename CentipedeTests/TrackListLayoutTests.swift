import XCTest
@testable import CentipedeUITestHost  // fixture host (same Centipede/ sources); see project.yml

final class TrackListLayoutTests: XCTestCase {
    func test_viewportHeight_shortListFitsItsRows() {
        XCTAssertEqual(TrackListLayout.viewportHeight(rowCount: 3, rowHeight: 28), 84)
    }

    func test_viewportHeight_longAlbumCapsAt232() {
        XCTAssertEqual(TrackListLayout.viewportHeight(rowCount: 17, rowHeight: 28), 232)
    }

    func test_viewportHeight_longQueueCapsAt232() {
        XCTAssertEqual(TrackListLayout.viewportHeight(rowCount: 6, rowHeight: 40), 232)
    }

    func test_viewportHeight_noRowsIsZero() {
        XCTAssertEqual(TrackListLayout.viewportHeight(rowCount: 0, rowHeight: 28), 0)
    }

    // MARK: Scroll anchor (row top lands at y · (232 − rowHeight))

    func test_scrollAnchor_queueLeavesTwoWholeRowsAbove() {
        let anchor = TrackListLayout.scrollAnchor(rowsAbove: 2, rowHeight: 40)
        XCTAssertEqual(anchor.y * (232 - 40), 80, accuracy: 0.001)
    }

    func test_scrollAnchor_albumShowsPartialRowsAtBothEnds() {
        let anchor = TrackListLayout.scrollAnchor(
            rowsAbove: TrackListLayout.albumRowsAboveCurrent, rowHeight: 28,
            leadingPeek: TrackListLayout.albumLeadingPeek
        )
        let currentTop = anchor.y * (232 - 28)
        XCTAssertEqual(currentTop, 74, accuracy: 0.001)
        // From the current row down: 5 whole rows, then the partial one.
        let partial = 232 - currentTop - 5 * 28
        XCTAssertEqual(partial, 18, accuracy: 0.001, "the partial row must show its title, not only its 8 pt top padding")
        // The first visible row shows the same amount.
        XCTAssertEqual(28 - TrackListLayout.albumLeadingPeek, 18)
    }

    func test_scrollAnchor_staysInUnitRange() {
        XCTAssertEqual(TrackListLayout.scrollAnchor(rowsAbove: 0, rowHeight: 28, leadingPeek: 10).y, 0)
        XCTAssertEqual(TrackListLayout.scrollAnchor(rowsAbove: 100, rowHeight: 28).y, 1)
    }

    // MARK: Scroll offset

    private func albumOffset(current index: Int, of count: Int) -> CGFloat {
        TrackListLayout.scrollOffset(
            rowIndex: index, rowCount: count, rowHeight: 28,
            viewportHeight: TrackListLayout.viewportHeight(rowCount: count, rowHeight: 28),
            anchor: TrackListLayout.scrollAnchor(rowsAbove: 3, rowHeight: 28, leadingPeek: 10)
        )
    }

    func test_scrollOffset_midAlbumPutsCurrentRowAt74() {
        // Track 7 of 17: its top is 6 · 28 = 168, shown 74 below the viewport's top.
        XCTAssertEqual(albumOffset(current: 6, of: 17), 94, accuracy: 0.001)
    }

    func test_scrollOffset_clampsAtBothEnds() {
        XCTAssertEqual(albumOffset(current: 0, of: 17), 0)
        XCTAssertEqual(albumOffset(current: 16, of: 17), 17 * 28 - 232, accuracy: 0.001)
    }

    func test_scrollOffset_shortListNeverScrolls() {
        XCTAssertEqual(albumOffset(current: 1, of: 3), 0)
    }
}
