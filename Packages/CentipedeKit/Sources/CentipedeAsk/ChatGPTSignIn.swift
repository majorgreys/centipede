import Foundation
import OpenAIResponses

/// "Sign in with ChatGPT": PKCE authorization code flow over a loopback
/// redirect. Nothing here logs tokens, codes, state, nonce, email or the
/// authorize URL.
public actor ChatGPTSignIn {
    private let store: ChatGPTCredentialStore
    private let endpoints: ChatGPTEndpoints
    private let http: any HTTPSending
    private let validator: IDTokenValidator
    private let openURL: @Sendable (URL) async -> Void
    private let timeout: Duration

    private var running: Task<ChatGPTAccount, Error>?
    private var generation = 0

    public init(store: ChatGPTCredentialStore, endpoints: ChatGPTEndpoints, http: any HTTPSending,
                validator: IDTokenValidator, openURL: @Sendable @escaping (URL) async -> Void,
                timeout: Duration = .seconds(300)) {
        self.store = store
        self.endpoints = endpoints
        self.http = http
        self.validator = validator
        self.openURL = openURL
        self.timeout = timeout
    }

    /// Signs in a new account (`subject` nil) or re-authorizes the saved one
    /// with its issued client id. `forceConsent` asks OpenAI to show the
    /// consent screen again (turning plan usage back on).
    /// A second call while one is running cancels the first.
    public func signIn(subject: String? = nil, forceConsent: Bool = false) async throws -> ChatGPTAccount {
        running?.cancel()
        generation += 1
        let mine = generation
        let task = Task { try await self.run(subject: subject, forceConsent: forceConsent) }
        running = task
        defer { if generation == mine { running = nil } }
        do {
            return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        } catch is CancellationError {
            throw ChatGPTError.cancelled
        }
    }

    /// Abandons the running sign-in, if any; it throws `.cancelled`.
    public func cancel() {
        running?.cancel()
    }

    // MARK: flow

    private func run(subject: String?, forceConsent: Bool) async throws -> ChatGPTAccount {
        let creds = try store.load()
        var existing: ChatGPTAccount?
        if let subject {
            guard let a = creds.accounts[subject] else { throw ChatGPTError.notSignedIn }
            existing = a
        }

        let listener = try await LoopbackListener.start()
        do {
            let account = try await perform(listener: listener, hostId: creds.hostId, existing: existing,
                                            forceConsent: forceConsent)
            await listener.close()
            return account
        } catch {
            await listener.close()
            if error is CancellationError || Task.isCancelled { throw ChatGPTError.cancelled }
            throw error
        }
    }

    private func perform(listener: LoopbackListener, hostId: String, existing: ChatGPTAccount?,
                         forceConsent: Bool) async throws -> ChatGPTAccount {
        let request = AuthorizationRequest(
            clientId: existing?.clientId ?? AuthorizationRequest.newRegistrationClientId,
            isNewRegistration: existing == nil,
            forceConsent: forceConsent,
            redirectURI: listener.redirectURI())
        // Subscribe before the browser opens so an instant redirect isn't lost.
        let stream = listener.callbacks()
        // `id_token_hint` only for a live session: after sign-out or a
        // terminal refresh error there is none to continue.
        let idTokenHint = existing?.tokens != nil ? existing?.idToken : nil
        await openURL(request.url(endpoints: endpoints, hostId: hostId,
                                  idTokenHint: idTokenHint, loginHint: existing?.email))

        let query = try await waitForCallback(stream, state: request.state)
        if let error = query["error"] {
            if error == "access_denied" { throw ChatGPTError.accessDenied }
            throw ChatGPTError.authorizationFailed(code: String(error.prefix(64)))
        }
        guard let code = query["code"], !code.isEmpty else { throw ChatGPTError.accessDenied }

        let clientId: String
        if let existing {
            if let cb = query["client_id"], cb != existing.clientId { throw ChatGPTError.clientIdMismatch }
            clientId = existing.clientId
        } else {
            guard let cb = query["client_id"], !cb.isEmpty else { throw ChatGPTError.registrationIncomplete }
            clientId = cb
        }

        let tokens = try await exchange(code: code, clientId: clientId, request: request)
        try checkCancelled()
        guard let idToken = tokens.idToken else { throw ChatGPTError.invalidIDToken("format") }
        let claims = try await validator.validate(idToken, clientId: clientId, nonce: request.nonce)
        if let existing, claims.subject != existing.subject { throw ChatGPTError.accountMismatch }

        // No `scope` in the reply or the callback: assume nothing was granted
        // (plan usage off), never the requested set.
        let fallback: [String] = (query["scope"] ?? "").split(separator: " ").map(String.init)
        let account = ChatGPTAccount(
            subject: claims.subject, issuer: claims.issuer, clientId: clientId, email: claims.email,
            idToken: idToken,
            tokens: TokenEndpoint.tokens(from: tokens, now: Date(), fallbackScopes: fallback),
            plan: claims.plan)
        try checkCancelled()
        try await store.withAsyncLock {
            var creds = try store.load()
            creds.accounts[account.subject] = account
            creds.selectedSubject = account.subject
            try store.save(creds)
        }
        return account
    }

    private func checkCancelled() throws {
        if Task.isCancelled { throw ChatGPTError.cancelled }
    }

    /// The first callback whose `state` matches; others are ignored.
    private func waitForCallback(_ stream: AsyncStream<[String: String]>, state: String) async throws -> [String: String] {
        let timeout = self.timeout
        return try await withThrowingTaskGroup(of: [String: String]?.self) { group in
            group.addTask {
                for await query in stream where query["state"] == state { return query }
                return nil
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw ChatGPTError.signInTimedOut
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw ChatGPTError.cancelled }
            guard let query = first else { throw ChatGPTError.cancelled }
            return query
        }
    }

    // MARK: token endpoint

    private func exchange(code: String, clientId: String, request: AuthorizationRequest) async throws -> TokenReply {
        let form: [(String, String)] = [
            ("grant_type", "authorization_code"), ("client_id", clientId), ("code", code),
            ("code_verifier", request.pkce.verifier), ("redirect_uri", request.redirectURI.absoluteString),
            ("resource", endpoints.resource.absoluteString),
        ]
        let req = TokenEndpoint.formRequest(url: endpoints.token, form: form)
        let (data, response) = try await http.send(req)
        return try TokenEndpoint.parse(data: data, response: response, terminalCodes: ["invalid_grant"])
    }
}
