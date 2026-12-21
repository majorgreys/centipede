import Foundation
import AppKit
import CentipedeAsk
import CentipedeCore

/// What the Settings model needs from the ChatGPT account layer. The real
/// one is `LiveChatGPTAccountService`; tests use a fake so nothing here
/// touches the network or `~/.config/centipede`.
protocol ChatGPTAccountService: Sendable {
    func status() async -> ChatGPTStatus
    /// Signs in a new account, or re-authorizes the saved one (`reconsent`).
    func signIn(reconsent: Bool) async throws
    func cancelSignIn() async
    func signOut() async -> SignOutResult
    func setModel(_ slug: String) async throws
    func listModels() async throws -> [ChatGPTModel]
}

/// The app's ChatGPT account service over `CentipedeAsk`. Never logs tokens or email.
struct LiveChatGPTAccountService: ChatGPTAccountService {
    private let store: ChatGPTCredentialStore
    private let signInFlow: ChatGPTSignIn
    private let auth: ChatGPTAuth
    private let provider: ChatGPTProvider

    init(configDir: URL = CentipedePaths.configDir, endpoints: ChatGPTEndpoints = .production) {
        let http = URLSessionHTTP()
        let store = ChatGPTCredentialStore(configDir: configDir)
        let auth = ChatGPTAuth(store: store, endpoints: endpoints, http: http)
        self.store = store
        self.auth = auth
        self.provider = ChatGPTProvider(auth: auth, endpoints: endpoints)
        self.signInFlow = ChatGPTSignIn(
            store: store, endpoints: endpoints, http: http,
            validator: IDTokenValidator(endpoints: endpoints, http: http),
            openURL: { url in _ = await MainActor.run { NSWorkspace.shared.open(url) } },
            timeout: .seconds(300)
        )
    }

    func status() async -> ChatGPTStatus { await auth.status() }

    func signIn(reconsent: Bool) async throws {
        let subject = reconsent ? (try? store.load())?.selectedSubject : nil
        _ = try await signInFlow.signIn(subject: subject)
    }

    func cancelSignIn() async { await signInFlow.cancel() }
    func signOut() async -> SignOutResult { await auth.signOut() }
    func setModel(_ slug: String) async throws { try await auth.setModel(slug) }
    func listModels() async throws -> [ChatGPTModel] { try await provider.listModels() }
}

/// Drives the "ChatGPT" section of Settings. Fixture builds construct it with
/// no service (`.unavailable`) and never create a credential store.
@MainActor
final class ChatGPTSettingsModel: ObservableObject {
    enum State: Equatable {
        case unavailable
        case signedOut
        case signingIn
        case signedIn(email: String?, planUsageEnabled: Bool, model: String?)
    }

    @Published var state: State
    @Published var models: [ChatGPTModel] = []
    @Published var message: String?

    private let service: (any ChatGPTAccountService)?
    /// The latest background action, so tests can wait for it.
    private(set) var work: Task<Void, Never>?
    /// True from the click until the sign-in's own completion or cancel; a
    /// status read must not end `.signingIn` meanwhile.
    private var signInRunning = false

    init(service: (any ChatGPTAccountService)?) {
        self.service = service
        self.state = service == nil ? .unavailable : .signedOut
        if service != nil { work = Task { await self.refresh() } }
    }

    /// Reads the saved status (no network) and, when signed in with plan
    /// usage, loads the model list.
    func refresh() async {
        guard let service else { return }
        apply(await service.status())
        await loadModels()
    }

    func signIn() {
        guard let service, state != .signingIn else { return }
        let reconsent: Bool
        if case .signedIn(_, false, _) = state { reconsent = true } else { reconsent = false }
        message = nil
        state = .signingIn
        signInRunning = true
        work = Task {
            do {
                try await service.signIn(reconsent: reconsent)
                message = nil
            } catch {
                message = Self.describeSignIn(error)
            }
            signInRunning = false
            apply(await service.status())
            await loadModels()
        }
    }

    func cancelSignIn() {
        guard let service, state == .signingIn else { return }
        work = Task { await service.cancelSignIn() }
    }

    func signOut() {
        guard let service else { return }
        work = Task {
            let result = await service.signOut()
            models = []
            message = result == .localOnly
                ? "Signed out on this Mac. OpenAI didn't confirm the session ended; you can disconnect Centipede in ChatGPT Settings."
                : nil
            await refresh()
        }
    }

    func selectModel(_ slug: String) {
        guard let service else { return }
        work = Task {
            do {
                try await service.setModel(slug)
                message = nil
            } catch {
                message = Self.describeModels(error)
            }
            apply(await service.status())
        }
    }

    private func apply(_ status: ChatGPTStatus) {
        if signInRunning { return }
        switch status {
        case .signedOut: state = .signedOut
        case let .signedIn(email, planUsageEnabled, model):
            state = .signedIn(email: email, planUsageEnabled: planUsageEnabled, model: model)
        }
    }

    private func loadModels() async {
        guard let service, case let .signedIn(_, true, chosen) = state else { models = []; return }
        do {
            let list = try await service.listModels()
            models = list
            message = nil
            if chosen == nil, let first = list.first {
                try await service.setModel(first.slug)
                apply(await service.status())
            }
        } catch {
            message = Self.describeModels(error)
        }
    }

    /// Short, human wording for sign-in failures; never includes token,
    /// email or response text.
    static func describeSignIn(_ error: Error) -> String? {
        if error is CancellationError { return nil }
        guard let e = error as? ChatGPTError else { return "Sign-in didn't finish. Try again." }
        switch e {
        case .cancelled: return nil
        case .signInTimedOut: return "Sign-in timed out."
        case .accessDenied: return "Sign-in was cancelled in the browser."
        case .network: return "Couldn't reach OpenAI. Check your connection."
        case .planUsageDisabled: return "ChatGPT plan use isn't enabled for Centipede."
        default: return "Sign-in didn't finish. Try again."
        }
    }

    /// Wording for failures loading or saving the model.
    static func describeModels(_ error: Error) -> String? {
        if error is CancellationError { return nil }
        guard let e = error as? ChatGPTError else { return "Couldn't load ChatGPT models." }
        switch e {
        case .network: return "Couldn't reach OpenAI. Check your connection."
        case .api(let status, _, _, _), .admission(let status):
            return status == 429 ? "You've hit your ChatGPT plan's usage limit. See Usage."
                                 : "Couldn't load ChatGPT models."
        case .notSignedIn, .refreshTerminal, .invalidClient: return "Sign in again to keep using ChatGPT."
        default: return "Couldn't load ChatGPT models."
        }
    }
}
