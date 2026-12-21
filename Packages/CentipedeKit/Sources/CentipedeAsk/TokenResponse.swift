import Foundation
import OpenAIResponses

/// A successful reply from the token endpoint (authorization-code exchange
/// or refresh). Never printed.
struct TokenReply: Decodable {
    var accessToken: String
    var refreshToken: String
    var idToken: String?
    var tokenType: String?
    var expiresIn: TimeInterval?
    var scope: String?
    var earliestRefreshAt: TimeInterval?
    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token", refreshToken = "refresh_token", idToken = "id_token"
        case tokenType = "token_type", expiresIn = "expires_in", scope
        case earliestRefreshAt = "earliest_refresh_at"
    }
}

enum TokenEndpoint {
    /// Codes that mean the refresh token can never work again.
    static let terminalRefreshCodes: Set<String> = [
        "invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
        "refresh_token_invalidated", "refresh_token_reused",
    ]

    /// Whole seconds: the credentials file stores ISO 8601 without fractions.
    static func wholeSeconds(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }

    /// The reply of a 2xx response, or the error for any other status.
    /// `terminalCodes` are the error codes that map to `.refreshTerminal`.
    static func parse(data: Data, response: HTTPURLResponse, terminalCodes: Set<String>) throws -> TokenReply {
        let status = response.statusCode
        if (200..<300).contains(status) {
            guard let reply = try? JSONDecoder().decode(TokenReply.self, from: data) else {
                throw ChatGPTError.api(status: status, code: "malformed_response", param: nil, requestId: nil)
            }
            return reply
        }
        if status >= 500 { throw ChatGPTError.server(status) }
        let body = try? JSONDecoder().decode(JSONValue.self, from: data)
        // `{"error":"code"}` or `{"error":{"code":"code"}}`.
        let code = body?["error"]?.stringValue ?? body?["error"]?["code"]?.stringValue
        if let code, terminalCodes.contains(code) { throw ChatGPTError.refreshTerminal(code) }
        if code == "invalid_client" { throw ChatGPTError.invalidClient }
        throw ChatGPTError.api(status: status, code: code, param: body?["param"]?.stringValue,
                               requestId: response.value(forHTTPHeaderField: "x-request-id"))
    }

    /// Stored tokens for a reply received at `now`. `fallbackScopes` apply
    /// when the reply carries no `scope`.
    static func tokens(from reply: TokenReply, now: Date, fallbackScopes: [String]) -> ChatGPTTokens {
        let now = wholeSeconds(now)
        let scopes: [String]
        if let s = reply.scope, !s.isEmpty { scopes = s.split(separator: " ").map(String.init) } else { scopes = fallbackScopes }
        return ChatGPTTokens(
            accessToken: reply.accessToken, refreshToken: reply.refreshToken,
            tokenType: reply.tokenType ?? "Bearer",
            expiresAt: wholeSeconds(now.addingTimeInterval(reply.expiresIn ?? 3600)),
            earliestRefreshAt: reply.earliestRefreshAt.map { wholeSeconds(Date(timeIntervalSince1970: $0)) },
            scopes: scopes, savedAt: now)
    }

    static func formRequest(url: URL, form: [(String, String)]) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.httpBody = Data(form.map { "\(AuthorizationRequest.encode($0.0))=\(AuthorizationRequest.encode($0.1))" }
            .joined(separator: "&").utf8)
        return req
    }
}
