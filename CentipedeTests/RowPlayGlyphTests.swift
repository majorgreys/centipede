import XCTest
@testable import CentipedeUITestHost  // fixture host (same Centipede/ sources); see project.yml

final class RowPlayGlyphTests: XCTestCase {
    func test_notPending_noGlyph_regardlessOfHover() {
        // Hover is not an input: a hovered, clickable, non-pending row keeps its number.
        XCTAssertFalse(RowPlayGlyph.isVisible(phase: .upcoming, isPending: false))
        XCTAssertFalse(RowPlayGlyph.isVisible(phase: .played, isPending: false))
    }

    func test_pending_showsGlyph() {
        XCTAssertTrue(RowPlayGlyph.isVisible(phase: .upcoming, isPending: true))
        XCTAssertTrue(RowPlayGlyph.isVisible(phase: .played, isPending: true))
    }

    func test_currentRow_neverShowsGlyph() {
        XCTAssertFalse(RowPlayGlyph.isVisible(phase: .current, isPending: true))
    }

    // MARK: the row's chrome wiring

    private let phases: [ListRow.Phase] = [.played, .current, .upcoming]

    /// Hover never shows the play glyph: only pending does.
    func test_chrome_glyphIgnoresHover() {
        for phase in phases {
            for pending in [false, true] {
                for clickable in [false, true] {
                    let still = RowChrome(phase: phase, isPending: pending, clickable: clickable, hovered: false)
                    let hovered = RowChrome(phase: phase, isPending: pending, clickable: clickable, hovered: true)
                    XCTAssertEqual(hovered.showsPlayGlyph, still.showsPlayGlyph,
                                   "hover changed the glyph for \(phase) pending=\(pending) clickable=\(clickable)")
                    XCTAssertEqual(still.showsPlayGlyph, phase != .current && pending)
                }
            }
        }
    }

    /// Hover lights the background of a clickable, non-current row and nothing else.
    func test_chrome_hoverDrivesBackgroundOnly() {
        XCTAssertEqual(RowChrome(phase: .upcoming, isPending: false, clickable: true, hovered: true).background, .highlight)
        XCTAssertEqual(RowChrome(phase: .upcoming, isPending: false, clickable: true, hovered: false).background, .none)
        XCTAssertEqual(RowChrome(phase: .upcoming, isPending: false, clickable: false, hovered: true).background, .none,
                       "an unclickable row has no hover state")
        XCTAssertEqual(RowChrome(phase: .current, isPending: false, clickable: true, hovered: true).background, .current)
    }

    /// The pending row stays marked without hover.
    func test_chrome_pendingLightsBackground_andShowsGlyph() {
        let c = RowChrome(phase: .upcoming, isPending: true, clickable: false, hovered: false)
        XCTAssertEqual(c.background, .highlight)
        XCTAssertTrue(c.showsPlayGlyph)
    }
}
