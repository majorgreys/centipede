import XCTest
import AppKit
@testable import CentipedeUITestHost  // fixture host (same Centipede/ sources); see project.yml
import RoonKit

/// The experimental menu bar title: which text a zone gives, and fitting it
/// to the status item's width.
@MainActor
final class MenuBarTitleTests: XCTestCase {
    private let font = NSFont.menuBarFont(ofSize: 0)

    private func width(_ s: String) -> CGFloat {
        (s as NSString).size(withAttributes: [.font: font]).width
    }

    private func zone(nowPlaying: String?) throws -> Zone {
        let np = nowPlaying.map { #", "now_playing": \#($0)"# } ?? ""
        let json = """
        {"zone_id": "office", "display_name": "Office", "state": "playing"\(np),
         "is_seek_allowed": true, "is_pause_allowed": true, "is_play_allowed": true,
         "is_previous_allowed": true, "is_next_allowed": true, "outputs": []}
        """
        return try RoonJSON.decoder.decode(Zone.self, from: Data(json.utf8))
    }

    private func twoLine(_ title: String, _ artist: String?) throws -> Zone {
        let line2 = artist.map { #", "line2": "\#($0)""# } ?? ""
        return try zone(nowPlaying: #"{"two_line": {"line1": "\#(title)"\#(line2)}}"#)
    }

    // MARK: Text from a zone

    func test_init_twoLine_titleAndArtist() throws {
        let t = try XCTUnwrap(MenuBarTitle(zone: twoLine("Roygbiv", "Boards of Canada"),
                                           content: .titleAndArtist, width: .fit))
        XCTAssertEqual(t.primary, "Roygbiv")
        XCTAssertEqual(t.secondary, "Boards of Canada")
        XCTAssertEqual(t.fullText, "Roygbiv — Boards of Canada")
        XCTAssertFalse(t.fixedWidth)
    }

    func test_init_contentTitle() throws {
        let t = try XCTUnwrap(MenuBarTitle(zone: twoLine("Roygbiv", "Boards of Canada"),
                                           content: .title, width: .fixed))
        XCTAssertEqual(t.fullText, "Roygbiv")
        XCTAssertNil(t.secondary)
        XCTAssertTrue(t.fixedWidth)
    }

    func test_init_contentArtist() throws {
        let t = try XCTUnwrap(MenuBarTitle(zone: twoLine("Roygbiv", "Boards of Canada"),
                                           content: .artist, width: .fit))
        XCTAssertEqual(t.primary, "Boards of Canada")
        XCTAssertNil(t.secondary)
    }

    func test_init_noArtist_showsTitleAlone() throws {
        for artist in [nil, "", "  "] as [String?] {
            let z = try twoLine("Roygbiv", artist)
            XCTAssertEqual(MenuBarTitle(zone: z, content: .titleAndArtist, width: .fit)?.fullText, "Roygbiv")
            XCTAssertEqual(MenuBarTitle(zone: z, content: .artist, width: .fit)?.fullText, "Roygbiv",
                           "artist mode falls back to the title")
        }
    }

    func test_init_threeLineAndOneLineFallbacks() throws {
        let three = try zone(nowPlaying: #"{"three_line": {"line1": "Xtal", "line2": "AFX", "line3": "SAW"}}"#)
        XCTAssertEqual(MenuBarTitle(zone: three, content: .titleAndArtist, width: .fit)?.fullText, "Xtal — AFX")
        let one = try zone(nowPlaying: #"{"one_line": {"line1": "Xtal - AFX"}}"#)
        XCTAssertEqual(MenuBarTitle(zone: one, content: .titleAndArtist, width: .fit)?.fullText, "Xtal - AFX")
    }

    func test_init_nilWithoutNowPlaying() throws {
        XCTAssertNil(MenuBarTitle(zone: try zone(nowPlaying: nil), content: .titleAndArtist, width: .fit))
    }

    // MARK: Fitting

    func test_fitted_shortTextUnchanged() throws {
        let t = try XCTUnwrap(MenuBarTitle(zone: twoLine("Xtal", "AFX"), content: .titleAndArtist, width: .fit))
        XCTAssertEqual(t.fitted(font: font), "Xtal — AFX")
    }

    func test_fitted_longTitleAndArtist_bothShowAndFit() throws {
        let title = String(repeating: "Long title words ", count: 5)
        let artist = String(repeating: "Artist name ", count: 5)
        let t = try XCTUnwrap(MenuBarTitle(zone: twoLine(title, artist), content: .titleAndArtist, width: .fit))
        let shown = t.fitted(font: font)
        XCTAssertLessThanOrEqual(width(shown), MenuBarTitle.fitTextLimit)
        let parts = shown.components(separatedBy: MenuBarTitle.separator)
        XCTAssertEqual(parts.count, 2, "both title and artist show: \(shown)")
        XCTAssertTrue(parts[0].hasSuffix("…"))
        XCTAssertTrue(parts[1].hasSuffix("…"))
        XCTAssertTrue(parts[1].hasPrefix("Art"))
    }

    func test_fitted_longTitle_shortArtist_keepsArtistWhole() throws {
        let title = String(repeating: "Long title words ", count: 5)
        let t = try XCTUnwrap(MenuBarTitle(zone: twoLine(title, "AFX"), content: .titleAndArtist, width: .fit))
        let shown = t.fitted(font: font)
        XCTAssertLessThanOrEqual(width(shown), MenuBarTitle.fitTextLimit)
        XCTAssertTrue(shown.hasSuffix("… — AFX"), shown)
    }

    /// Forum report on 0.2.0: "Fit the text" cut as short as "Fixed". A
    /// title and artist wider than the fixed slot shows whole with Fit and
    /// is cut only with Fixed.
    func test_fitted_fitShowsWhatFixedCuts() throws {
        let zone = try twoLine("Everything In Its Right Place", "Radiohead")
        let fit = try XCTUnwrap(MenuBarTitle(zone: zone, content: .titleAndArtist, width: .fit))
        let fixed = try XCTUnwrap(MenuBarTitle(zone: zone, content: .titleAndArtist, width: .fixed))
        XCTAssertGreaterThan(width(fit.fullText), MenuBarTitle.fixedTextWidth, "the case needs a long title")
        XCTAssertEqual(fit.fitted(font: font), "Everything In Its Right Place — Radiohead")
        XCTAssertEqual(fit.displayText(font: font), "Everything In Its Right Place — Radiohead")
        let cut = fixed.fitted(font: font)
        XCTAssertLessThanOrEqual(width(cut), MenuBarTitle.fixedTextWidth)
        XCTAssertNotEqual(cut, fixed.fullText)
        XCTAssertTrue(cut.hasPrefix("Everythin"), cut)
    }

    func test_textWidth_perWidthSetting() throws {
        let zone = try twoLine("Xtal", "AFX")
        XCTAssertEqual(MenuBarTitle(zone: zone, content: .title, width: .fit)?.textWidth, MenuBarTitle.fitTextLimit)
        XCTAssertEqual(MenuBarTitle(zone: zone, content: .title, width: .fixed)?.textWidth, MenuBarTitle.fixedTextWidth)
        XCTAssertGreaterThan(MenuBarTitle.fitTextLimit, MenuBarTitle.fixedTextWidth)
    }

    func test_truncate_keepsGraphemesWhole() {
        let family = "👩‍👩‍👧"
        let shown = MenuBarTitle.truncate(String(repeating: family, count: 40), font: font, width: 60)
        XCTAssertLessThanOrEqual(width(shown), 60)
        XCTAssertTrue(shown.hasSuffix("…"))
        XCTAssertTrue(shown.dropLast().allSatisfy { String($0) == family })
    }

    func test_truncate_fittingTextUnchanged() {
        XCTAssertEqual(MenuBarTitle.truncate("Xtal", font: font, width: 140), "Xtal")
    }

    // MARK: Display text

    /// Fixed width: the text is padded to the cap, so the status item's
    /// content always fills its slot and the glyph stays put (AppKit centres
    /// the content of a fixed-length item).
    func test_displayText_fixedPadsToCap() throws {
        let t = try XCTUnwrap(MenuBarTitle(zone: twoLine("Xtal", "AFX"), content: .titleAndArtist, width: .fixed))
        let shown = t.displayText(font: font)
        XCTAssertTrue(shown.hasPrefix("Xtal — AFX"))
        XCTAssertLessThanOrEqual(width(shown), MenuBarTitle.fixedTextWidth)
        XCTAssertGreaterThan(width(shown), MenuBarTitle.fixedTextWidth - width("\u{2007}") - 0.5)
    }

    func test_displayText_fitIsNotPadded() throws {
        let t = try XCTUnwrap(MenuBarTitle(zone: twoLine("Xtal", "AFX"), content: .titleAndArtist, width: .fit))
        XCTAssertEqual(t.displayText(font: font), "Xtal — AFX")
    }
}
