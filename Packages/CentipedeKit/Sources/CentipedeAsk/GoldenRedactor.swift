import Foundation

/// Scrubs a recorded SSE stream so it can be committed as a golden file:
/// secrets, `encrypted_content`, email addresses and identifiers are replaced.
/// Identifiers (`id`, `call_id`, `item_id`) get stable placeholders (`<id-1>`,
/// ...) in order of first appearance, so the same id reads the same in every
/// frame.
public enum GoldenRedactor {
    public static func redact(sse: String, secrets: [String]) -> String {
        var text = sse
        for secret in secrets.filter({ !$0.isEmpty }).sorted(by: { $0.count > $1.count }) {
            text = text.replacingOccurrences(of: secret, with: "<secret>")
        }
        text = replace(#""encrypted_content"\s*:\s*"[^"]*""#, in: text) { _ in #""encrypted_content":"<redacted>""# }
        var ids: [String: Int] = [:]
        text = replace(#""(id|call_id|item_id)"\s*:\s*"([^"]*)""#, in: text) { groups in
            let value = groups[2]
            let n = ids[value] ?? { ids[value] = ids.count + 1; return ids.count }()
            return "\"\(groups[1])\":\"<id-\(n)>\""
        }
        text = replace(#"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#, in: text) { _ in "<email>" }
        return text
    }

    private static func replace(_ pattern: String, in text: String,
                                with transform: ([String]) -> String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = text as NSString
        var out = ""
        var last = 0
        for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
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
