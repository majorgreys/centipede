import Foundation

/// Shared JSON coding for the hub contract: sorted keys and unescaped
/// slashes, matching the CLI's `printJSON` output byte for byte. Models carry
/// explicit snake_case `CodingKeys`, so no key strategy is applied here.
public enum HubJSON {
    public static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }

    public static var decoder: JSONDecoder { JSONDecoder() }
}

extension KeyedEncodingContainer {
    /// Encode `value`, or an explicit JSON `null` when nil. Synthesized
    /// Codable omits nil optionals; a few of today's shapes emit `null`
    /// (CLI `NSNull()`), so those models encode by hand with this.
    mutating func encodeExplicitNull<T: Encodable>(_ value: T?, forKey key: Key) throws {
        if let value { try encode(value, forKey: key) } else { try encodeNil(forKey: key) }
    }
}
