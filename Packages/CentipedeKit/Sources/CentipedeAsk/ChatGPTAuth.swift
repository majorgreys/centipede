import Foundation
import CentipedeCore
import OpenAIResponses

public enum ChatGPTStatus: Sendable, Equatable {
    case signedOut
    case signedIn(email: String?, plan: String?, planUsageEnabled: Bool, model: String?)
}

public enum SignOutResult: Sendable, Equatable {
    case revoked
    case localOnly
}

/// Hands out ChatGPT access tokens, refreshing them when they are about to
/// expire, and signs out. Refreshes are serialized across processes with the
/// credential file's lock. Nothing here logs tokens or email.
public actor ChatGPTAuth {
    /// Refresh when less than this is left.
    private static let refreshWindow: TimeInterval = 300
    private static let revocationAttempts = 3

    private let store: ChatGPTCredentialStore
    private let endpoints: ChatGPTEndpoints
    private let http: any HTTPSending
    private let now: @Sendable () -> Date
    private let revocationBackoff: Duration

    private var refreshing: Task<String, Error>?
    /// Sign-outs in progress; tokens are refused while any is running.
    private var signingOut = 0

    public init(store: ChatGPTCredentialStore, endpoints: ChatGPTEndpoints, http: any HTTPSending,
                now: @Sendable @escaping () -> Date = Date.init, revocationBackoff: Duration = .seconds(1)) {
        self.store = store
        self.endpoints = endpoints
        self.http = http
        self.now = now
        self.revocationBackoff = revocationBackoff
    }

    /// Reads `chatgpt.json` without creating it; no network. Signed in means
    /// the selected account has tokens.
    public func status() -> ChatGPTStatus {
        guard let creds = try? store.loadIfPresent(), let account = Self.selected(creds), account.tokens != nil else {
            return .signedOut
        }
        return .signedIn(email: account.email, plan: account.plan, planUsageEnabled: account.planUsageEnabled, model: creds.model)
    }

    /// The saved account to sign in to again (it survives sign-out and a
    /// terminal refresh error), so a new sign-in reuses its issued client id
    /// instead of registering another. Never creates the file.
    public func savedSubject() -> String? {
        guard let creds = try? store.loadIfPresent() else { return nil }
        return Self.selected(creds)?.subject
    }

    /// Never uses the blocking `withLock` on the actor: a refresh may hold the
    /// file lock across a request, and a blocked actor could not be re-entered.
    public func setModel(_ slug: String?) async throws {
        try await store.withAsyncLock {
            var creds = try store.load()
            creds.model = slug
            try store.save(creds)
        }
    }

    /// A valid access token, refreshed first when it expires within 5 minutes.
    public func accessToken() async throws -> String {
        if signingOut > 0 { throw ChatGPTError.notSignedIn }
        if let refreshing { return try await waitForRefresh(refreshing) }
        let tokens = try currentTokens()
        if !Self.needsRefresh(tokens, now: now()) { return tokens.accessToken }
        let task = Task { try await self.refresh() }
        refreshing = task
        defer { if refreshing == task { refreshing = nil } }
        return try await waitForRefresh(task)
    }

    /// A refresh cancelled by sign-out (while this caller was not itself
    /// cancelled) means the user is signed out now.
    private func waitForRefresh(_ task: Task<String, Error>) async throws -> String {
        do { return try await task.value } catch is CancellationError {
            try Task.checkCancellation()
            throw ChatGPTError.notSignedIn
        }
    }

    private static func selected(_ creds: ChatGPTCredentials) -> ChatGPTAccount? {
        creds.selectedSubject.flatMap { creds.accounts[$0] }
    }

    private func currentTokens() throws -> ChatGPTTokens {
        guard let creds = try store.loadIfPresent() else { throw ChatGPTError.notSignedIn }
        guard let account = Self.selected(creds), let tokens = account.tokens else { throw ChatGPTError.notSignedIn }
        guard account.planUsageEnabled else { throw ChatGPTError.planUsageDisabled }
        return tokens
    }

    private static func needsRefresh(_ t: ChatGPTTokens, now: Date) -> Bool {
        guard t.expiresAt.timeIntervalSince(now) < refreshWindow else { return false }
        if let earliest = t.earliestRefreshAt, now < earliest, now < t.expiresAt { return false }
        return true
    }

    // MARK: refresh

    /// Runs under the file lock, held across the request (taken with
    /// `LOCK_NB` polling, so waiting never blocks a thread): a second
    /// process or instance waits, then finds the rotated token on reload.
    /// `nonisolated` so the lock body never hops back onto the actor while
    /// the flock is held.
    ///
    /// If saving fails after the server rotated the refresh token, the new
    /// token is lost and the next refresh fails with `refresh_token_reused`.
    private nonisolated func refresh() async throws -> String {
        try await store.withAsyncLock {
            var creds = try store.load()
            guard let subject = creds.selectedSubject, var account = creds.accounts[subject],
                  let tokens = account.tokens else { throw ChatGPTError.notSignedIn }
            guard account.planUsageEnabled else { throw ChatGPTError.planUsageDisabled }
            // Another process or instance may have rotated it while we waited.
            if !Self.needsRefresh(tokens, now: now()) { return tokens.accessToken }

            let req = TokenEndpoint.formRequest(url: endpoints.token, form: [
                ("grant_type", "refresh_token"), ("client_id", account.clientId),
                ("refresh_token", tokens.refreshToken), ("resource", endpoints.resource.absoluteString),
            ])
            do {
                let (data, response) = try await http.send(req)
                let reply = try TokenEndpoint.parse(data: data, response: response,
                                                    terminalCodes: TokenEndpoint.terminalRefreshCodes)
                let fresh = TokenEndpoint.tokens(from: reply, now: now(), fallbackScopes: tokens.scopes)
                account.tokens = fresh
                creds.accounts[subject] = account
                try store.save(creds)
                return fresh.accessToken
            } catch let error as ChatGPTError {
                if case .refreshTerminal = error {
                    account.tokens = nil
                    account.idToken = nil
                    creds.accounts[subject] = account
                    try store.save(creds)
                }
                throw error
            }
        }
    }

    // MARK: sign out

    /// Revokes the refresh token (best effort, up to 3 attempts on network or
    /// 5xx errors) and clears the account's tokens either way. The account
    /// record (subject, issued client id) and the host id stay, so the next
    /// sign-in reuses the registration.
    public func signOut() async -> SignOutResult {
        signingOut += 1
        defer { signingOut -= 1 }
        refreshing?.cancel()
        refreshing = nil
        // Reload under the lock so a token rotated elsewhere is the one revoked.
        let target: (String, String)? = try? await store.withAsyncLock(ignoringCancellation: true) {
            guard let creds = try store.loadIfPresent(), let account = Self.selected(creds),
                  let tokens = account.tokens else { return nil }
            return (tokens.refreshToken, account.clientId)
        }
        var result = SignOutResult.localOnly
        if let (refreshToken, clientId) = target {
            result = await revoke(refreshToken: refreshToken, clientId: clientId)
        }
        // Cancellation must not skip the local clear. If another process
        // rotated the token while it was being revoked, revoke the new one
        // too (once) before clearing it.
        try? await store.withAsyncLock(ignoringCancellation: true) {
            guard var creds = try store.loadIfPresent() else { return }
            guard let subject = creds.selectedSubject, var account = creds.accounts[subject] else { return }
            if let current = account.tokens?.refreshToken, current != target?.0 {
                let second = await revoke(refreshToken: current, clientId: account.clientId)
                result = target == nil ? second : (result == .revoked && second == .revoked ? .revoked : .localOnly)
            }
            account.tokens = nil
            account.idToken = nil
            creds.accounts[subject] = account
            try store.save(creds)
        }
        return result
    }

    private func revoke(refreshToken: String, clientId: String) async -> SignOutResult {
        var revocationURL: URL?
        var backoff = revocationBackoff
        for attempt in 1...Self.revocationAttempts {
            if attempt > 1 {
                do { try await Task.sleep(for: backoff) } catch { return .localOnly }
                backoff *= 2
            }
            do {
                if revocationURL == nil { revocationURL = try await discoverRevocationEndpoint() }
                guard let url = revocationURL else { return .localOnly }
                let req = TokenEndpoint.formRequest(url: url, form: [
                    ("token", refreshToken), ("token_type_hint", "refresh_token"), ("client_id", clientId),
                ])
                let (_, response) = try await http.send(req)
                if (200..<300).contains(response.statusCode) { return .revoked }
                if response.statusCode < 500 { return .localOnly }
            } catch is DiscoveryFailure {
                return .localOnly
            } catch {
                if error is CancellationError { return .localOnly }
                // network error or 5xx: try again
            }
        }
        return .localOnly
    }

    private struct DiscoveryFailure: Error {}

    /// Network and 5xx failures throw `ChatGPTError` (retried by the caller);
    /// anything else about the document throws `DiscoveryFailure`.
    private func discoverRevocationEndpoint() async throws -> URL {
        var req = URLRequest(url: endpoints.openIDConfiguration)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await http.send(req)
        if response.statusCode >= 500 { throw ChatGPTError.server(response.statusCode) }
        guard (200..<300).contains(response.statusCode),
              let doc = try? JSONDecoder().decode(JSONValue.self, from: data),
              let s = doc["revocation_endpoint"]?.stringValue, let url = URL(string: s),
              Self.isTrustedRevocationEndpoint(url, issuer: endpoints.issuer) else {
            throw DiscoveryFailure()
        }
        return url
    }

    /// The refresh token goes only to the issuer's own host over https. A
    /// loopback issuer (the test mock) may use http on its own host and port.
    static func isTrustedRevocationEndpoint(_ url: URL, issuer: URL) -> Bool {
        guard let host = url.host?.lowercased(), host == issuer.host?.lowercased(),
              url.port == issuer.port, url.scheme?.lowercased() == issuer.scheme?.lowercased() else { return false }
        if url.scheme?.lowercased() == "https" { return true }
        return url.scheme?.lowercased() == "http" && ["127.0.0.1", "localhost", "::1"].contains(host)
    }
}
