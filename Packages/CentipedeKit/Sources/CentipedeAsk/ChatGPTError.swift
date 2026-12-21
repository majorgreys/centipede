import Foundation

/// Failures of the ChatGPT sign-in and Responses clients. Payloads are fixed
/// reasons or status codes, never token or body content.
public enum ChatGPTError: Error, Equatable, Sendable {
    case notSignedIn
    case planUsageDisabled
    case accessDenied
    /// The authorize callback carried an `error` other than `access_denied`
    /// (its code only, never the description).
    case authorizationFailed(code: String)
    case clientIdMismatch
    case registrationIncomplete
    /// Fixed reason: "signature", "issuer", "audience", "expired", "nonce",
    /// "alg", "kid", "subject" (or "format" for a malformed token).
    case invalidIDToken(String)
    case accountMismatch
    case signInTimedOut
    case cancelled
    case refreshTerminal(String)
    case invalidClient
    case network
    case server(Int)
    case api(status: Int, code: String?, param: String?, requestId: String?)
    case admission(Int)
    case streamFailed(code: String?)
    case streamIncomplete
    case streamInterrupted
    case invalidStream
    /// A 2xx reply whose body isn't the expected JSON.
    case invalidResponse
}
