import XCTest
import SwiftUI
import ViewInspector
@testable import CentipedeUITestHost  // fixture host (same Centipede/ sources); see project.yml
import CentipedeAsk

private actor FakeService: ChatGPTAccountService {
    var current: ChatGPTStatus = .signedOut
    var list: [ChatGPTModel] = [ChatGPTModel(slug: "gpt-a", displayName: "GPT A"), ChatGPTModel(slug: "gpt-b", displayName: "GPT B")]
    var signInError: Error?
    var signOutResult = SignOutResult.revoked
    private(set) var signIns: [Bool] = []
    private(set) var models: [String] = []

    func set(status: ChatGPTStatus) { current = status }
    func set(signInError: Error?) { self.signInError = signInError }
    func set(signOutResult: SignOutResult) { self.signOutResult = signOutResult }

    func status() -> ChatGPTStatus { current }
    func signIn(reconsent: Bool) async throws {
        signIns.append(reconsent)
        if let signInError { throw signInError }
        current = .signedIn(email: "a@example.com", planUsageEnabled: true, model: nil)
    }
    func cancelSignIn() {}
    func signOut() -> SignOutResult { current = .signedOut; return signOutResult }
    func setModel(_ slug: String) async throws {
        models.append(slug)
        if case let .signedIn(email, plan, _) = current { current = .signedIn(email: email, planUsageEnabled: plan, model: slug) }
    }
    func listModels() async throws -> [ChatGPTModel] { list }
}

@MainActor
final class ChatGPTSettingsSectionTests: XCTestCase {
    private func section(_ state: ChatGPTSettingsModel.State, message: String? = nil) async throws -> InspectableView<ViewType.ClassifiedView> {
        let service = FakeService()
        let model = ChatGPTSettingsModel(service: service)
        await model.work?.value
        model.state = state
        model.message = message
        return try ChatGPTSettingsSection(model: model).inspect()
    }

    func test_signedOut_showsContinueButtonAndFooter() async throws {
        let v = try await section(.signedOut)
        XCTAssertNoThrow(try v.find(viewWithAccessibilityIdentifier: "settings.chatgptSignIn"))
        XCTAssertNoThrow(try v.find(button: "Continue with ChatGPT"))
        XCTAssertNoThrow(try v.find(text: "Asks send what you type, what's playing and the results Centipede looks up to OpenAI, and count toward your ChatGPT plan's limits."))
        let link = try v.find(ViewType.Link.self)
        XCTAssertEqual(try link.url().absoluteString, "https://chatgpt.com/settings/usage")
    }

    func test_signingIn_showsWaitingAndCancel() async throws {
        let v = try await section(.signingIn)
        XCTAssertNoThrow(try v.find(text: "Waiting for your browser…"))
        XCTAssertNoThrow(try v.find(button: "Cancel"))
    }

    func test_signedIn_showsEmailPickerAndSignOut() async throws {
        let v = try await section(.signedIn(email: "a@example.com", planUsageEnabled: true, model: "gpt-a"))
        XCTAssertNoThrow(try v.find(text: "a@example.com"))
        XCTAssertNoThrow(try v.find(viewWithAccessibilityIdentifier: "settings.chatgptModel"))
        XCTAssertNoThrow(try v.find(button: "Sign out"))
    }

    func test_planUsageDisabled_offersReconsent() async throws {
        let v = try await section(.signedIn(email: "a@example.com", planUsageEnabled: false, model: nil))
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

    func test_init_signedIn_loadsModelsAndPicksFirst() async throws {
        let service = FakeService()
        await service.set(status: .signedIn(email: "a@example.com", planUsageEnabled: true, model: nil))
        let model = ChatGPTSettingsModel(service: service)
        await model.work?.value
        XCTAssertEqual(model.models.map(\.slug), ["gpt-a", "gpt-b"])
        XCTAssertEqual(model.state, .signedIn(email: "a@example.com", planUsageEnabled: true, model: "gpt-a"))
    }

    func test_signIn_success_signsInAndLoadsModels() async throws {
        let service = FakeService()
        let model = ChatGPTSettingsModel(service: service)
        await model.work?.value
        model.signIn()
        XCTAssertEqual(model.state, .signingIn)
        await model.work?.value
        XCTAssertEqual(model.state, .signedIn(email: "a@example.com", planUsageEnabled: true, model: "gpt-a"))
        let signIns = await service.signIns
        XCTAssertEqual(signIns, [false])
    }

    func test_signIn_errors_mapToWording() async throws {
        let cases: [(ChatGPTError, String?)] = [
            (.signInTimedOut, "Sign-in timed out."),
            (.accessDenied, "Sign-in was cancelled in the browser."),
            (.network, "Couldn't reach OpenAI. Check your connection."),
            (.cancelled, nil),
        ]
        for (error, text) in cases {
            let service = FakeService()
            await service.set(signInError: error)
            let model = ChatGPTSettingsModel(service: service)
            await model.work?.value
            model.signIn()
            await model.work?.value
            XCTAssertEqual(model.message, text, "\(error)")
            XCTAssertEqual(model.state, .signedOut)
        }
    }

    func test_reconsent_usesReauth() async throws {
        let service = FakeService()
        await service.set(status: .signedIn(email: "a@example.com", planUsageEnabled: false, model: nil))
        let model = ChatGPTSettingsModel(service: service)
        await model.work?.value
        model.signIn()
        await model.work?.value
        let signIns = await service.signIns
        XCTAssertEqual(signIns, [true])
    }

    func test_signOut_localOnly_explains() async throws {
        let service = FakeService()
        await service.set(status: .signedIn(email: "a@example.com", planUsageEnabled: true, model: "gpt-a"))
        await service.set(signOutResult: .localOnly)
        let model = ChatGPTSettingsModel(service: service)
        await model.work?.value
        model.signOut()
        await model.work?.value
        XCTAssertEqual(model.state, .signedOut)
        XCTAssertEqual(model.message, "Signed out on this Mac. OpenAI didn't confirm the session ended; you can disconnect Centipede in ChatGPT Settings.")
        XCTAssertTrue(model.models.isEmpty)
    }

    func test_selectModel_savesIt() async throws {
        let service = FakeService()
        await service.set(status: .signedIn(email: "a@example.com", planUsageEnabled: true, model: "gpt-a"))
        let model = ChatGPTSettingsModel(service: service)
        await model.work?.value
        model.selectModel("gpt-b")
        await model.work?.value
        XCTAssertEqual(model.state, .signedIn(email: "a@example.com", planUsageEnabled: true, model: "gpt-b"))
    }
}
