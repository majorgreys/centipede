import Foundation

/// Scrubs a recorded SSE stream so it can be committed as a golden file:
/// secrets, `encrypted_content`, email addresses, identifiers and the
/// account-derived echo fields are replaced. String values of any key ending
/// in `id` (`id`, `call_id`, `response_id`, ...) get stable placeholders
/// (`<id-1>`, ...) in order of first appearance, so the same id reads the same
/// in every frame. The text a model replied with is NOT scrubbed: read a
/// recording before committing it.
public enum GoldenRedactor {
    /// Keys whose whole value (string, object, anything) is account-derived.
    private static let wholeValueKeys = ["prompt_cache_key", "safety_identifier", "user", "metadata"]
    private static let emailPattern = #"[A-Za-z0-9._%+\-]+(?:@|\\u0040)[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#
    private static let itemTokenPattern = #"\b(?:resp|msg|fc|rs|call)_[0-9a-f]{20,}\b"#
    private static let jwtPattern = #"eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+"#

    public static func redact(sse: String, secrets: [String]) -> String {
        var text = sse
        for secret in secrets.filter({ !$0.isEmpty }).sorted(by: { $0.count > $1.count }) {
            text = text.replacingOccurrences(of: secret, with: "<secret>")
        }
        for key in wholeValueKeys { text = redactWholeValue(of: key, in: text) }
        text = replace(#""encrypted_content"\s*:\s*"[^"]*""#, in: text) { _ in #""encrypted_content":"<redacted>""# }
        var ids: [String: Int] = [:]
        text = replace(#""([A-Za-z_]*id)"\s*:\s*"([^"]*)""#, in: text) { groups in
            let value = groups[2]
            let n = ids[value] ?? { ids[value] = ids.count + 1; return ids.count }()
            return "\"\(groups[1])\":\"<id-\(n)>\""
        }
        // Item ids also appear as JSON object keys (usage.attribution.items),
        // where the key-based pass above does not see them.
        var items: [String: Int] = [:]
        text = replace(itemTokenPattern, in: text) { groups in
            let n = items[groups[0]] ?? { items[groups[0]] = items.count + 1; return items.count }()
            return "<item-\(n)>"
        }
        return replace(emailPattern, in: text) { _ in "<email>" }
    }

    /// True when `text` still looks like it carries a token, a bearer header or
    /// an email address. Used to refuse writing a recording.
    public static func looksLeaky(_ text: String) -> Bool {
        text.contains("Bearer ") || matches(jwtPattern, text) || matches(emailPattern, text)
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern)
    }

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        regex(pattern).firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// Replaces the value after `"key":` with `"<redacted>"`, skipping a whole
    /// object, array or string value.
    private static func redactWholeValue(of key: String, in text: String) -> String {
        let marker = regex("\"\(key)\"\\s*:\\s*")
        let ns = text as NSString
        var out = Data()
        var last = 0 // UTF-16 offset into `text`
        var cursor = 0
        while let m = marker.firstMatch(in: text, range: NSRange(location: cursor, length: ns.length - cursor)) {
            let valueStart = m.range.location + m.range.length
            let end = Self.valueEnd(in: ns, from: valueStart)
            out.append(Data(ns.substring(with: NSRange(location: last, length: valueStart - last)).utf8))
            out.append(Data("\"<redacted>\"".utf8))
            last = end
            cursor = max(end, valueStart)
            if cursor >= ns.length { break }
        }
        out.append(Data(ns.substring(from: last).utf8))
        return String(decoding: out, as: UTF8.self)
    }

    /// UTF-16 offset just past the JSON value starting at `start`.
    private static func valueEnd(in ns: NSString, from start: Int) -> Int {
        let n = ns.length
        guard start < n else { return n }
        func char(_ i: Int) -> unichar { ns.character(at: i) }
        let open = char(start)
        if open == 0x22 { // string
            var i = start + 1
            while i < n {
                if char(i) == 0x5C { i += 2; continue }
                if char(i) == 0x22 { return i + 1 }
                i += 1
            }
            return n
        }
        if open == 0x7B || open == 0x5B { // { or [
            var depth = 0, i = start
            while i < n {
                let c = char(i)
                if c == 0x22 { i = valueEnd(in: ns, from: i); continue }
                if c == 0x7B || c == 0x5B { depth += 1 }
                if c == 0x7D || c == 0x5D { depth -= 1; if depth == 0 { return i + 1 } }
                i += 1
            }
            return n
        }
        var i = start // number, true, false, null
        while i < n, ![0x2C, 0x7D, 0x5D, 0x20, 0x0A].contains(char(i)) { i += 1 }
        return i
    }

    private static func replace(_ pattern: String, in text: String,
                                with transform: ([String]) -> String) -> String {
        let ns = text as NSString
        var out = ""
        var last = 0
        for m in regex(pattern).matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let groups = (0..<m.numberOfRanges).map { i -> String in
                let r = m.range(at: i)
                return r.location == NSNotFound ? "" : ns.substring(with: r)
            }
            out += transform(groups)
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }
}
