import Foundation
import os
import CentipedeCore
@preconcurrency import NIOCore
@preconcurrency import NIOPosix
@preconcurrency import NIOHTTP1
@preconcurrency import NIOWebSocket

private let log = Logger(subsystem: CentipedeLog.subsystem, category: "hub-server")

/// The hub's local API: HTTP/1.1 + one WebSocket endpoint on `127.0.0.1`
/// only. Every request must carry `Host: 127.0.0.1:<port>` or
/// `localhost:<port>` and no `Origin` (both else 403); everything except
/// `GET /v1/health` needs `Authorization: Bearer <token>` (else 401). No CORS:
/// `OPTIONS` gets 405 and no response carries `Access-Control-*` headers.
///
/// Routing is `Routes.match`; `HubRouter` turns a match into a `HubAPI` call.
/// `GET /v1/events` upgrades to a WebSocket that sends the snapshot, then
/// every event, each as one text frame of `HubEvent` JSON.
public final class HubServer: Sendable {
    /// Back-pressure and size limits; tests shrink them.
    public struct Limits: Sendable {
        /// The child channels' write-buffer water marks (bytes). A WebSocket
        /// client whose channel is still unwritable (queued bytes past
        /// `writeBufferHighWater`) when the next event is due is closed.
        public var writeBufferLowWater: Int
        public var writeBufferHighWater: Int
        /// Per-client subscriber buffer: events handed to NIO but not yet
        /// written to the socket. Past this the client is closed.
        public var maxPendingEvents: Int
        /// Largest request body accepted (bytes); larger is 400.
        public var maxRequestBody: Int
        /// An HTTP keep-alive connection with no request in flight and no
        /// traffic for this long is closed. WebSocket connections are exempt.
        public var httpIdleTimeout: Duration

        public init(writeBufferLowWater: Int = 256 * 1024, writeBufferHighWater: Int = 1024 * 1024,
                    maxPendingEvents: Int = 256, maxRequestBody: Int = 1024 * 1024,
                    httpIdleTimeout: Duration = .seconds(60)) {
            self.httpIdleTimeout = httpIdleTimeout
            self.writeBufferLowWater = writeBufferLowWater
            self.writeBufferHighWater = writeBufferHighWater
            self.maxPendingEvents = maxPendingEvents
            self.maxRequestBody = maxRequestBody
        }
    }

    let api: HubAPI
    let subscribe: @Sendable () -> AsyncStream<HubEvent>
    let snapshot: @Sendable () async -> [HubEvent]
    let limits: Limits
    private let token: [UInt8]

    private struct State {
        /// The one bind in progress or done; concurrent `start` calls share it.
        var startTask: Task<Int, Error>?
        /// Set by `stop()`: a bind that finishes afterwards is undone and a
        /// connection accepted afterwards is closed.
        var stopped = false
        var serverChannel: Channel?
        var children: [ObjectIdentifier: Channel] = [:]
        var webSockets = 0
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    public init(api: HubAPI, subscribe: @escaping @Sendable () -> AsyncStream<HubEvent>,
                snapshot: @escaping @Sendable () async -> [HubEvent], token: String, limits: Limits = Limits()) {
        self.api = api
        self.subscribe = subscribe
        self.snapshot = snapshot
        self.token = Array(token.utf8)
        self.limits = limits
    }

    // MARK: lifecycle

    /// Binds `127.0.0.1:preferredPort`, or an ephemeral port when that one is
    /// in use, and returns the bound port. Calling it again while running
    /// returns the current port.
    public func start(preferredPort: Int) async throws -> Int {
        let task = state.withLock { s -> Task<Int, Error> in
            if let t = s.startTask { return t }
            s.stopped = false
            let t = Task { try await self.bind(preferredPort: preferredPort) }
            s.startTask = t
            return t
        }
        return try await task.value
    }

    private func bind(preferredPort: Int) async throws -> Int {
        let bootstrap = ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(ChannelOptions.backlog, value: 64)
            // No SO_REUSEADDR: on macOS it would let us bind 127.0.0.1:<port>
            // over another process's 0.0.0.0:<port> and shadow its loopback
            // traffic. A restart that hits TIME_WAIT falls back to an
            // ephemeral port instead; clients follow hub.json.
            .childChannelOption(ChannelOptions.writeBufferWaterMark,
                                value: .init(low: limits.writeBufferLowWater, high: limits.writeBufferHighWater))
            .childChannelInitializer { [self] channel in
                channel.eventLoop.makeCompletedFuture { try self.configure(channel) }
            }

        let channel: Channel
        do {
            do {
                channel = try await bootstrap.bind(host: "127.0.0.1", port: preferredPort).get()
            } catch let e as IOError where e.errnoCode == EADDRINUSE {
                log.info("port \(preferredPort, privacy: .public) in use; binding an ephemeral port")
                channel = try await bootstrap.bind(host: "127.0.0.1", port: 0).get()
            }
        } catch {
            state.withLock { $0.startTask = nil }   // let a later start() retry
            throw error
        }
        let kept = state.withLock { s -> Bool in
            guard !s.stopped else { return false }
            s.serverChannel = channel
            return true
        }
        guard kept else {
            try? await channel.close()
            throw CancellationError()
        }
        let port = channel.localAddress?.port ?? 0
        log.info("hub listening on 127.0.0.1:\(port, privacy: .public)")
        return port
    }

    /// Stops listening and closes every open connection, WebSockets included.
    /// Returns at once: the sockets close on their event loops shortly after,
    /// so a connect made right away can still be accepted by the kernel
    /// (never served). Use `shutdown()` to wait until the port is closed.
    public func stop() {
        _ = beginStop()
    }

    /// `stop()`, then waits until the listening socket and every connection
    /// are closed. When it returns, a connect to the old port is refused.
    public func shutdown() async {
        for channel in beginStop() {
            try? await channel.closeFuture.get()
        }
    }

    /// Starts closing the listener and the connections; returns them.
    private func beginStop() -> [Channel] {
        let (server, children) = state.withLock { s -> (Channel?, [Channel]) in
            s.stopped = true
            s.startTask = nil
            defer { s.serverChannel = nil; s.children.removeAll() }
            return (s.serverChannel, Array(s.children.values))
        }
        server?.close(promise: nil)
        for c in children { c.close(promise: nil) }
        return (server.map { [$0] } ?? []) + children
    }

    /// The listening address (nil when not started).
    var localAddress: SocketAddress? { state.withLock { $0.serverChannel?.localAddress } }

    /// Open WebSocket clients.
    var webSocketClientCount: Int { state.withLock { $0.webSockets } }

    func webSocketOpened() { state.withLock { $0.webSockets += 1 } }
    func webSocketClosed() { state.withLock { $0.webSockets -= 1 } }

    // MARK: pipeline

    private static let httpHandlerName = "hub-http"
    private static let idleHandlerName = "hub-idle"

    private func configure(_ channel: Channel) throws {
        let id = ObjectIdentifier(channel)
        let stopped = state.withLock { s -> Bool in
            if s.stopped { return true }
            s.children[id] = channel
            return false
        }
        // Accepted while stop() ran: never serve it.
        if stopped { channel.close(promise: nil); return }
        channel.closeFuture.whenComplete { [self] _ in state.withLock { _ = $0.children.removeValue(forKey: id) } }

        let upgrader = NIOWebSocketServerUpgrader(
            maxFrameSize: 1 << 16,
            automaticErrorHandling: true,
            shouldUpgrade: { [self] channel, head in
                // Upgrade only a request that passes every check for the
                // events route; anything else falls through to the HTTP
                // handler, which answers with the matching error.
                let ok = head.method == .GET
                    && isV1(head.uri)
                    && Routes.match(verb: .get, path: head.uri).map { $0.route.method == nil } == true
                    && reject(head, localPort: channel.localAddress?.port, needsAuth: true) == nil
                return channel.eventLoop.makeSucceededFuture(ok ? HTTPHeaders() : nil)
            },
            upgradePipelineHandler: { [self] channel, _ in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(WebSocketHandler(server: self))
                }
            }
        )
        let idle = limits.httpIdleTimeout.components
        let idleNanos = idle.seconds * 1_000_000_000 + idle.attoseconds / 1_000_000_000
        try channel.pipeline.syncOperations.addHandler(
            IdleStateHandler(allTimeout: .nanoseconds(idleNanos)), name: Self.idleHandlerName)
        try channel.pipeline.syncOperations.configureHTTPServerPipeline(
            withServerUpgrade: (upgraders: [upgrader], completionHandler: { context in
                context.pipeline.removeHandler(name: Self.httpHandlerName, promise: nil)
                // A WebSocket may legitimately sit quiet for a long time.
                context.pipeline.removeHandler(name: Self.idleHandlerName, promise: nil)
            })
        )
        try channel.pipeline.syncOperations.addHandler(HTTPHandler(server: self), name: Self.httpHandlerName)
    }

    // MARK: request checks

    func isV1(_ uri: String) -> Bool {
        let path = uri.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? uri
        return path.hasPrefix(Routes.prefix + "/")
    }

    /// The 403/401 answer for a request that fails the Host, Origin or (when
    /// `needsAuth`) token check; nil when it passes.
    func reject(_ head: HTTPRequestHead, localPort: Int?, needsAuth: Bool) -> HubHTTPResponse? {
        let hosts = head.headers["Host"]
        guard let port = localPort, hosts.count == 1,
              ["127.0.0.1:\(port)", "localhost:\(port)"].contains(hosts[0].lowercased()) else {
            return .error(HubError(.forbidden, "Host must be 127.0.0.1:<port> or localhost:<port>"))
        }
        guard !head.headers.contains(name: "Origin") else {
            return .error(HubError(.forbidden, "cross-origin requests are not allowed"))
        }
        if needsAuth && !isAuthorized(head.headers["Authorization"]) {
            return .error(HubError(.unauthorized, "missing or invalid bearer token"))
        }
        return nil
    }

    private func isAuthorized(_ values: [String]) -> Bool {
        guard values.count == 1 else { return false }
        let value = values[0]
        guard let space = value.firstIndex(of: " "), value[..<space].lowercased() == "bearer" else { return false }
        return constantTimeEqual(Array(value[value.index(after: space)...].utf8), token)
    }

    /// Compares every byte of the expected token whatever the input, so the
    /// time taken does not depend on where the first difference is.
    private func constantTimeEqual(_ given: [UInt8], _ expected: [UInt8]) -> Bool {
        guard !expected.isEmpty else { return false }
        var diff: UInt8 = given.count == expected.count ? 0 : 1
        for i in 0..<expected.count {
            diff |= expected[i] ^ (i < given.count ? given[i] : 0)
        }
        return diff == 0
    }

    /// Everything about one request except calling the hub. Returns either a
    /// finished response or the route to dispatch.
    enum Decision {
        case respond(HubHTTPResponse)
        case dispatch(HubAPIMethod, params: [String: String], query: [String: String])
    }

    func decide(_ head: HTTPRequestHead, localPort: Int?) -> Decision {
        if let r = reject(head, localPort: localPort, needsAuth: false) { return .respond(r) }
        guard let verb = HTTPVerb(rawValue: head.method.rawValue) else {
            return .respond(.error(HubError(.methodNotAllowed, "method \(head.method.rawValue) not allowed")))
        }
        let match = isV1(head.uri) ? Routes.match(verb: verb, path: head.uri) : nil
        let isHealth = match?.route.method == .health
        if !isHealth, let r = reject(head, localPort: localPort, needsAuth: true) { return .respond(r) }

        guard let match else {
            let other: HTTPVerb = verb == .get ? .post : .get
            if isV1(head.uri), Routes.match(verb: other, path: head.uri) != nil {
                return .respond(.error(HubError(.methodNotAllowed, "use \(other.rawValue)")))
            }
            return .respond(.error(HubError(.notFound, "no route for \(verb.rawValue) \(Self.path(of: head.uri))")))
        }
        guard let method = match.route.method else {
            return .respond(.error(HubError(.badRequest, "GET /v1/events needs a WebSocket upgrade")))
        }
        return .dispatch(method, params: match.params, query: Self.query(of: head.uri))
    }

    static func path(of uri: String) -> String {
        String(uri.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
    }

    /// Percent-decoded query items; the first value of a repeated name wins.
    static func query(of uri: String) -> [String: String] {
        guard let items = URLComponents(string: uri)?.queryItems else { return [:] }
        var out: [String: String] = [:]
        for item in items where out[item.name] == nil { out[item.name] = item.value ?? "" }
        return out
    }
}

// MARK: - HTTP

private final class HTTPHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    private let server: HubServer
    private var head: HTTPRequestHead?
    private var pending: (method: HubAPIMethod, params: [String: String], query: [String: String])?
    private var body = ByteBuffer()
    /// The current request was answered from its head (rejected, or too
    /// large): its body is dropped unread-into-memory and the connection
    /// closes once both the answer is out and the request has ended.
    private var discarding = false
    private var rejectionSent = false
    /// True from a request's head until its response is written.
    private var inFlight = false

    init(server: HubServer) { self.server = server }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let h):
            head = h
            inFlight = true
            body.clear()
            pending = nil
            discarding = false
            rejectionSent = false
            // Host, Origin, verb and token are all in the head: decide now,
            // before buffering any of an unauthenticated body.
            switch server.decide(h, localPort: context.channel.localAddress?.port) {
            case .respond(let r):
                reject(context: context, head: h, r)
            case .dispatch(let method, let params, let query):
                if let declared = h.headers.first(name: "Content-Length").flatMap(Int.init),
                   declared > server.limits.maxRequestBody {
                    reject(context: context, head: h, .error(HubError(.badRequest, "request body too large")))
                } else {
                    pending = (method, params, query)
                }
            }
        case .body(var chunk):
            guard !discarding, let head else { return }
            if body.readableBytes + chunk.readableBytes > server.limits.maxRequestBody {
                body.clear()
                reject(context: context, head: head, .error(HubError(.badRequest, "request body too large")))
            } else {
                body.writeBuffer(&chunk)
            }
        case .end:
            if discarding {
                discarding = false
                head = nil
                if rejectionSent { context.close(promise: nil) }
                return
            }
            guard let head, let pending else { return }
            self.head = nil
            self.pending = nil
            dispatch(context: context, head: head, pending.method, pending.params, pending.query)
        }
    }

    /// Answers now with `Connection: close`. The rest of the request is read
    /// and dropped (never buffered) so the client can read the answer instead
    /// of hitting a reset; the connection closes when the request ends, or by
    /// the idle timeout if it never does.
    private func reject(context: ChannelHandlerContext, head: HTTPRequestHead, _ r: HubHTTPResponse) {
        discarding = true
        pending = nil
        write(context: context, head: head, r, keepAlive: false, onSent: { [weak self] channel in
            guard let self else { return }
            if self.discarding {
                // Request still arriving: send FIN now, keep draining input.
                self.rejectionSent = true
                channel.close(mode: .output, promise: nil)
            } else {
                channel.close(promise: nil)
            }
        })
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is IdleStateHandler.IdleStateEvent {
            // Idle keep-alive connection: close it, unless a slow hub call is
            // still being answered.
            if !inFlight { context.close(promise: nil) }
            return
        }
        context.fireUserInboundEventTriggered(event)
    }

    private func dispatch(context: ChannelHandlerContext, head: HTTPRequestHead,
                          _ method: HubAPIMethod, _ params: [String: String], _ query: [String: String]) {
        let bodyData = Data(body.readableBytesView)
        body.clear()
        let api = server.api
        let loop = context.eventLoop
        let bound = NIOLoopBound((handler: self, context: context), eventLoop: loop)
        Task {
            let r = await HubRouter.dispatch(method, params: params, query: query, body: bodyData, api: api)
            loop.execute {
                bound.value.handler.write(context: bound.value.context, head: head, r, keepAlive: head.isKeepAlive)
            }
        }
    }

    private func write(context: ChannelHandlerContext, head: HTTPRequestHead, _ r: HubHTTPResponse, keepAlive: Bool,
                       onSent: ((Channel) -> Void)? = nil) {
        inFlight = false
        var headers = HTTPHeaders()
        if let ct = r.contentType { headers.add(name: "Content-Type", value: ct) }
        headers.add(name: "Content-Length", value: String(r.body.count))
        headers.add(name: "Cache-Control", value: "no-store")
        if !keepAlive { headers.add(name: "Connection", value: "close") }
        let responseHead = HTTPResponseHead(version: head.version, status: HTTPResponseStatus(statusCode: r.status), headers: headers)
        context.write(wrapOutboundOut(.head(responseHead)), promise: nil)
        if !r.body.isEmpty {
            context.write(wrapOutboundOut(.body(.byteBuffer(ByteBuffer(bytes: r.body)))), promise: nil)
        }
        let channel = context.channel
        context.writeAndFlush(wrapOutboundOut(.end(nil))).whenComplete { _ in
            if let onSent { onSent(channel) } else if !keepAlive { channel.close(promise: nil) }
        }
    }
}

// MARK: - WebSocket

private final class WebSocketHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = WebSocketFrame
    typealias OutboundOut = WebSocketFrame

    private let server: HubServer
    private var pump: Task<Void, Never>?
    private var closing = false

    init(server: HubServer) { self.server = server }

    func handlerAdded(context: ChannelHandlerContext) {
        server.webSocketOpened()
        // Subscribe first, then take the snapshot: an event raised while the
        // snapshot is computed is buffered in the stream, never lost.
        let events = server.subscribe()
        let snapshot = server.snapshot
        let sender = EventSender(channel: context.channel, maxPending: server.limits.maxPendingEvents)
        pump = Task {
            for e in await snapshot() where !Task.isCancelled {
                guard sender.send(e) else { return }
            }
            for await e in events {
                guard sender.send(e) else { return }
            }
            // The hub finished its event stream (shutdown): end the session.
            sender.close()
        }
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        pump?.cancel()
        pump = nil
        server.webSocketClosed()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let frame = unwrapInboundIn(data)
        switch frame.opcode {
        case .connectionClose:
            guard !closing else { context.close(promise: nil); return }
            closing = true
            var payload = frame.unmaskedData
            let code = payload.readSlice(length: 2) ?? ByteBuffer()
            let reply = WebSocketFrame(fin: true, opcode: .connectionClose, data: code)
            context.writeAndFlush(wrapOutboundOut(reply)).whenComplete { [channel = context.channel] _ in
                channel.close(promise: nil)
            }
        case .ping:
            // A client that pings but doesn't read gets no pongs piling up.
            guard context.channel.isWritable else { return }
            let pong = WebSocketFrame(fin: true, opcode: .pong, data: frame.unmaskedData)
            context.writeAndFlush(wrapOutboundOut(pong), promise: nil)
        default:
            // The events socket is server → client only; client data is ignored.
            break
        }
    }
}

/// Writes events to one WebSocket channel from the pump task and closes the
/// channel when the client stops keeping up.
private final class EventSender: Sendable {
    private let channel: Channel
    private let maxPending: Int
    private let pending = OSAllocatedUnfairLock(initialState: 0)

    init(channel: Channel, maxPending: Int) {
        self.channel = channel
        self.maxPending = maxPending
    }

    /// False once the client is gone or has been closed for falling behind.
    func send(_ event: HubEvent) -> Bool {
        guard channel.isActive else { return false }
        guard channel.isWritable else {
            log.info("closing WebSocket client: write buffer past its high-water mark")
            close()
            return false
        }
        let queued = pending.withLock { n -> Int in n += 1; return n }
        guard queued <= maxPending else {
            log.info("closing WebSocket client: \(queued, privacy: .public) events pending")
            close()
            return false
        }
        let data: Data
        do {
            data = try HubJSON.encoder.encode(event)
        } catch {
            pending.withLock { $0 -= 1 }
            log.error("dropping unencodable event: \(String(describing: error), privacy: .public)")
            return true
        }
        let frame = WebSocketFrame(fin: true, opcode: .text, data: ByteBuffer(bytes: data))
        channel.writeAndFlush(frame).whenComplete { [pending] _ in pending.withLock { $0 -= 1 } }
        return true
    }

    func close() { channel.close(promise: nil) }
}
