import Foundation
@preconcurrency import NIOCore
@preconcurrency import NIOPosix
@preconcurrency import NIOHTTP1
import NIOConcurrencyHelpers
import OpenAIResponses

/// A scripted HTTP server on `127.0.0.1` (ephemeral port) standing in for
/// OpenAI's sign-in, JWKS and Responses endpoints in tests. Each route plays
/// its responses in order and repeats the last; an unscripted route answers
/// 404. Every request is recorded.
public final class OpenAIMockServer: Sendable {
    private struct Route {
        var responses: [MockResponse]
        var next = 0
    }
    private struct State {
        var routes: [String: Route] = [:]
        var recorded: [RecordedRequest] = []
        var children: [ObjectIdentifier: Channel] = [:]
        var stopped = false
    }

    private let state = NIOLockedValueBox(State())
    private let serverChannel: Channel
    public let baseURL: URL

    private init(serverChannel: Channel, port: Int) {
        self.serverChannel = serverChannel
        self.baseURL = URL(string: "http://127.0.0.1:\(port)")!
    }

    public static func start() async throws -> OpenAIMockServer {
        // The handler needs the server, the server needs the bound channel:
        // route through a box filled once the server exists.
        let box = NIOLockedValueBox<OpenAIMockServer?>(nil)
        let bootstrap = ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(ChannelOptions.backlog, value: 64)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    let handler = MockHandler(server: { box.withLockedValue { $0 } })
                    try channel.pipeline.syncOperations.configureHTTPServerPipeline()
                    try channel.pipeline.syncOperations.addHandler(handler)
                }
            }
        let channel = try await bootstrap.bind(host: "127.0.0.1", port: 0).get()
        let server = OpenAIMockServer(serverChannel: channel, port: channel.localAddress?.port ?? 0)
        box.withLockedValue { $0 = server }
        return server
    }

    /// Scripts `method path`. Replaces any earlier script for that route.
    public func on(_ method: String, _ path: String, _ responses: MockResponse...) {
        state.withLockedValue { $0.routes[Self.key(method, path)] = Route(responses: responses) }
    }

    /// Every request received for `path` (any method), oldest first.
    public func requests(_ path: String) -> [RecordedRequest] {
        state.withLockedValue { $0.recorded.filter { $0.path == path } }
    }

    /// Stops listening and closes every open connection, hung ones included.
    public func stop() async {
        let children = state.withLockedValue { s -> [Channel] in
            s.stopped = true
            return Array(s.children.values)
        }
        try? await serverChannel.close()
        for c in children { try? await c.close() }
    }

    // MARK: used by the handler

    fileprivate static func key(_ method: String, _ path: String) -> String { "\(method.uppercased()) \(path)" }

    fileprivate func register(_ channel: Channel) -> Bool {
        state.withLockedValue { s in
            guard !s.stopped else { return false }
            s.children[ObjectIdentifier(channel)] = channel
            return true
        }
    }

    fileprivate func unregister(_ channel: Channel) {
        state.withLockedValue { _ = $0.children.removeValue(forKey: ObjectIdentifier(channel)) }
    }

    fileprivate func respond(to request: RecordedRequest) -> MockResponse {
        state.withLockedValue { s in
            s.recorded.append(request)
            let k = Self.key(request.method, request.path)
            guard var route = s.routes[k], !route.responses.isEmpty else {
                return .text(status: 404, "no mock route for \(k)")
            }
            let response = route.responses[min(route.next, route.responses.count - 1)]
            route.next += 1
            s.routes[k] = route
            return response
        }
    }
}

private final class MockHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    private let server: @Sendable () -> OpenAIMockServer?
    private var head: HTTPRequestHead?
    private var body = Data()
    private var registered = false

    init(server: @escaping @Sendable () -> OpenAIMockServer?) { self.server = server }

    func channelActive(context: ChannelHandlerContext) {
        if let s = server(), s.register(context.channel) {
            registered = true
        } else {
            context.close(promise: nil)
        }
        context.fireChannelActive()
    }

    func channelInactive(context: ChannelHandlerContext) {
        if registered { server()?.unregister(context.channel) }
        context.fireChannelInactive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let h):
            head = h
            body = Data()
        case .body(let buf):
            body.append(contentsOf: buf.readableBytesView)
        case .end:
            guard let head, let server = server() else { return }
            self.head = nil
            let request = Self.record(head, body: body)
            handle(server.respond(to: request), keepAlive: head.isKeepAlive, context: context)
        }
    }

    private static func record(_ head: HTTPRequestHead, body: Data) -> RecordedRequest {
        let parts = head.uri.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let path = String(parts[0]).removingPercentEncoding ?? String(parts[0])
        let query = parts.count > 1 ? RecordedRequest.parseURLEncoded(String(parts[1])) : [:]
        var headers: [String: String] = [:]
        for (name, value) in head.headers { headers[name.lowercased()] = value }
        return RecordedRequest(method: head.method.rawValue, path: path, query: query, headers: headers, body: body)
    }

    private func handle(_ response: MockResponse, keepAlive: Bool, context: ChannelHandlerContext) {
        switch response {
        case .json(let status, let value, let extra):
            let data = (try? JSONEncoder().encode(value)) ?? Data()
            var headers = extra
            if headers.keys.allSatisfy({ $0.lowercased() != "content-type" }) {
                headers["Content-Type"] = "application/json"
            }
            sendFull(status: status, headers: headers, body: data, keepAlive: keepAlive, context: context)
        case .text(let status, let text):
            sendFull(status: status, headers: ["Content-Type": "text/plain; charset=utf-8"],
                     body: Data(text.utf8), keepAlive: keepAlive, context: context)
        case .redirect(let to):
            sendFull(status: 302, headers: ["Location": to], body: Data(), keepAlive: keepAlive, context: context)
        case .hang:
            break
        case .sse(let payloads, let chunkSize, let delayMs, let terminate):
            var h = HTTPHeaders()
            h.add(name: "Content-Type", value: "text/event-stream")
            h.add(name: "Cache-Control", value: "no-cache")
            h.add(name: "Connection", value: "close")
            let chunks = SSE.chunks(payloads, chunkSize: chunkSize)
            if terminate {
                h.add(name: "Transfer-Encoding", value: "chunked")
            } else {
                // A chunked stream cut short reads as a clean EOF to URLSession;
                // promising more bytes than we send makes the cut an error.
                h.add(name: "Content-Length", value: String(chunks.reduce(0) { $0 + $1.count } + 1024))
            }
            context.write(wrapOutboundOut(.head(HTTPResponseHead(version: .http1_1, status: .ok, headers: h))), promise: nil)
            context.flush()
            streamNext(chunks, index: 0, delayMs: delayMs, terminate: terminate, context: context)
        }
    }

    private func streamNext(_ chunks: [[UInt8]], index: Int, delayMs: Int, terminate: Bool,
                            context: ChannelHandlerContext) {
        guard context.channel.isActive else { return }
        if index >= chunks.count {
            if terminate {
                context.writeAndFlush(wrapOutboundOut(.end(nil))).whenComplete { _ in context.close(promise: nil) }
            } else {
                // Give the client time to read what was written before the drop;
                // closing at once can surface the error ahead of the bytes.
                context.eventLoop.scheduleTask(in: .milliseconds(100)) { context.close(promise: nil) }
            }
            return
        }
        var buf = context.channel.allocator.buffer(capacity: chunks[index].count)
        buf.writeBytes(chunks[index])
        context.writeAndFlush(wrapOutboundOut(.body(.byteBuffer(buf))), promise: nil)
        let next = { [self] in
            streamNext(chunks, index: index + 1, delayMs: delayMs, terminate: terminate, context: context)
        }
        if delayMs > 0 {
            context.eventLoop.scheduleTask(in: .milliseconds(Int64(delayMs))) { next() }
        } else {
            // Hop through the event loop: a recursive call overflows the stack
            // on a long stream written in 1-byte chunks.
            context.eventLoop.execute { next() }
        }
    }

    private func sendFull(status: Int, headers: [String: String], body: Data, keepAlive: Bool,
                          context: ChannelHandlerContext) {
        var h = HTTPHeaders()
        for (k, v) in headers { h.add(name: k, value: v) }
        h.replaceOrAdd(name: "Content-Length", value: String(body.count))
        if !keepAlive { h.replaceOrAdd(name: "Connection", value: "close") }
        let head = HTTPResponseHead(version: .http1_1, status: HTTPResponseStatus(statusCode: status), headers: h)
        context.write(wrapOutboundOut(.head(head)), promise: nil)
        if !body.isEmpty {
            var buf = context.channel.allocator.buffer(capacity: body.count)
            buf.writeBytes(body)
            context.write(wrapOutboundOut(.body(.byteBuffer(buf))), promise: nil)
        }
        context.writeAndFlush(wrapOutboundOut(.end(nil))).whenComplete { _ in
            if !keepAlive { context.close(promise: nil) }
        }
    }
}
