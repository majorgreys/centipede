import XCTest
import SwiftUI
import ViewInspector
@testable import CentipedeUITestHost  // fixture host (same Centipede/ sources); see project.yml
import CentipedeAsk

private struct SignInCall: Equatable {
    var subject: String?
    var forceConsent: Bool
}

private actor FakeService: ChatGPTAccountService {
    var current: ChatGPTStatus = .signedOut
    var list: [ChatGPTModel] = [ChatGPTModel(slug: "gpt-a", displayName: "GPT A"), ChatGPTModel(slug: "gpt-b", displayName: "GPT B")]
    var signInError: Error?
    var signOutResult = SignOutResult.revoked
    var holdStatus = false
    var holdSignIn = false
    var listError: Error?
    /// The saved account record; like the real one it survives sign-out.
    var saved: String?
    var holdSignOut = false
    private var statusWaiters: [CheckedContinuation<Void, Never>] = []
    private var signInWaiter: CheckedContinuation<Void, Never>?
    private var signOutWaiter: CheckedContinuation<Void, Never>?
    private(set) var signIns: [SignInCall] = []
    private(set) var models: [String] = []
    private(set) var statusCalls = 0
    private(set) var signOutCalls = 0
    private(set) var log: [String] = []

    func set(status: ChatGPTStatus) { current = status }
    func set(signInError: Error?) { self.signInError = signInError }
    func set(signOutResult: SignOutResult) { self.signOutResult = signOutResult }

    func set(holdStatus: Bool) { self.holdStatus = holdStatus }
    func set(holdSignIn: Bool) { self.holdSignIn = holdSignIn }
    func set(listError: Error?) { self.listError = listError }
    func set(models: [ChatGPTModel]) { list = models }
    func set(saved: String?) { self.saved = saved }
    func set(holdSignOut: Bool) { self.holdSignOut = holdSignOut }
    func releaseSignOut() { signOutWaiter?.resume(); signOutWaiter = nil }
    var callCount: Int { statusCalls + signIns.count + signOutCalls + models.count }
    func releaseStatus() { holdStatus = false; statusWaiters.forEach { $0.resume() }; statusWaiters = [] }

    func status() async -> ChatGPTStatus {
        statusCalls += 1
        log.append("status")
        if holdStatus { await withCheckedContinuation { statusWaiters.append($0) } }
        return current
    }
    func savedSubject() -> String? { saved }
    func signIn(subject: String?, forceConsent: Bool) async throws {
        signIns.append(SignInCall(subject: subject, forceConsent: forceConsent))
        log.append("signIn(subject: \(subject ?? "nil"), forceConsent: \(forceConsent))")
        if holdSignIn {
            await withCheckedContinuation { signInWaiter = $0 }
            throw ChatGPTError.cancelled
        }
        if let signInError { throw signInError }
        current = .signedIn(email: "a@example.com", plan: nil, planUsageEnabled: true, model: nil)
        saved = "user-1"
    }
    func cancelSignIn() { signInWaiter?.resume(); signInWaiter = nil }
    func signOut() async -> SignOutResult {
        signOutCalls += 1
        log.append("signOut")
        if holdSignOut { await withCheckedContinuation { signOutWaiter = $0 } }
        current = .signedOut
        return signOutResult
    }
    func setModel(_ slug: String?) async throws {
        log.append("setModel(\(slug ?? "nil"))")
        guard let slug else {
            if case let .signedIn(email, plan, usage, _) = current { current = .signedIn(email: email, plan: plan, planUsageEnabled: usage, model: nil) }
            return
        }
        models.append(slug)
        if case let .signedIn(email, plan, usage, _) = current { current = .signedIn(email: email, plan: plan, planUsageEnabled: usage, model: slug) }
    }
    func listModels() async throws -> [ChatGPTModel] {
        if let listError {
            // Like ChatGPTAuth: a terminal refresh error clears the tokens.
            if case .refreshTerminal = listError as? ChatGPTError { current = .signedOut }
            throw listError
        }
        return list
    }
}

@MainActor
final class ChatGPTSettingsSectionTests: XCTestCase {
    /// A model whose Settings section has appeared (status read, models loaded).
    private func appeared(_ service: FakeService) async -> ChatGPTSettingsModel {
        let model = ChatGPTSettingsModel(service: service)
        model.appear()
        await model.work?.value
        return model
    }

    private func section(_ state: ChatGPTSettingsModel.State, message: String? = nil) async throws -> InspectableView<ViewType.ClassifiedView> {
        let service = FakeService()
        let model = await appeared(service)
        model.state = state
        model.message = message
        return try ChatGPTSettingsSection(model: model).inspect()
    }

    func test_signedOut_showsContinueButtonAndFooter() async throws {
        let v = try await section(.signedOut)
        XCTAssertNoThrow(try v.find(viewWithAccessibilityIdentifier: "settings.chatgptSignIn"))
        XCTAssertNoThrow(try v.find(button: "Continue with ChatGPT"))
        XCTAssertNoThrow(try v.find(text: "Asks send what you type, today's date, the zone's name and state, what's playing, the next few queued tracks, your mood names, and the results of the lookups ChatGPT makes (search, library, playlists and history, plus listening stats when set up) to OpenAI. They count toward your ChatGPT plan's limits."))
        let link = try v.find(ViewType.Link.self)
        XCTAssertEqual(try link.url().absoluteString, "https://chatgpt.com/settings/usage")
    }

    func test_signingIn_showsWaitingAndCancel() async throws {
        let v = try await section(.signingIn)
        XCTAssertNoThrow(try v.find(text: "Waiting for your browser…"))
        XCTAssertNoThrow(try v.find(button: "Cancel"))
    }

    func test_signedIn_showsEmailPickerAndSignOut() async throws {
        let v = try await section(.signedIn(email: "a@example.com", plan: nil, planUsageEnabled: true, model: "gpt-a"))
        XCTAssertNoThrow(try v.find(text: "a@example.com"))
        XCTAssertNoThrow(try v.find(viewWithAccessibilityIdentifier: "settings.chatgptModel"))
        XCTAssertNoThrow(try v.find(button: "Sign out"))
    }

    func test_planUsageDisabled_offersReconsent() async throws {
        let v = try await section(.signedIn(email: "a@example.com", plan: nil, planUsageEnabled: false, model: nil))
        XCTAssertNoThrow(try v.find(text: "ChatGPT plan use isn't enabled for Centipede"))
        XCTAssertNoThrow(try v.find(button: "Continue with ChatGPT"))
        XCTAssertThrowsError(try v.find(viewWithAccessibilityIdentifier: "settings.chatgptModel"))
    }

    func test_message_isShown() async throws {
        let v = try await section(.signedOut, message: "Sign-in timed out.")
        XCTAssertNoThrow(try v.find(text: "Sign-in timed out."))
    }

    func test_unavailable_hasNoSignInButton() async throws {
        let model = ChatGPTSettingsModel(service: nil)
        let v = try ChatGPTSettingsSection(model: model).inspect()
        XCTAssertThrowsError(try v.find(viewWithAccessibilityIdentifier: "settings.chatgptSignIn"))
    }

    // MARK: model behavior

    func test_init_signedIn_loadsModelsAndPicksDefault() async throws {
        let service = FakeService()
        await service.set(status: .signedIn(email: "a@example.com", plan: nil, planUsageEnabled: true, model: nil))
        let model = await appeared(service)
        XCTAssertEqual(model.models.map(\.slug), ["gpt-a", "gpt-b"])
        // No Luna in the list: the last listed model.
        XCTAssertEqual(model.state, .signedIn(email: "a@example.com", plan: nil, planUsageEnabled: true, model: "gpt-b"))
    }

    func test_init_signedIn_picksNewestLunaWhenListed() async throws {
        let service = FakeService()
        await service.set(models: [ChatGPTModel(slug: "gpt-9-astra", displayName: "A"),
                                   ChatGPTModel(slug: "gpt-9-luna", displayName: "L"),
                                   ChatGPTModel(slug: "gpt-8-luna", displayName: "L8")])
        await service.set(status: .signedIn(email: "a@example.com", plan: nil, planUsageEnabled: true, model: nil))
        let model = await appeared(service)
        XCTAssertEqual(model.state, .signedIn(email: "a@example.com", plan: nil, planUsageEnabled: true, model: "gpt-9-luna"))
    }

    func test_signIn_success_signsInAndLoadsModels() async throws {
        let service = FakeService()
        let model = await appeared(service)
        model.signIn()
        XCTAssertEqual(model.state, .signingIn)
        await model.work?.value
        XCTAssertEqual(model.state, .signedIn(email: "a@example.com", plan: nil, planUsageEnabled: true, model: "gpt-b"))
        let signIns = await service.signIns
        XCTAssertEqual(signIns, [SignInCall(subject: nil, forceConsent: false)])
    }

    func test_signIn_errors_mapToWording() async throws {
        let cases: [(ChatGPTError, String?)] = [
            (.signInTimedOut, "Sign-in timed out."),
            (.accessDenied, "Sign-in was cancelled in the browser."),
            (.network, "Couldn't reach OpenAI. Check your connection."),
            (.cancelled, nil),
            (.accountMismatch, "That's a different ChatGPT account from the one Centipede uses. Sign in with that account."),
        ]
        for (error, text) in cases {
            let service = FakeService()
            await service.set(signInError: error)
            let model = await appeared(service)
            model.signIn()
            await model.work?.value
            XCTAssertEqual(model.message, text, "\(error)")
            XCTAssertEqual(model.state, .signedOut)
        }
    }

    func test_reconsent_reauthorizesSavedAccountAndForcesConsent() async throws {
        let service = FakeService()
        await service.set(status: .signedIn(email: "a@example.com", plan: nil, planUsageEnabled: false, model: nil))
        await service.set(saved: "user-1")
        let model = await appeared(service)
        model.signIn()
        await model.work?.value
        let signIns = await service.signIns
        XCTAssertEqual(signIns, [SignInCall(subject: "user-1", forceConsent: true)])
    }

    func test_signInAfterSignOut_reusesSavedAccountWithoutForcingConsent() async throws {
        let service = FakeService()
        await service.set(status: .signedIn(email: "a@example.com", plan: nil, planUsageEnabled: true, model: "gpt-a"))
        await service.set(saved: "user-1")
        let model = await appeared(service)
        model.signOut()
        await model.work?.value
        XCTAssertEqual(model.state, .signedOut)
        model.signIn()
        await model.work?.value
        let signIns = await service.signIns
        XCTAssertEqual(signIns, [SignInCall(subject: "user-1", forceConsent: false)])
    }

    func test_init_makesNoServiceCalls_appearReadsStatus() async throws {
        let service = FakeService()
        await service.set(status: .signedIn(email: "a@example.com", plan: nil, planUsageEnabled: true, model: "gpt-a"))
        let model = ChatGPTSettingsModel(service: service)
        XCTAssertNil(model.work)
        await Task.yield()
        let before = await service.callCount
        XCTAssertEqual(before, 0)
        XCTAssertEqual(model.state, .signedOut)
        model.appear()
        await model.work?.value
        let statusCalls = await service.statusCalls
        XCTAssertEqual(statusCalls, 1)
        XCTAssertEqual(model.state, .signedIn(email: "a@example.com", plan: nil, planUsageEnabled: true, model: "gpt-a"))
        XCTAssertEqual(model.models.map(\.slug), ["gpt-a", "gpt-b"])
    }

    func test_signOut_ignoresReentryAndShowsSigningOut() async throws {
        let service = FakeService()
        await service.set(status: .signedIn(email: "a@example.com", plan: nil, planUsageEnabled: true, model: "gpt-a"))
        await service.set(holdSignOut: true)
        let model = await appeared(service)
        model.signOut()
        let work = model.work
        XCTAssertTrue(model.signingOut)
        while await service.signOutCalls == 0 { await Task.yield() }
        model.signOut()
        let v = try ChatGPTSettingsSection(model: model).inspect()
        let button = try v.find(viewWithAccessibilityIdentifier: "settings.chatgptSignOut").button()
        XCTAssertEqual(try button.labelView().text().string(), "Signing out…")
        XCTAssertTrue(button.isDisabled())
        await service.releaseSignOut()
        await work?.value
        await model.work?.value
        let calls = await service.signOutCalls
        XCTAssertEqual(calls, 1)
        XCTAssertFalse(model.signingOut)
        XCTAssertEqual(model.state, .signedOut)
    }

    func test_listModelsNeedingSignIn_returnsToSignedOut() async throws {
        let service = FakeService()
        await service.set(status: .signedIn(email: "a@example.com", plan: nil, planUsageEnabled: true, model: "gpt-a"))
        await service.set(listError: ChatGPTError.refreshTerminal("invalid_grant"))
        let model = await appeared(service)
        XCTAssertEqual(model.state, .signedOut)
        XCTAssertEqual(model.message, "Sign in again to keep using ChatGPT.")
        XCTAssertTrue(model.models.isEmpty)
        let v = try ChatGPTSettingsSection(model: model).inspect()
        XCTAssertNoThrow(try v.find(viewWithAccessibilityIdentifier: "settings.chatgptSignIn"))
    }

    func test_signOut_localOnly_explains() async throws {
        let service = FakeService()
        await service.set(status: .signedIn(email: "a@example.com", plan: nil, planUsageEnabled: true, model: "gpt-a"))
        await service.set(signOutResult: .localOnly)
        let model = await appeared(service)
        model.signOut()
        await model.work?.value
        XCTAssertEqual(model.state, .signedOut)
        XCTAssertEqual(model.message, "Signed out on this Mac. OpenAI didn't confirm the session ended; you can disconnect Centipede in ChatGPT Settings.")
        XCTAssertTrue(model.models.isEmpty)
    }

    func test_selectModel_savesIt() async throws {
        let service = FakeService()
        await service.set(status: .signedIn(email: "a@example.com", plan: nil, planUsageEnabled: true, model: "gpt-a"))
        let model = await appeared(service)
        model.selectModel("gpt-b")
        await model.work?.value
        XCTAssertEqual(model.state, .signedIn(email: "a@example.com", plan: nil, planUsageEnabled: true, model: "gpt-b"))
    }

    func test_signIn_clickedBeforeInitialStatusReturns_staysSigningIn() async throws {
        let service = FakeService()
        await service.set(holdStatus: true)
        // Hold the sign-in so only the initial status read is released below.
        await service.set(holdSignIn: true)
        let model = ChatGPTSettingsModel(service: service)
        model.appear()
        let initial = model.work
        while await service.statusCalls == 0 { await Task.yield() }
        model.signIn()
        let signInWork = model.work
        XCTAssertEqual(model.state, .signingIn)
        while await service.signIns.isEmpty { await Task.yield() }
        await service.releaseStatus()
        await initial?.value
        XCTAssertEqual(model.state, .signingIn, "a status read must not end an in-flight sign-in")
        model.signIn()
        let signIns = await service.signIns
        XCTAssertEqual(signIns.count, 1)
        await service.cancelSignIn()
        await signInWork?.value
        XCTAssertEqual(model.state, .signedOut)
    }

    func test_cancelSignIn_returnsToSignedOutWithoutMessage() async throws {
        let service = FakeService()
        await service.set(holdSignIn: true)
        let model = await appeared(service)
        model.signIn()
        let signInWork = model.work
        while await service.signIns.isEmpty { await Task.yield() }
        model.cancelSignIn()
        await signInWork?.value
        XCTAssertEqual(model.state, .signedOut)
        XCTAssertNil(model.message)
    }

    func test_listModelsFailure_usesModelWording() async throws {
        let cases: [(ChatGPTError, String)] = [
            (.network, "Couldn't reach OpenAI. Check your connection."),
            (.api(status: 429, code: nil, param: nil, requestId: nil), "You've hit your ChatGPT plan's usage limit. See Usage."),
            (.refreshTerminal("x"), "Sign in again to keep using ChatGPT."),
            (.server(500), "Couldn't load ChatGPT models."),
        ]
        for (error, text) in cases {
            let service = FakeService()
            await service.set(status: .signedIn(email: "a@example.com", plan: nil, planUsageEnabled: true, model: "gpt-a"))
            await service.set(listError: error)
            let model = await appeared(service)
            XCTAssertEqual(model.message, text, "\(error)")
        }
    }

    func test_modelsLoaded_clearsMessage() async throws {
        let service = FakeService()
        await service.set(status: .signedIn(email: "a@example.com", plan: nil, planUsageEnabled: true, model: "gpt-a"))
        let model = ChatGPTSettingsModel(service: service)
        model.message = "stale"
        model.appear()
        await model.work?.value
        XCTAssertNil(model.message)
    }

    // MARK: Ask section (plan, different account)

    func test_signedIn_showsPlan() async throws {
        let v = try await section(.signedIn(email: "a@example.com", plan: "plus", planUsageEnabled: true, model: "gpt-a"))
        XCTAssertNoThrow(try v.find(text: "Plan"))
        XCTAssertNoThrow(try v.find(text: "Plus"))
        let none = try await section(.signedIn(email: "a@example.com", plan: nil, planUsageEnabled: true, model: "gpt-a"))
        XCTAssertThrowsError(try none.find(text: "Plan"))
    }

    func test_useDifferentAccount_signsOutThenRegistersNew() async throws {
        let service = FakeService()
        await service.set(models: [])
        await service.set(status: .signedIn(email: "a@example.com", plan: nil, planUsageEnabled: true, model: "gpt-a"))
        await service.set(saved: "user-1")
        let model = await appeared(service)
        let before = await service.log.count
        model.useDifferentAccount()
        XCTAssertEqual(model.state, .signingIn)
        await model.work?.value
        let log = await service.log
        XCTAssertEqual(Array(log[before...].prefix(4)),
                       ["signOut", "signIn(subject: nil, forceConsent: false)", "setModel(nil)", "status"])
        XCTAssertEqual(model.state, .signedIn(email: "a@example.com", plan: nil, planUsageEnabled: true, model: nil))
    }

    func test_useDifferentAccount_offeredWhenSignedOutWithSavedAccount() async throws {
        let withSaved = FakeService()
        await withSaved.set(saved: "s")
        let m1 = await appeared(withSaved)
        XCTAssertNoThrow(try ChatGPTSettingsSection(model: m1).inspect().find(viewWithAccessibilityIdentifier: "settings.chatgptOtherAccount"))
        let m2 = await appeared(FakeService())
        XCTAssertThrowsError(try ChatGPTSettingsSection(model: m2).inspect().find(viewWithAccessibilityIdentifier: "settings.chatgptOtherAccount"))
    }

    func test_signedIn_offersDifferentAccount() async throws {
        let v = try await section(.signedIn(email: "a@example.com", plan: nil, planUsageEnabled: true, model: "gpt-a"))
        XCTAssertNoThrow(try v.find(button: "Use a different account…"))
    }

    func test_headerAndFooterCopy() async throws {
        let v = try await section(.signedOut)
        XCTAssertNoThrow(try v.find(text: "Ask"))
        XCTAssertNoThrow(try v.find(text: "Asks send what you type, today's date, the zone's name and state, what's playing, the next few queued tracks, your mood names, and the results of the lookups ChatGPT makes (search, library, playlists and history, plus listening stats when set up) to OpenAI. They count toward your ChatGPT plan's limits."))
    }

    func test_useDifferentAccount_cancelDuringSignOut_skipsSignIn() async throws {
        let service = FakeService()
        await service.set(models: [])
        await service.set(status: .signedIn(email: "a@example.com", plan: nil, planUsageEnabled: true, model: "gpt-a"))
        await service.set(saved: "user-1")
        await service.set(holdSignOut: true)
        let model = await appeared(service)
        model.useDifferentAccount()
        let work = model.work
        while await service.signOutCalls == 0 { await Task.yield() }
        model.cancelSignIn()
        await service.releaseSignOut()
        await work?.value
        await model.work?.value
        let signIns = await service.signIns
        let log = await service.log
        XCTAssertTrue(signIns.isEmpty)
        XCTAssertFalse(log.contains { $0.hasPrefix("setModel") })
        XCTAssertEqual(model.state, .signedOut)
        XCTAssertNoThrow(try ChatGPTSettingsSection(model: model).inspect().find(viewWithAccessibilityIdentifier: "settings.chatgptOtherAccount"))
    }

    func test_useDifferentAccount_registrationFails_keepsModel() async throws {
        let service = FakeService()
        await service.set(models: [])
        await service.set(status: .signedIn(email: "a@example.com", plan: nil, planUsageEnabled: true, model: "gpt-a"))
        await service.set(saved: "user-1")
        await service.set(signInError: ChatGPTError.accessDenied)
        let model = await appeared(service)
        model.useDifferentAccount()
        await model.work?.value
        let log = await service.log
        XCTAssertFalse(log.contains { $0.hasPrefix("setModel") })
        XCTAssertEqual(model.state, .signedOut)
        XCTAssertNoThrow(try ChatGPTSettingsSection(model: model).inspect().find(viewWithAccessibilityIdentifier: "settings.chatgptOtherAccount"))
    }

    /// An unconfirmed revocation during "Use a different account…" is told,
    /// as on plain sign-out, even when the new sign-in succeeds.
    func test_useDifferentAccount_localOnlySignOut_explains() async throws {
        let service = FakeService()
        await service.set(status: .signedIn(email: "a@example.com", plan: nil, planUsageEnabled: true, model: "gpt-a"))
        await service.set(saved: "user-1")
        await service.set(signOutResult: .localOnly)
        let model = await appeared(service)
        model.useDifferentAccount()
        await model.work?.value
        guard case .signedIn = model.state else { return XCTFail("not signed in: \(model.state)") }
        XCTAssertEqual(model.message, ChatGPTSettingsModel.localOnlySignOut)
        XCTAssertEqual(model.message, "Signed out on this Mac. OpenAI didn't confirm the session ended; you can disconnect Centipede in ChatGPT Settings.")
    }

    // MARK: the Ask shortcut

    private func shortcutRows(enabled: Bool, failed: AskHotkey? = nil,
                              signedIn: Bool = true) throws -> InspectableView<ViewType.ClassifiedView> {
        let store = try XCTUnwrap(UserDefaults(suiteName: "io.github.majorgreys.Centipede.tests.\(UUID().uuidString)"))
        let prefs = Preferences(store: store)
        prefs.askHotkeyEnabled = enabled
        return try AskShortcutRows(prefs: prefs, failed: failed, signedIn: signedIn).inspect()
    }

    func test_shortcutPickerDisabledWhenOff() throws {
        let v = try shortcutRows(enabled: false)
        XCTAssertNoThrow(try v.find(ViewType.Toggle.self, where: { try $0.labelView().text().string() == "Open Ask with a shortcut" }))
        XCTAssertTrue(try v.find(ViewType.Picker.self).isDisabled())
    }

    func test_shortcutPickerEnabledWhenOn() throws {
        let v = try shortcutRows(enabled: true)
        XCTAssertFalse(try v.find(ViewType.Picker.self).isDisabled())
        XCTAssertNoThrow(try v.find(text: "⌃⌥⌘K"))
    }

    func test_shortcutInUseShowsMessage() throws {
        let v = try shortcutRows(enabled: true, failed: .controlOptionCommandK)
        XCTAssertNoThrow(try v.find(text: "⌃⌥⌘K is in use by another app. Pick another shortcut."))
    }

    func test_shortcutRowsDisabledWhenSignedOut() throws {
        let v = try shortcutRows(enabled: true, signedIn: false)
        XCTAssertTrue(try v.find(ViewType.Toggle.self).isDisabled())
        XCTAssertTrue(try v.find(ViewType.Picker.self).isDisabled())
        XCTAssertNoThrow(try v.find(text: "Sign in to use a shortcut."))

        let signedIn = try shortcutRows(enabled: true)
        XCTAssertFalse(try signedIn.find(ViewType.Toggle.self).isDisabled())
        XCTAssertThrowsError(try signedIn.find(text: "Sign in to use a shortcut."))
    }
}
