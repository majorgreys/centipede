import Foundation

/// Server-sent-event framing for `MockResponse.sse`.
enum SSE {
    /// The bytes of the stream: `data: <payload>\n\n` per payload.
    static func frames(_ payloads: [String]) -> [UInt8] {
        Array(payloads.map { "data: \($0)\n\n" }.joined().utf8)
    }

    /// The stream split into writes of at most `chunkSize` bytes (one write
    /// when nil or not positive).
    static func chunks(_ payloads: [String], chunkSize: Int?) -> [[UInt8]] {
        let bytes = frames(payloads)
        guard let size = chunkSize, size > 0 else { return bytes.isEmpty ? [] : [bytes] }
        return stride(from: 0, to: bytes.count, by: size).map {
            Array(bytes[$0..<min($0 + size, bytes.count)])
        }
    }
}
