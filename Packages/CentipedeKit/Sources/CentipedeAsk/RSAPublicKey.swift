import Foundation
import Security

/// RSA public keys from JWK `n`/`e`, via PKCS#1 DER and Security.framework.
enum RSAPublicKey {
    static func base64URLDecode(_ s: String) -> Data? {
        var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        return Data(base64Encoded: b)
    }

    static func secKey(modulus n: Data, exponent e: Data) -> SecKey? {
        var body = derInteger(n)
        body.append(derInteger(e))
        let der = derWrap(0x30, body)
        let attrs: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
        return SecKeyCreateWithData(der as CFData, attrs as CFDictionary, nil)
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

    /// Unsigned big-endian integer; a 0x00 prefix keeps the high bit from
    /// reading as a sign.
    private static func derInteger(_ value: Data) -> Data {
        var v = [UInt8](value.drop(while: { $0 == 0 }))
        if v.isEmpty { v = [0] }
        if v[0] & 0x80 != 0 { v.insert(0, at: 0) }
        return derWrap(0x02, Data(v))
    }
}
