import Foundation

/// OAuth tokens for one ChatGPT account. Never printed: descriptions redact.
public struct ChatGPTTokens: Codable, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public var accessToken: String
    public var refreshToken: String
    public var tokenType: String
    public var expiresAt: Date
    public var earliestRefreshAt: Date?
    public var scopes: [String]
    public var savedAt: Date

    public init(accessToken: String, refreshToken: String, tokenType: String, expiresAt: Date,
                earliestRefreshAt: Date? = nil, scopes: [String], savedAt: Date) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.tokenType = tokenType
        self.expiresAt = expiresAt
        self.earliestRefreshAt = earliestRefreshAt
        self.scopes = scopes
        self.savedAt = savedAt
    }

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case tokenType = "token_type"
        case expiresAt = "expires_at"
        case earliestRefreshAt = "earliest_refresh_at"
        case scopes
        case savedAt = "saved_at"
    }

    public var description: String {
        "ChatGPTTokens(accessToken: <redacted>, refreshToken: <redacted>, tokenType: \(tokenType), "
            + "expiresAt: \(expiresAt), scopes: \(scopes))"
    }
    public var debugDescription: String { description }
}

/// One signed-in ChatGPT account, keyed by `subject` in the credentials file.
public struct ChatGPTAccount: Codable, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public var subject: String
    public var issuer: String
    public var clientId: String
    public var email: String?
    public var idToken: String?
    public var tokens: ChatGPTTokens?
    /// ChatGPT plan type from the ID token; absent in files saved before it was stored.
    public var plan: String?

    public init(subject: String, issuer: String, clientId: String, email: String? = nil,
                idToken: String? = nil, tokens: ChatGPTTokens? = nil, plan: String? = nil) {
        self.subject = subject
        self.issuer = issuer
        self.clientId = clientId
        self.email = email
        self.idToken = idToken
        self.tokens = tokens
        self.plan = plan
    }

    enum CodingKeys: String, CodingKey {
        case subject, issuer, plan
        case clientId = "client_id"
        case email
        case idToken = "id_token"
        case tokens
    }

    /// True when the granted scopes include direct plan usage.
    public var planUsageEnabled: Bool { tokens?.scopes.contains("chatgpt.tokens.use.direct") == true }

    public var description: String {
        "ChatGPTAccount(subject: \(subject), issuer: \(issuer), clientId: \(clientId), "
            + "email: \(email == nil ? "nil" : "<redacted>"), idToken: \(idToken == nil ? "nil" : "<redacted>"), "
            + "tokens: \(tokens.map { $0.description } ?? "nil"))"
    }
    public var debugDescription: String { description }
}

/// Contents of `chatgpt.json`.
public struct ChatGPTCredentials: Codable, Sendable, Equatable {
    public var hostId: String
    public var selectedSubject: String?
    public var accounts: [String: ChatGPTAccount]
    public var model: String?

    public init(hostId: String, selectedSubject: String? = nil,
                accounts: [String: ChatGPTAccount] = [:], model: String? = nil) {
        self.hostId = hostId
        self.selectedSubject = selectedSubject
        self.accounts = accounts
        self.model = model
    }

    enum CodingKeys: String, CodingKey {
        case hostId = "host_id"
        case selectedSubject = "selected_subject"
        case accounts, model
    }

    static func mintHostId() -> String { "urn:uuid:" + UUID().uuidString.lowercased() }
}
