import Foundation

/// The ChatGPT/OpenAI URLs the sign-in and Responses clients talk to.
public struct ChatGPTEndpoints: Sendable {
    public var issuer: URL
    public var authorize: URL
    public var token: URL
    public var openIDConfiguration: URL
    public var jwks: URL
    public var apiBase: URL
    public var resource: URL

    public static let production = ChatGPTEndpoints(
        issuer: URL(string: "https://auth.openai.com")!,
        authorize: URL(string: "https://auth.openai.com/api/accounts/authorize")!,
        token: URL(string: "https://auth.openai.com/api/accounts/oauth/token")!,
        openIDConfiguration: URL(string: "https://auth.openai.com/.well-known/openid-configuration")!,
        jwks: URL(string: "https://auth.openai.com/.well-known/jwks.json")!,
        apiBase: URL(string: "https://api.openai.com/v1")!,
        resource: URL(string: "https://api.openai.com/v1")!
    )

    /// Every endpoint on a mock server at `base`, with the production paths.
    /// The issuer is `base` itself.
    public static func local(_ base: URL) -> ChatGPTEndpoints {
        func at(_ path: String) -> URL { base.appendingPathComponent(path) }
        return ChatGPTEndpoints(
            issuer: base,
            authorize: at("api/accounts/authorize"),
            token: at("api/accounts/oauth/token"),
            openIDConfiguration: at(".well-known/openid-configuration"),
            jwks: at(".well-known/jwks.json"),
            apiBase: at("v1"),
            resource: at("v1")
        )
    }
}
