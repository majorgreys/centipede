import Foundation

/// Everything one sign-in attempt sends to the authorize endpoint.
public struct AuthorizationRequest: Sendable {
    public static let newRegistrationClientId = "dynamic_agent_client"
    public static let agentName = "Centipede"
    public static let scopes = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"

    public var clientId: String
    public var isNewRegistration: Bool
    /// Adds `prompt=consent`: only when the user turns plan usage back on
    /// after declining it, never on an ordinary sign-in.
    public var forceConsent: Bool
    public var state: String
    public var nonce: String
    public var pkce: PKCE
    public var redirectURI: URL

    public init(clientId: String, isNewRegistration: Bool, forceConsent: Bool = false, state: String? = nil,
                nonce: String? = nil, pkce: PKCE = .make(), redirectURI: URL) {
        self.clientId = clientId
        self.isNewRegistration = isNewRegistration
        self.forceConsent = forceConsent
        self.state = state ?? PKCE.randomToken()
        self.nonce = nonce ?? PKCE.randomToken()
        self.pkce = pkce
        self.redirectURI = redirectURI
    }

    public func url(endpoints: ChatGPTEndpoints, hostId: String, idTokenHint: String?, loginHint: String?) -> URL {
        var items: [(String, String)] = [("client_id", clientId)]
        if isNewRegistration {
            items.append(("agent_name_hint", Self.agentName))
        }
        items.append(("ext_agent_host_id", hostId))
        items += [
            ("response_type", "code"),
            ("redirect_uri", redirectURI.absoluteString),
            ("scope", Self.scopes),
            ("resource", endpoints.resource.absoluteString),
            ("state", state),
            ("nonce", nonce),
            ("code_challenge_method", "S256"),
            ("code_challenge", pkce.challenge),
        ]
        // OAuth `prompt` (not `force_reconsent`, which waits on OpenAI's rollout).
        if forceConsent { items.append(("prompt", "consent")) }
        if !isNewRegistration {
            if let idTokenHint { items.append(("id_token_hint", idTokenHint)) }
            if let loginHint { items.append(("login_hint", loginHint)) }
        }
        var components = URLComponents(url: endpoints.authorize, resolvingAgainstBaseURL: false)!
        components.percentEncodedQuery = items.map { "\(Self.encode($0.0))=\(Self.encode($0.1))" }.joined(separator: "&")
        return components.url!
    }

    /// Percent-encodes everything but RFC 3986 unreserved characters.
    static func encode(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: unreserved) ?? s
    }

    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
}
