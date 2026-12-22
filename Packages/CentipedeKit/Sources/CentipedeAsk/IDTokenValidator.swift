import Foundation
import CentipedeCore
import Security
import OpenAIResponses

public struct IDTokenClaims: Sendable, Equatable {
    public var subject: String
    public var email: String?
    public var issuer: String
    public var expiresAt: Date
    /// ChatGPT plan, from `https://api.openai.com/auth` → `chatgpt_plan_type`.
    public var plan: String?

    public init(subject: String, email: String?, issuer: String, expiresAt: Date, plan: String? = nil) {
        self.subject = subject
        self.email = email
        self.issuer = issuer
        self.expiresAt = expiresAt
        self.plan = plan
    }
}

/// Checks an OpenAI ID token: RS256 signature against the issuer's JWKS,
/// issuer, audience, expiry (5 s leeway) and nonce. Failures carry fixed
/// reasons, never token content.
public final class IDTokenValidator: @unchecked Sendable {
    private let endpoints: ChatGPTEndpoints
    private let http: any HTTPSending
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var keys: [JSONValue] = []
    private var fetched = false

    private static let leeway: TimeInterval = 5

    public init(endpoints: ChatGPTEndpoints, http: any HTTPSending,
                now: @Sendable @escaping () -> Date = Date.init) {
        self.endpoints = endpoints
        self.http = http
        self.now = now
    }

    public func validate(_ idToken: String, clientId: String, nonce: String) async throws -> IDTokenClaims {
        let parts = idToken.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let headerData = RSAPublicKey.base64URLDecode(String(parts[0])),
              let payloadData = RSAPublicKey.base64URLDecode(String(parts[1])),
              let signature = RSAPublicKey.base64URLDecode(String(parts[2])),
              let header = try? JSONDecoder().decode(JSONValue.self, from: headerData),
              let payload = try? JSONDecoder().decode(JSONValue.self, from: payloadData)
        else { throw ChatGPTError.invalidIDToken("format") }

        guard header["alg"]?.stringValue == "RS256" else { throw ChatGPTError.invalidIDToken("alg") }
        guard let kid = header["kid"]?.stringValue else { throw ChatGPTError.invalidIDToken("kid") }

        let key = try await publicKey(kid: kid)
        let signed = Data("\(parts[0]).\(parts[1])".utf8)
        guard SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256,
                                    signed as CFData, signature as CFData, nil)
        else { throw ChatGPTError.invalidIDToken("signature") }

        func trimmed(_ s: String) -> String { s.hasSuffix("/") ? String(s.dropLast()) : s }
        guard let iss = payload["iss"]?.stringValue,
              trimmed(iss) == trimmed(endpoints.issuer.absoluteString)
        else { throw ChatGPTError.invalidIDToken("issuer") }

        guard Self.audienceMatches(payload["aud"], clientId) else { throw ChatGPTError.invalidIDToken("audience") }

        guard case .number(let exp)? = payload["exp"] else { throw ChatGPTError.invalidIDToken("expired") }
        let expiresAt = Date(timeIntervalSince1970: exp)
        guard now() <= expiresAt.addingTimeInterval(Self.leeway) else { throw ChatGPTError.invalidIDToken("expired") }

        guard payload["nonce"]?.stringValue == nonce else { throw ChatGPTError.invalidIDToken("nonce") }
        guard let sub = payload["sub"]?.stringValue, !sub.isEmpty else { throw ChatGPTError.invalidIDToken("subject") }

        let plan = payload["https://api.openai.com/auth"]?["chatgpt_plan_type"]?.stringValue
        return IDTokenClaims(subject: sub, email: payload["email"]?.stringValue, issuer: iss,
                             expiresAt: expiresAt, plan: plan?.isEmpty == false ? plan : nil)
    }

    private static func audienceMatches(_ aud: JSONValue?, _ clientId: String) -> Bool {
        switch aud {
        case .string(let s)?: return s == clientId
        case .array(let a)?: return a.contains { $0.stringValue == clientId }
        default: return false
        }
    }

    // MARK: JWKS

    private func publicKey(kid: String) async throws -> SecKey {
        if let key = lookup(kid: kid) { return key }
        // Unknown kid (keys rotate, or the cache is empty): fetch the JWKS once
        // and look again; a second miss fails.
        try await fetchKeys()
        if let key = lookup(kid: kid) { return key }
        throw ChatGPTError.invalidIDToken("kid")
    }

    private func lookup(kid: String) -> SecKey? {
        let snapshot: [JSONValue] = lock.withLock { keys }
        for jwk in snapshot where jwk["kid"]?.stringValue == kid {
            guard jwk["kty"]?.stringValue == "RSA" else { continue }
            if let alg = jwk["alg"]?.stringValue, alg != "RS256" { continue }
            if let use = jwk["use"]?.stringValue, use != "sig" { continue }
            guard let n = jwk["n"]?.stringValue.flatMap(RSAPublicKey.base64URLDecode),
                  let e = jwk["e"]?.stringValue.flatMap(RSAPublicKey.base64URLDecode),
                  let key = RSAPublicKey.secKey(modulus: n, exponent: e) else { continue }
            return key
        }
        return nil
    }

    private func fetchKeys() async throws {
        var request = URLRequest(url: endpoints.jwks)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await http.send(request)
        guard response.statusCode == 200 else { throw ChatGPTError.server(response.statusCode) }
        guard case .array(let list)? = (try? JSONDecoder().decode(JSONValue.self, from: data))?["keys"]
        else { throw ChatGPTError.invalidIDToken("kid") }
        lock.withLock { keys = list }
    }
}
