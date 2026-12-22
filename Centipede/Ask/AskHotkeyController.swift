import Carbon.HIToolbox
import Foundation
import Observation

/// Registers one global shortcut. The app uses `CarbonHotkeyRegistrar`;
/// fixture builds and tests use stand-ins, so they never take a real one.
@MainActor
protocol HotkeyRegistering: AnyObject {
    /// Replaces any registered shortcut with `key`. False when macOS refuses
    /// (another app holds it).
    func register(_ key: AskHotkey, handler: @escaping @MainActor () -> Void) -> Bool
    func unregister()
}

/// Keeps the registered shortcut in step with Settings → Ask.
@MainActor
@Observable
final class AskHotkeyController {
    /// The preset macOS refused; nil when registered, or turned off.
    private(set) var failed: AskHotkey?

    @ObservationIgnored private let registrar: any HotkeyRegistering
    @ObservationIgnored var onPress: @MainActor () -> Void
    /// What is registered now (nil: nothing).
    @ObservationIgnored private var current: AskHotkey?
    @ObservationIgnored private var applied: (enabled: Bool, key: AskHotkey)?

    init(registrar: any HotkeyRegistering, onPress: @escaping @MainActor () -> Void = {}) {
        self.registrar = registrar
        self.onPress = onPress
    }

    func apply(enabled: Bool, key: AskHotkey) {
        if let applied, applied.enabled == enabled, applied.key == key { return }
        applied = (enabled, key)
        if current != nil {
            registrar.unregister()
            current = nil
        }
        guard enabled else {
            failed = nil
            return
        }
        if registrar.register(key, handler: { [weak self] in self?.onPress() }) {
            current = key
            failed = nil
        } else {
            failed = key
        }
    }
}

/// A registrar that registers nothing: fixture builds (the UI-test host that
/// also runs the unit tests, and `make ui-shots`).
@MainActor
final class NoHotkeyRegistrar: HotkeyRegistering {
    func register(_ key: AskHotkey, handler: @escaping @MainActor () -> Void) -> Bool { true }
    func unregister() {}
}

/// `RegisterEventHotKey`: no dependency and no Accessibility permission. One
/// instance for the app's life; the event handler is installed on first use.
@MainActor
final class CarbonHotkeyRegistrar: HotkeyRegistering {
    private static let signature = OSType(0x434E_5450)  // 'CNTP'

    private var hotKey: EventHotKeyRef?
    private var eventHandler: EventHandlerRef?
    private var handler: (@MainActor () -> Void)?

    func register(_ key: AskHotkey, handler: @escaping @MainActor () -> Void) -> Bool {
        unregister()
        guard installHandlerIfNeeded() else { return false }
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(key.keyCode, key.carbonModifiers,
                                         EventHotKeyID(signature: Self.signature, id: 1),
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return false }
        hotKey = ref
        self.handler = handler
        return true
    }

    func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
        handler = nil
    }

    private func installHandlerIfNeeded() -> Bool {
        if eventHandler != nil { return true }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let callback: EventHandlerUPP = { _, _, userData in
            guard let userData else { return OSStatus(eventNotHandledErr) }
            let registrar = Unmanaged<CarbonHotkeyRegistrar>.fromOpaque(userData).takeUnretainedValue()
            // Application-target Carbon events arrive on the main thread.
            MainActor.assumeIsolated { registrar.handler?() }
            return noErr
        }
        let status = InstallEventHandler(GetApplicationEventTarget(), callback, 1, &spec,
                                         Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
        return status == noErr
    }
}
