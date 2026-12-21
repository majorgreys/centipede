import Foundation
import OpenAIResponses

public enum ChatGPTStatus: Sendable, Equatable {
    case signedOut
    case signedIn(email: String?, planUsageEnabled: Bool, model: String?)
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

    public init(store: ChatGPTCredentialStore, endpoints: ChatGPTEndpoints, http: any HTTPSending,
                now: @Sendable @escaping () -> Date = Date.init, revocationBackoff: Duration = .seconds(1)) {
        self.store = store
        self.endpoints = endpoints
        self.http = http
        self.now = now
        self.revocationBackoff = revocationBackoff
    }

    public func status() -> ChatGPTStatus {
        guard let creds = try? store.load(), let account = Self.selected(creds), account.tokens != nil else {
            return .signedOut
        }
        return .signedIn(email: account.email, planUsageEnabled: account.planUsageEnabled, model: creds.model)
    }

    public func setModel(_ slug: String?) throws {
        try store.withLock {
            var creds = try store.load()
            creds.model = slug
            try store.save(creds)
        }
    }

    /// A valid access token, refreshed first when it expires within 5 minutes.
    public func accessToken() async throws -> String {
        if let refreshing { return try await refreshing.value }
        let tokens = try currentTokens()
        if !Self.needsRefresh(tokens, now: now()) { return tokens.accessToken }
        let task = Task { try await self.refresh(staleAccessToken: tokens.accessToken) }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value
    }

    private static func selected(_ creds: ChatGPTCredentials) -> ChatGPTAccount? {
        creds.selectedSubject.flatMap { creds.accounts[$0] }
    }

    private func currentTokens() throws -> ChatGPTTokens {
        let creds = try store.load()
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
    private func refresh(staleAccessToken: String) async throws -> String {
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
    /// 5xx errors) and clears the account's tokens either way.
    public func signOut() async -> SignOutResult {
        refreshing?.cancel()
        var result = SignOutResult.localOnly
        if let creds = try? store.load(), let account = Self.selected(creds), let tokens = account.tokens {
            result = await revoke(refreshToken: tokens.refreshToken, clientId: account.clientId)
        }
        try? store.withLock {
            var creds = try store.load()
            if let subject = creds.selectedSubject, var account = creds.accounts[subject] {
                account.tokens = nil
                account.idToken = nil
                creds.accounts[subject] = account
            }
            creds.selectedSubject = nil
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
              let s = doc["revocation_endpoint"]?.stringValue, let url = URL(string: s) else {
            throw DiscoveryFailure()
        }
        return url
    }
}
