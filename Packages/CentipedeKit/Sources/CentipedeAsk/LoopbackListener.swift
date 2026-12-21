import Foundation
@preconcurrency import NIOCore
@preconcurrency import NIOPosix
@preconcurrency import NIOHTTP1

/// A one-shot HTTP listener on `127.0.0.1` (ephemeral port) that receives the
/// browser's redirect after sign-in. Every request gets a small HTML page;
/// each request to a watched path yields its decoded query.
public final class LoopbackListener: Sendable {
    private struct State {
        var continuations: [String: [AsyncStream<[String: String]>.Continuation]] = [:]
        var children: [ObjectIdentifier: Channel] = [:]
        var closed = false
    }

    private let lock = NSLock()
    private let state = UncheckedBox(State())
    private let serverChannel: Channel
    public let port: Int

    private init(serverChannel: Channel, port: Int) {
        self.serverChannel = serverChannel
        self.port = port
    }

    public static func start() async throws -> LoopbackListener {
        let box = UncheckedBox<LoopbackListener?>(nil)
        let bootstrap = ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(ChannelOptions.backlog, value: 16)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.configureHTTPServerPipeline()
                    try channel.pipeline.syncOperations.addHandler(
                        ListenerHandler(listener: { box.value }))
                }
            }
        let channel = try await bootstrap.bind(host: "127.0.0.1", port: 0).get()
        let listener = LoopbackListener(serverChannel: channel, port: channel.localAddress?.port ?? 0)
        box.value = listener
        return listener
    }

    /// The redirect URI to register: `http://127.0.0.1:<port><path>`.
    public func redirectURI(path: String = "/auth/callback") -> URL {
        URL(string: "http://127.0.0.1:\(port)\(path)")!
    }

    /// The decoded query of every request to `path`, from the moment of this
    /// call. Finishes when the listener closes.
    public func callbacks(path: String = "/auth/callback") -> AsyncStream<[String: String]> {
        AsyncStream(bufferingPolicy: .bufferingNewest(16)) { continuation in
            let alreadyClosed = withState { s -> Bool in
                if s.closed { return true }
                s.continuations[path, default: []].append(continuation)
                return false
            }
            if alreadyClosed { continuation.finish() }
        }
    }

    /// Stops listening, closes every open connection and finishes the streams.
    public func close() async {
        let (children, continuations) = withState { s -> ([Channel], [AsyncStream<[String: String]>.Continuation]) in
            s.closed = true
            let c = Array(s.children.values)
            let k = s.continuations.values.flatMap { $0 }
            s.children = [:]
            s.continuations = [:]
            return (c, k)
        }
        for k in continuations { k.finish() }
        try? await serverChannel.close()
        for c in children { try? await c.close() }
    }

    // MARK: used by the handler

    private func withState<T>(_ body: (inout State) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&state.value)
    }

    fileprivate func register(_ channel: Channel) -> Bool {
        withState { s in
            guard !s.closed else { return false }
            s.children[ObjectIdentifier(channel)] = channel
            return true
        }
    }

    fileprivate func unregister(_ channel: Channel) {
        withState { _ = $0.children.removeValue(forKey: ObjectIdentifier(channel)) }
    }

    fileprivate func deliver(path: String, query: [String: String]) {
        let targets = withState { $0.continuations[path] ?? [] }
        for t in targets { t.yield(query) }
    }

    fileprivate func isWatched(_ path: String) -> Bool {
        withState { $0.continuations[path] != nil }
    }
}

private final class UncheckedBox<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}

private final class ListenerHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    private let listener: @Sendable () -> LoopbackListener?
    private var head: HTTPRequestHead?
    private var registered = false

    init(listener: @escaping @Sendable () -> LoopbackListener?) { self.listener = listener }

    func channelActive(context: ChannelHandlerContext) {
        if let l = listener(), l.register(context.channel) {
            registered = true
        } else {
            context.close(promise: nil)
        }
        context.fireChannelActive()
    }

    func channelInactive(context: ChannelHandlerContext) {
        if registered { listener()?.unregister(context.channel) }
        context.fireChannelInactive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let h):
            head = h
        case .body:
            break
        case .end:
            guard let head, let listener = listener() else { return }
            self.head = nil
            let parts = head.uri.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
            let path = String(parts[0]).removingPercentEncoding ?? String(parts[0])
            let isCallback = listener.isWatched(path)
            if isCallback {
                listener.deliver(path: path, query: parts.count > 1 ? Self.parse(String(parts[1])) : [:])
            }
            respond(isCallback: isCallback, keepAlive: head.isKeepAlive, context: context)
        }
    }

    private func respond(isCallback: Bool, keepAlive: Bool, context: ChannelHandlerContext) {
        let text = isCallback ? "Return to Centipede to finish signing in." : "Not found."
        let html = "<!doctype html><html><head><meta charset=\"utf-8\"><title>Centipede</title></head>"
            + "<body style=\"font-family:-apple-system,sans-serif;text-align:center;margin-top:20vh\">"
            + "<p>\(text)</p></body></html>"
        let body = Array(html.utf8)
        var h = HTTPHeaders()
        h.add(name: "Content-Type", value: "text/html; charset=utf-8")
        h.add(name: "Content-Length", value: String(body.count))
        h.add(name: "Cache-Control", value: "no-store")
        h.add(name: "Referrer-Policy", value: "no-referrer")
        h.add(name: "Connection", value: "close")
        let status: HTTPResponseStatus = isCallback ? .ok : .notFound
        context.write(wrapOutboundOut(.head(HTTPResponseHead(version: .http1_1, status: status, headers: h))), promise: nil)
        var buf = context.channel.allocator.buffer(capacity: body.count)
        buf.writeBytes(body)
        context.write(wrapOutboundOut(.body(.byteBuffer(buf))), promise: nil)
        let bound = NIOLoopBound(context, eventLoop: context.eventLoop)
        context.writeAndFlush(wrapOutboundOut(.end(nil))).whenComplete { _ in bound.value.close(promise: nil) }
    }

    static func parse(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        for pair in text.split(separator: "&", omittingEmptySubsequences: true) {
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            func decode(_ s: Substring) -> String {
                let spaced = s.replacingOccurrences(of: "+", with: " ")
                return spaced.removingPercentEncoding ?? spaced
            }
            out[decode(kv[0])] = kv.count > 1 ? decode(kv[1]) : ""
        }
        return out
    }
}
