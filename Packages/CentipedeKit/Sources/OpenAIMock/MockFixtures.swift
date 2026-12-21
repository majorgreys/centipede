import Foundation
import CentipedeCore
import Security
import OpenAIResponses

/// Canned OAuth material for tests: signing keys, ID tokens, token
/// responses and the OpenID configuration document.
public enum MockFixtures {
    /// A fresh 2048-bit RSA key and its public JWK (`kty`, `n`, `e`, `alg`,
    /// `use`, `kid`). Key generation is slow; tests can cache the result.
    public static func rsaKeyPair(kid: String = "test-key") -> (privateKey: SecKey, jwk: [String: String]) {
        let attrs: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048]
        var error: Unmanaged<CFError>?
        guard let priv = SecKeyCreateRandomKey(attrs as CFDictionary, &error),
              let pub = SecKeyCopyPublicKey(priv),
              let der = SecKeyCopyExternalRepresentation(pub, &error) as Data?,
              let (n, e) = parsePKCS1(der) else {
            fatalError("RSA key generation failed: \(error?.takeRetainedValue().localizedDescription ?? "unknown")")
        }
        let jwk = ["kty": "RSA", "n": base64URL(n), "e": base64URL(e),
                   "alg": "RS256", "use": "sig", "kid": kid]
        return (priv, jwk)
    }

    /// Rebuilds the public key from a JWK made by `rsaKeyPair`.
    public static func publicKey(fromJWK jwk: [String: String]) -> SecKey? {
        guard let n = jwk["n"].flatMap(base64URLDecode), let e = jwk["e"].flatMap(base64URLDecode) else { return nil }
        var body = derInteger(n)
        body.append(derInteger(e))
        let der = derWrap(0x30, body)
        let attrs: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
        return SecKeyCreateWithData(der as CFData, attrs as CFDictionary, nil)
    }

    /// A compact RS256 JWT with `kid` in the header and `claims` as payload.
    public static func idToken(signedWith key: SecKey, kid: String, claims: [String: JSONValue]) -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        let header = JSONValue.object(["alg": .string("RS256"), "typ": .string("JWT"), "kid": .string(kid)])
        let input = base64URL((try? enc.encode(header)) ?? Data()) + "."
            + base64URL((try? enc.encode(JSONValue.object(claims))) ?? Data())
        var error: Unmanaged<CFError>?
        guard let sig = SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256,
                                              Data(input.utf8) as CFData, &error) as Data? else {
            fatalError("signing failed: \(error?.takeRetainedValue().localizedDescription ?? "unknown")")
        }
        return input + "." + base64URL(sig)
    }

    /// The JSON body of a successful token endpoint reply.
    public static func tokenResponse(
        accessToken: String = "at_test",
        refreshToken: String = "rt_test",
        idToken: String?,
        expiresIn: Int = 3600,
        scope: String = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct",
        earliestRefreshAt: Int? = nil
    ) -> JSONValue {
        var o: [String: JSONValue] = [
            "access_token": .string(accessToken),
            "refresh_token": .string(refreshToken),
            "token_type": .string("Bearer"),
            "expires_in": .number(Double(expiresIn)),
            "scope": .string(scope),
        ]
        if let idToken { o["id_token"] = .string(idToken) }
        if let earliestRefreshAt { o["earliest_refresh_at"] = .number(Double(earliestRefreshAt)) }
        return .object(o)
    }

    /// The OpenID configuration document for a mock at `base`, with the
    /// paths `ChatGPTEndpoints.local(base)` uses.
    public static func openIDConfiguration(base: URL) -> JSONValue {
        func at(_ path: String) -> JSONValue { .string(base.appendingPathComponent(path).absoluteString) }
        return .object([
            "issuer": .string(base.absoluteString),
            "authorization_endpoint": at("api/accounts/authorize"),
            "token_endpoint": at("api/accounts/oauth/token"),
            "jwks_uri": at(".well-known/jwks.json"),
            "revocation_endpoint": at("api/accounts/oauth/revoke"),
        ])
    }

    // MARK: encoding helpers

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func base64URLDecode(_ s: String) -> Data? {
        var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        return Data(base64Encoded: b)
    }

    /// Reads `SEQUENCE { INTEGER n, INTEGER e }`; leading zero bytes are dropped.
    private static func parsePKCS1(_ der: Data) -> (Data, Data)? {
        let b = [UInt8](der)
        var i = 0
        func length() -> Int? {
            guard i < b.count else { return nil }
            let first = Int(b[i]); i += 1
            if first < 0x80 { return first }
            let n = first & 0x7f
            guard n > 0, n <= 4, i + n <= b.count else { return nil }
            var v = 0
            for _ in 0..<n { v = (v << 8) | Int(b[i]); i += 1 }
            return v
        }
        func integer() -> Data? {
            guard i < b.count, b[i] == 0x02 else { return nil }
            i += 1
            guard let len = length(), i + len <= b.count else { return nil }
            let slice = b[i..<(i + len)]
            i += len
            return Data(slice.drop(while: { $0 == 0 }))
        }
        guard i < b.count, b[i] == 0x30 else { return nil }
        i += 1
        guard length() != nil, let n = integer(), let e = integer() else { return nil }
        return (n, e)
    }

    private static func derLength(_ n: Int) -> [UInt8] {
        if n < 0x80 { return [UInt8(n)] }
        var bytes: [UInt8] = []
        var v = n
        while v > 0 { bytes.insert(UInt8(v & 0xff), at: 0); v >>= 8 }
        return [0x80 | UInt8(bytes.count)] + bytes
    }

    private static func derWrap(_ tag: UInt8, _ body: Data) -> Data {
        Data([tag] + derLength(body.count)) + body
    }

    private static func derInteger(_ value: Data) -> Data {
        var v = [UInt8](value.drop(while: { $0 == 0 }))
        if v.isEmpty { v = [0] }
        if v[0] & 0x80 != 0 { v.insert(0, at: 0) }
        return derWrap(0x02, Data(v))
    }
}
