import Foundation
import Darwin
@testable import CentipedeHub

/// Blocking POSIX-socket clients so tests control every header byte (Host,
/// Origin, OPTIONS) — URLSession would rewrite or refuse some of them.
enum RawSocket {
    struct SocketError: Error, CustomStringConvertible {
        let description: String
        init(_ d: String) { description = "\(d) (errno \(errno): \(String(cString: strerror(errno))))" }
    }

    /// TCP connect to `ip:port` (IPv4). `rcvBuf` shrinks the receive buffer
    /// before connecting (a small window makes a non-reading peer back up fast).
    static func connect(ip: String = "127.0.0.1", port: Int, rcvBuf: Int32? = nil, timeout: Int = 10) throws -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError("socket") }
        var tv = timeval(tv_sec: timeout, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        if var rb = rcvBuf { setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rb, socklen_t(MemoryLayout<Int32>.size)) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        inet_pton(AF_INET, ip, &addr.sin_addr)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard rc == 0 else { let e = SocketError("connect \(ip):\(port)"); close(fd); throw e }
        return fd
    }

    /// A listening socket on `<ip>:0`; returns (fd, port).
    static func listenEphemeral(ip: String = "127.0.0.1") throws -> (Int32, Int) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError("socket") }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        inet_pton(AF_INET, ip, &addr.sin_addr)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard rc == 0, listen(fd, 4) == 0 else { close(fd); throw SocketError("bind/listen") }
        var out = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &out) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        return (fd, Int(UInt16(bigEndian: out.sin_port)))
    }

    static func sendAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { buf in
            var off = 0
            while off < buf.count {
                let n = send(fd, buf.baseAddress! + off, buf.count - off, 0)
                if n < 0 { if errno == EINTR { continue }; throw SocketError("send") }
                off += n
            }
        }
    }

    /// Reads exactly `n` bytes; nil on EOF before any byte.
    static func readExactly(_ fd: Int32, _ n: Int) throws -> Data? {
        var out = Data()
        var buf = [UInt8](repeating: 0, count: max(n, 1))
        while out.count < n {
            let r = recv(fd, &buf, n - out.count, 0)
            if r == 0 { if out.isEmpty { return nil }; throw SocketError("short read") }
            if r < 0 { if errno == EINTR { continue }; throw SocketError("recv") }
            out.append(contentsOf: buf[0..<r])
        }
        return out
    }

    static func readToEOF(_ fd: Int32) throws -> Data {
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 65536)
        while true {
            let r = recv(fd, &buf, buf.count, 0)
            if r == 0 { return out }
            if r < 0 {
                if errno == EINTR { continue }
                if errno == ECONNRESET { return out }
                throw SocketError("recv")
            }
            out.append(contentsOf: buf[0..<r])
        }
    }

    /// Reads up to and including the blank line ending an HTTP head, byte by
    /// byte so nothing after it is consumed.
    static func readHead(_ fd: Int32) throws -> String {
        var head = Data()
        let end = Data("\r\n\r\n".utf8)
        while !head.suffix(4).elementsEqual(end) {
            guard let b = try readExactly(fd, 1) else { throw SocketError("EOF in head") }
            head.append(b)
        }
        return String(decoding: head, as: UTF8.self)
    }
}

/// Runs blocking socket work off the cooperative pool.
func blocking<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { cont in
        DispatchQueue.global().async { cont.resume(with: Result { try work() }) }
    }
}

struct RawResponse {
    let status: Int
    let headers: [(String, String)]
    let body: Data

    func header(_ name: String) -> String? {
        headers.first { $0.0.lowercased() == name.lowercased() }?.1
    }

    var json: [String: Any]? { try? JSONSerialization.jsonObject(with: body) as? [String: Any] }
    var errorCode: String? { (json?["error"] as? [String: Any])?["code"] as? String }
    var bodyString: String { String(decoding: body, as: UTF8.self) }
}

/// One HTTP/1.1 request with `Connection: close`. `host` nil omits the Host
/// header; the default is `127.0.0.1:<port>`.
func rawHTTP(port: Int, _ method: String, _ path: String, host: String?? = .none,
             headers: [(String, String)] = [], body: Data? = nil) async throws -> RawResponse {
    try await blocking {
        let fd = try RawSocket.connect(port: port)
        defer { close(fd) }
        var req = "\(method) \(path) HTTP/1.1\r\n"
        switch host {
        case .none: req += "Host: 127.0.0.1:\(port)\r\n"
        case .some(.none): break
        case .some(.some(let h)): req += "Host: \(h)\r\n"
        }
        for (k, v) in headers { req += "\(k): \(v)\r\n" }
        if let body { req += "Content-Type: application/json\r\nContent-Length: \(body.count)\r\n" }
        req += "Connection: close\r\n\r\n"
        var data = Data(req.utf8)
        if let body { data.append(body) }
        try RawSocket.sendAll(fd, data)
        return try parseResponse(try RawSocket.readToEOF(fd))
    }
}

func parseResponse(_ raw: Data) throws -> RawResponse {
    guard let sep = raw.range(of: Data("\r\n\r\n".utf8)) else { throw RawSocket.SocketError("no head in \(raw.count) bytes") }
    let head = String(decoding: raw[..<sep.lowerBound], as: UTF8.self)
    var lines = head.components(separatedBy: "\r\n")
    let statusLine = lines.removeFirst().split(separator: " ")
    let status = Int(statusLine[1]) ?? -1
    let headers = lines.compactMap { line -> (String, String)? in
        guard let c = line.firstIndex(of: ":") else { return nil }
        return (String(line[..<c]), line[line.index(after: c)...].trimmingCharacters(in: .whitespaces))
    }
    return RawResponse(status: status, headers: headers, body: Data(raw[sep.upperBound...]))
}

/// A minimal WebSocket client: handshake, then read server frames.
final class RawWebSocket: @unchecked Sendable {
    let fd: Int32
    let handshakeStatus: Int

    init(port: Int, token: String?, extraHeaders: [(String, String)] = [], rcvBuf: Int32? = nil) throws {
        fd = try RawSocket.connect(port: port, rcvBuf: rcvBuf)
        let key = Data((0..<16).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
        var req = "GET /v1/events HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
        req += "Sec-WebSocket-Key: \(key)\r\nSec-WebSocket-Version: 13\r\n"
        if let token { req += "Authorization: Bearer \(token)\r\n" }
        for (k, v) in extraHeaders { req += "\(k): \(v)\r\n" }
        req += "\r\n"
        try RawSocket.sendAll(fd, Data(req.utf8))
        let head = try RawSocket.readHead(fd)
        handshakeStatus = Int(head.split(separator: " ")[1]) ?? -1
    }

    deinit { close(fd) }

    /// Next text/binary frame payload (pings are skipped); nil on EOF or close.
    func readMessage() throws -> Data? {
        while true {
            guard let h = try RawSocket.readExactly(fd, 2) else { return nil }
            let opcode = h[0] & 0x0F
            var len = Int(h[1] & 0x7F)
            if len == 126 {
                guard let e = try RawSocket.readExactly(fd, 2) else { return nil }
                len = Int(e[0]) << 8 | Int(e[1])
            } else if len == 127 {
                guard let e = try RawSocket.readExactly(fd, 8) else { return nil }
                len = e.reduce(0) { $0 << 8 | Int($1) }
            }
            let payload = len == 0 ? Data() : (try RawSocket.readExactly(fd, len) ?? Data())
            switch opcode {
            case 0x1, 0x2: return payload
            case 0x8: return nil
            default: continue
            }
        }
    }

    func readEvent() throws -> HubEvent? {
        guard let m = try readMessage() else { return nil }
        return try HubJSON.decoder.decode(HubEvent.self, from: m)
    }

    /// Reads and discards until the server closes the connection.
    func drainUntilClosed() throws { _ = try RawSocket.readToEOF(fd) }
}
