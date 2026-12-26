import XCTest
@testable import CentipedeUITestHost

final class WidgetURLTests: XCTestCase {
    private func opens(_ s: String) -> Bool { WidgetURL.opensPopover(URL(string: s)!) }

    func testPopoverURLs() {
        XCTAssertTrue(opens("centipede://popover"))
        XCTAssertTrue(opens("CENTIPEDE://POPOVER"))
        XCTAssertTrue(opens("centipede://popover/"))
        XCTAssertEqual(WidgetURL.popover.absoluteString, "centipede://popover")
    }

    func testOtherURLs() {
        XCTAssertFalse(opens("centipede://other"))
        XCTAssertFalse(opens("https://popover"))
        XCTAssertFalse(opens("centipede:popover"))
        XCTAssertFalse(opens("centipede://popover/extra"))
    }
}
