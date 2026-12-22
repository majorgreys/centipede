import XCTest
import Carbon.HIToolbox
@testable import CentipedeUITestHost  // fixture host (same Centipede/ sources); see project.yml

/// Records what the controller asks of the registrar; never touches Carbon.
@MainActor
private final class FakeRegistrar: HotkeyRegistering {
    var registered: [AskHotkey] = []
    var unregisters = 0
    var succeeds = true
    var handler: (@MainActor () -> Void)?

    func register(_ key: AskHotkey, handler: @escaping @MainActor () -> Void) -> Bool {
        registered.append(key)
        self.handler = handler
        return succeeds
    }

    func unregister() { unregisters += 1; handler = nil }
}

/// Never constructs `CarbonHotkeyRegistrar`: these tests must not register a
/// real global shortcut.
@MainActor
final class AskHotkeyTests: XCTestCase {
    private var fake: FakeRegistrar!
    private var presses = 0
    private var controller: AskHotkeyController!

    override func setUp() async throws {
        fake = FakeRegistrar()
        presses = 0
        controller = AskHotkeyController(registrar: fake, onPress: { [unowned self] in presses += 1 })
    }

    func test_presetsMapToCarbonKeys() {
        let all = UInt32(controlKey | optionKey | cmdKey)
        XCTAssertEqual(AskHotkey.allCases.count, 3)
        XCTAssertEqual(AskHotkey.controlOptionCommandSpace.keyCode, 49)
        XCTAssertEqual(AskHotkey.controlOptionCommandK.keyCode, 40)
        XCTAssertEqual(AskHotkey.controlOptionCommandA.keyCode, 0)
        for key in AskHotkey.allCases { XCTAssertEqual(key.carbonModifiers, all, key.rawValue) }
        XCTAssertEqual(AskHotkey.allCases.map(\.label), ["⌃⌥⌘Space", "⌃⌥⌘K", "⌃⌥⌘A"])
    }

    func test_applyEnabledRegisters() {
        controller.apply(enabled: true, key: .controlOptionCommandSpace)
        XCTAssertEqual(fake.registered, [.controlOptionCommandSpace])
        XCTAssertNil(controller.failed)
    }

    func test_applyDisabledUnregisters() {
        controller.apply(enabled: true, key: .controlOptionCommandSpace)
        controller.apply(enabled: false, key: .controlOptionCommandSpace)
        XCTAssertEqual(fake.unregisters, 1)
        XCTAssertNil(fake.handler)
    }

    func test_changingPresetReregisters() {
        controller.apply(enabled: true, key: .controlOptionCommandSpace)
        controller.apply(enabled: true, key: .controlOptionCommandK)
        XCTAssertEqual(fake.unregisters, 1)
        XCTAssertEqual(fake.registered, [.controlOptionCommandSpace, .controlOptionCommandK])
    }

    func test_sameSettingsDoNothing() {
        controller.apply(enabled: true, key: .controlOptionCommandSpace)
        controller.apply(enabled: true, key: .controlOptionCommandSpace)
        XCTAssertEqual(fake.registered, [.controlOptionCommandSpace])
        XCTAssertEqual(fake.unregisters, 0)
    }

    func test_pressCallsOnPress() {
        controller.apply(enabled: true, key: .controlOptionCommandSpace)
        fake.handler?()
        XCTAssertEqual(presses, 1)
    }

    func test_registrationFailureIsReportedAndRetried() {
        fake.succeeds = false
        controller.apply(enabled: true, key: .controlOptionCommandSpace)
        XCTAssertEqual(controller.failed, .controlOptionCommandSpace)
        fake.succeeds = true
        controller.apply(enabled: true, key: .controlOptionCommandK)
        XCTAssertNil(controller.failed)
        fake.succeeds = false
        controller.apply(enabled: true, key: .controlOptionCommandSpace)
        controller.apply(enabled: false, key: .controlOptionCommandSpace)
        XCTAssertNil(controller.failed)
    }
}
