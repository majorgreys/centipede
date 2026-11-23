import XCTest

/// Screenshots the real MenuBarExtra(.window) popover of the fixture-mode
/// app (`CentipedeUITestHost`, bundle id io.github.majorgreys.Centipede.uitest) for each
/// fixture state, in light and dark. Run via `make ui-shots`, which exports
/// the attachments to build/ui-shots/<state>-<light|dark>.png plus
/// build/ui-shots/metrics.json (popover window size in points).
///
/// Attachment naming contract (scripts/export-ui-shots.swift relies on it):
///   "<shot>"           PNG: the popover screenshot
///   "metrics-<shot>"   JSON: {"name": "<shot>", "width": .., "height": ..}
///
/// Each shot first checks a state-specific marker inside the popover, so a
/// wrong or unknown fixture fails the test instead of producing a green run
/// with mislabelled PNGs (unknown -CentipedeFixture values crash the host).
///
/// To add a state: add the case to `Centipede/Fixtures/Fixtures.swift` and a
/// one-line test here with its marker. Every test method shoots light + dark
/// (the Makefile expects 2 PNGs per `func test_`).
final class PopoverScreenshotTests: XCTestCase {
    enum Appearance: String, CaseIterable { case light, dark }

    override func setUp() {
        continueAfterFailure = true
    }

    /// Something that must be visible in the popover for a given state.
    enum Marker {
        /// A StaticText whose value contains this string.
        case text(String)
        /// The element with this accessibility identifier has this label.
        case label(id: String, equals: String)
        /// An element with this accessibility identifier exists.
        case element(id: String)
        /// No element with this accessibility identifier exists. Checked
        /// after the markers before it, so list a waiting marker first.
        case noElement(id: String)
        /// A button with this accessibility identifier exists (a clickable list row).
        case button(id: String)
        /// No button with this identifier exists (row shown but not clickable).
        /// Like `noElement`, list a waiting marker first.
        case noButton(id: String)
        /// No StaticText contains this string. List a waiting marker first.
        case noText(String)
    }

    func test_nowPlaying() {
        shootBoth("nowPlaying", [.text("Roygbiv"), .label(id: "transport.playPause", equals: "Pause"), .element(id: "volume.slider")])
    }
    func test_paused() { shootBoth("paused", [.text("Roygbiv"), .label(id: "transport.playPause", equals: "Play")]) }
    func test_longTitle() { shootBoth("longTitle", [.text("Concerto for Two Violins")]) }
    func test_idle() { shootBoth("idle", [.text("Nothing playing"), .element(id: "volume.slider")]) }
    func test_noVolume() {
        shootBoth("noVolume", [.text("Roygbiv"), .label(id: "transport.playPause", equals: "Pause"), .noElement(id: "volume.slider")])
    }
    func test_idleNoVolume() { shootBoth("idleNoVolume", [.text("Nothing playing"), .noElement(id: "volume.slider")]) }
    func test_reconnecting() { shootBoth("reconnecting", [.text("Reconnecting"), .text("Roygbiv")]) }
    func test_zoneUnavailable() { shootBoth("zoneUnavailable", [.text("Living Room")]) }
    func test_searching() { shootBoth("searching", [.text("Looking for Roon Core")]) }
    func test_awaitingPairing() { shootBoth("awaitingPairing", [.text("Waiting for pairing")]) }
    func test_away() { shootBoth("away", [.text("Roon Core not reachable"), .noText("Roygbiv")]) }

    // MARK: List section

    func test_albumMidAlbum() {
        shootBoth("albumMidAlbum", [
            .text("Track 7 of 17"), .text("7 of 17 · 38 min left"), .text("Tracks"),
            .text("5:07"), .button(id: "trackList.row.album-9"), .noButton(id: "trackList.row.album-6"),
        ])
    }
    func test_albumShort() {
        shootBoth("albumShort", [.text("Track 2 of 3"), .text("2 of 3 · 7 min left"), .text("Tracks")])
    }
    func test_queueMidQueue() {
        shootBoth("queueMidQueue", [
            .text("Queue"), .text("4 left · 22 min"), .text("Teardrop"),
            .button(id: "trackList.row.q-205"), .noText("Track 3 of"),
        ])
    }
    func test_albumLengthsOff() {
        shootBoth("albumLengthsOff", [.text("7 of 17 · 38 min left"), .text("Turquoise Hexagon Sun"), .noText("5:07")])
    }
    func test_albumPendingRow() {
        shootBoth("albumPendingRow", [.text("7 of 17 · 38 min left"), .button(id: "trackList.row.album-9")])
    }
    func test_albumJumpFailed() { shootBoth("albumJumpFailed", [.text("Couldn't jump"), .text("Tracks")]) }
    func test_albumReconnecting() {
        shootBoth("albumReconnecting", [
            .text("Reconnecting"), .text("7 of 17 · 38 min left"), .element(id: "trackList.row.album-9"),
            .noButton(id: "trackList.row.album-9"),
        ])
    }
    func test_queueNotLive() {
        shootBoth("queueNotLive", [
            .text("4 left · 22 min"), .element(id: "trackList.row.q-205"), .noButton(id: "trackList.row.q-205"),
        ])
    }
    func test_listLoading() {
        shootBoth("listLoading", [.text("Roygbiv"), .element(id: "trackList.placeholder")])
    }

    /// Real pointer hover over an album row: hover background, track number stays, no glyph.
    func test_albumMidAlbum_hoverRow() {
        for appearance in Appearance.allCases {
            shoot("albumMidAlbum", appearance: appearance, markers: [.text("Tracks")], suffix: "hoverRow") { app in
                hover("trackList.row.album-9", in: app)
            }
        }
    }

    /// Real pointer hover over a queue row: hover background, thumbnail unobscured, no glyph.
    func test_queueMidQueue_hoverRow() {
        for appearance in Appearance.allCases {
            shoot("queueMidQueue", appearance: appearance, markers: [.text("Queue")], suffix: "hoverRow") { app in
                hover("trackList.row.q-205", in: app)
            }
        }
    }

    /// Exercises `hover(_:in:)`: real pointer hover over the play/pause button.
    func test_nowPlaying_hoverPlayPause() {
        for appearance in Appearance.allCases {
            shoot("nowPlaying", appearance: appearance, markers: [.text("Roygbiv")], suffix: "hoverPlayPause") { app in
                hover("transport.playPause", in: app)
            }
        }
    }

    // MARK: - Helpers

    private func shootBoth(_ state: String, _ markers: [Marker]) {
        for appearance in Appearance.allCases {
            shoot(state, appearance: appearance, markers: markers)
        }
    }

    /// Launches the fixture app in `state`/`appearance`, opens the popover by
    /// clicking the app's status item, runs `prepare` (e.g. hover), then
    /// attaches the popover screenshot + its size.
    private func shoot(
        _ state: String,
        appearance: Appearance,
        markers: [Marker],
        suffix: String? = nil,
        prepare: (XCUIApplication) -> Void = { _ in }
    ) {
        let name = [state, suffix, appearance.rawValue].compactMap { $0 }.joined(separator: "-")
        XCTContext.runActivity(named: name) { _ in
            let app = XCUIApplication()
            app.launchArguments = [
                "-CentipedeFixture", state,
                "-CentipedeAppearance", appearance.rawValue,
                "-ApplePersistenceIgnoreState", "YES",
            ]
            app.launch()
            defer { app.terminate() }

            guard let popover = openPopover(app) else {
                XCTFail("\(name): popover window did not appear")
                return
            }
            let missing = markers.filter { !found($0, in: popover) }
            guard missing.isEmpty else {
                XCTFail("\(name): popover lacks expected content \(missing) — wrong fixture state?")
                let shot = XCTAttachment(screenshot: popover.screenshot())
                shot.name = "MISMATCH-\(name)"   // no metrics entry: never exported as a shot
                shot.lifetime = .keepAlways
                add(shot)
                attachHierarchy(app)
                return
            }
            prepare(app)
            settle()

            let shot = XCTAttachment(screenshot: popover.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)

            let size = popover.frame.size
            let metrics: [String: Any] = ["name": name, "width": size.width, "height": size.height]
            if let data = try? JSONSerialization.data(withJSONObject: metrics, options: [.sortedKeys]) {
                let att = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
                att.name = "metrics-\(name)"
                att.lifetime = .keepAlways
                add(att)
            }
        }
    }

    /// Clicks the fixture app's own status item (found by its accessibility
    /// label, distinct from the real Centipede's) and returns the popover.
    /// On macOS 27 the MenuBarExtra(.window) popover is exposed to
    /// accessibility as a Dialog, not a Window.
    private func openPopover(_ app: XCUIApplication) -> XCUIElement? {
        // With "Automatically hide and show the menu bar" on, status items
        // aren't in the accessibility tree while the bar is hidden (e.g.
        // after a hover test left the pointer on the popover). Park the
        // pointer at the top screen edge, right of the notch, to reveal it.
        // Two attempts: right after a hover test the bar has sometimes not
        // come back by the time the first wait ends.
        let item = app.statusItems["Centipede UITest"]
        for attempt in 1...2 where !item.exists {
            let menuBar = app.menuBars.firstMatch
            if menuBar.waitForExistence(timeout: 5) {
                menuBar.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.02)).hover()
            }
            if item.waitForExistence(timeout: 10) { break }
            if attempt == 2 {
                XCTFail("status item 'Centipede UITest' not found")
                attachHierarchy(app)
                return nil
            }
        }
        item.click()
        let popover = app.dialogs.firstMatch
        if popover.waitForExistence(timeout: 5) { return popover }
        attachHierarchy(app)
        return nil
    }

    private func found(_ marker: Marker, in popover: XCUIElement) -> Bool {
        switch marker {
        case .text(let s):
            return popover.staticTexts.matching(NSPredicate(format: "value CONTAINS %@", s))
                .firstMatch.waitForExistence(timeout: 3)
        case .label(let id, let label):
            let element = popover.descendants(matching: .any)[id].firstMatch
            return element.waitForExistence(timeout: 3) && element.label == label
        case .element(let id):
            return popover.descendants(matching: .any)[id].firstMatch.waitForExistence(timeout: 3)
        case .noElement(let id):
            return !popover.descendants(matching: .any)[id].firstMatch.exists
        case .button(let id):
            return popover.buttons[id].firstMatch.waitForExistence(timeout: 3)
        case .noButton(let id):
            return !popover.buttons[id].firstMatch.exists
        case .noText(let s):
            return !popover.staticTexts.matching(NSPredicate(format: "value CONTAINS %@", s)).firstMatch.exists
        }
    }

    private func attachHierarchy(_ app: XCUIApplication) {
        let att = XCTAttachment(string: app.debugDescription)
        att.name = "debug-hierarchy"
        att.lifetime = .keepAlways
        add(att)
    }

    /// Real pointer hover over the element with accessibility identifier
    /// `identifier` (set via `.accessibilityIdentifier` in the SwiftUI view).
    func hover(_ identifier: String, in app: XCUIApplication) {
        let element = app.descendants(matching: .any)[identifier].firstMatch
        guard element.waitForExistence(timeout: 5) else {
            XCTFail("hover target \(identifier) not found")
            return
        }
        element.hover()
    }

    /// Lets material blur, artwork decode and hover transitions finish.
    private func settle(_ seconds: TimeInterval = 0.6) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }
}
