import Foundation
import AppKit
import CentipedeAsk
import CentipedeCore

/// What the Settings model needs from the ChatGPT account layer. The real
/// one is `LiveChatGPTAccountService`; tests use a fake so nothing here
/// touches the network or `~/.config/centipede`.
protocol ChatGPTAccountService: Sendable {
    /// Reads `chatgpt.json` without creating it; no network.
    func status() async -> ChatGPTStatus
    /// The saved account (kept across sign-out and a terminal refresh error),
    /// signed in again with its issued client id. Never creates the file.
    func savedSubject() async -> String?
    /// Signs in a new account (`subject` nil) or re-authorizes the saved one;
    /// `forceConsent` only to turn plan usage back on.
    func signIn(subject: String?, forceConsent: Bool) async throws
    func cancelSignIn() async
    func signOut() async -> SignOutResult
    func setModel(_ slug: String?) async throws
    func listModels() async throws -> [ChatGPTModel]
}

/// The app's one ChatGPT stack (Decision 16): one credential store, one
/// `ChatGPTAuth` (so one in-process token refresh), one provider, shared by
/// Settings and the `AskService`. Building it reads nothing and makes no
/// request. Real app only: fixture builds never make one.
struct ChatGPTStack {
    let auth: ChatGPTAuth
    let provider: ChatGPTProvider
    let signIn: ChatGPTSignIn

    init(configDir: URL = CentipedePaths.configDir, endpoints: ChatGPTEndpoints = .production) {
        let http = URLSessionHTTP()
        let store = ChatGPTCredentialStore(configDir: configDir)
        let auth = ChatGPTAuth(store: store, endpoints: endpoints, http: http)
        self.auth = auth
        self.provider = ChatGPTProvider(auth: auth, endpoints: endpoints)
        self.signIn = ChatGPTSignIn(
            store: store, endpoints: endpoints, http: http,
            validator: IDTokenValidator(endpoints: endpoints, http: http),
            openURL: { url in _ = await MainActor.run { NSWorkspace.shared.open(url) } },
            timeout: .seconds(300)
        )
    }
}

/// The app's ChatGPT account service over `CentipedeAsk`. Never logs tokens or email.
struct LiveChatGPTAccountService: ChatGPTAccountService {
    private let signInFlow: ChatGPTSignIn
    private let auth: ChatGPTAuth
    private let provider: ChatGPTProvider

    /// Built from the app's `ChatGPTStack`, the same instances the
    /// `AskService` uses.
    init(auth: ChatGPTAuth, provider: ChatGPTProvider, signIn: ChatGPTSignIn) {
        self.auth = auth
        self.provider = provider
        self.signInFlow = signIn
    }

    func status() async -> ChatGPTStatus { await auth.status() }
    func savedSubject() async -> String? { await auth.savedSubject() }

    func signIn(subject: String?, forceConsent: Bool) async throws {
        _ = try await signInFlow.signIn(subject: subject, forceConsent: forceConsent)
    }

    func cancelSignIn() async { await signInFlow.cancel() }
    func signOut() async -> SignOutResult { await auth.signOut() }
    func setModel(_ slug: String?) async throws { try await auth.setModel(slug) }
    func listModels() async throws -> [ChatGPTModel] { try await provider.listModels() }
}

/// Drives the "Ask" section of Settings. Fixture builds construct it with
/// no service (`.unavailable`) and never create a credential store.
@MainActor
final class ChatGPTSettingsModel: ObservableObject {
    enum State: Equatable {
        case unavailable
        case signedOut
        case signingIn
        case signedIn(email: String?, plan: String?, planUsageEnabled: Bool, model: String?)
    }

    @Published var state: State
    @Published var models: [ChatGPTModel] = []
    @Published var message: String?
    /// True while a sign-out runs; the button is disabled meanwhile.
    @Published private(set) var signingOut = false
    /// Whether "Use a different account…" is offered while signed out: there
    /// is a saved account. (While signed in it is always offered.) Read in `refresh`.
    @Published private(set) var canUseDifferentAccount = false

    private let service: (any ChatGPTAccountService)?
    /// The latest background action, so tests can wait for it.
    private(set) var work: Task<Void, Never>?
    /// True from the click until the sign-in's own completion or cancel; a
    /// status read must not end `.signingIn` meanwhile.
    private var signInRunning = false
    /// Set by Cancel during the sign-out step of `useDifferentAccount`, when no sign-in is running yet.
    private var cancelRequested = false

    /// Touches nothing: the status is read when Settings appears, so app
    /// launch makes no network request and creates no file.
    init(service: (any ChatGPTAccountService)?) {
        self.service = service
        self.state = service == nil ? .unavailable : .signedOut
    }

    /// Called when the Settings section appears: reads the saved status and
    /// loads the model list. Skipped while a sign-in or sign-out runs.
    func appear() {
        guard service != nil, !signInRunning, !signingOut else { return }
        work = Task { await self.refresh() }
    }

    /// Reads the saved status (no network) and, when signed in with plan
    /// usage, loads the model list.
    func refresh() async {
        guard let service else { return }
        apply(await service.status())
        await loadModels()
        await readCanUseDifferentAccount(service)
    }

    private func readCanUseDifferentAccount(_ service: any ChatGPTAccountService) async {
        if case .signedIn = state { canUseDifferentAccount = true; return }
        canUseDifferentAccount = await service.savedSubject() != nil
    }

    func signIn() {
        guard let service, state != .signingIn, !signingOut else { return }
        // Signed in without plan usage: the user is turning it on, so ask for consent.
        let reconsent: Bool
        if case .signedIn(_, _, false, _) = state { reconsent = true } else { reconsent = false }
        message = nil
        cancelRequested = false
        state = .signingIn
        signInRunning = true
        work = Task {
            do {
                // A saved account signs in again with its issued client id.
                let subject = await service.savedSubject()
                try await service.signIn(subject: subject, forceConsent: reconsent && subject != nil)
                message = nil
            } catch {
                message = Self.describeSignIn(error)
            }
            signInRunning = false
            apply(await service.status())
            await loadModels()
            await readCanUseDifferentAccount(service)
        }
    }

    /// Signs out (revoking) if signed in, then starts a new registration (no
    /// saved client id is reused: `subject: nil`) and clears the chosen model
    /// so the default rule picks again for the new account.
    func useDifferentAccount() {
        guard let service, state != .signingIn, !signingOut else { return }
        let wasSignedIn: Bool
        if case .signedIn = state { wasSignedIn = true } else { wasSignedIn = false }
        guard wasSignedIn || canUseDifferentAccount else { return }
        message = nil
        cancelRequested = false
        state = .signingIn
        signInRunning = true
        work = Task {
            var signOut: SignOutResult?
            if wasSignedIn {
                signOut = await service.signOut()
                models = []
            }
            if !cancelRequested {
                do {
                    try await service.signIn(subject: nil, forceConsent: false)
                    try? await service.setModel(nil)
                    message = nil
                } catch {
                    message = Self.describeSignIn(error)
                }
            }
            signInRunning = false
            await refresh()
            // Told after the refresh, which clears the message when models load.
            if signOut == .localOnly {
                message = [message, Self.localOnlySignOut].compactMap { $0 }.joined(separator: " ")
            }
        }
    }

    /// A sign-out whose revocation OpenAI didn't confirm.
    static let localOnlySignOut =
        "Signed out on this Mac. OpenAI didn't confirm the session ended; you can disconnect Centipede in ChatGPT Settings."

    func cancelSignIn() {
        guard let service, state == .signingIn else { return }
        cancelRequested = true
        work = Task { await service.cancelSignIn() }
    }

    func signOut() {
        guard let service, !signingOut else { return }
        signingOut = true
        work = Task {
            let result = await service.signOut()
            models = []
            message = result == .localOnly ? Self.localOnlySignOut : nil
            await refresh()
            signingOut = false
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
            if case .signedOut = state { models = [] }
        }
    }

    private func apply(_ status: ChatGPTStatus) {
        if signInRunning { return }
        switch status {
        case .signedOut: state = .signedOut
        case let .signedIn(email, plan, planUsageEnabled, model):
            state = .signedIn(email: email, plan: plan, planUsageEnabled: planUsageEnabled, model: model)
        }
    }

    private func loadModels() async {
        guard let service, case let .signedIn(_, _, true, chosen) = state else { models = []; return }
        do {
            let list = try await service.listModels()
            models = list
            message = nil
            if chosen == nil, let pick = ChatGPTModelDefault.pick(list) {
                try await service.setModel(pick.slug)
                apply(await service.status())
            }
        } catch {
            message = Self.describeModels(error)
            // Tokens gone or unusable: show the sign-in button again.
            if Self.needsSignIn(error) {
                apply(await service.status())
                if case .signedOut = state { models = [] }
            }
        }
    }

    private static func needsSignIn(_ error: Error) -> Bool {
        switch error as? ChatGPTError {
        case .notSignedIn, .refreshTerminal, .invalidClient: return true
        default: return false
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
        case .authorizationFailed: return "Sign-in didn't finish. Try again."
        case .accountMismatch:
            return "That's a different ChatGPT account from the one Centipede uses. Sign in with that account."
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
