import Foundation
import Logging
import MCP
@preconcurrency import NIOCore
@preconcurrency import NIOPosix
@preconcurrency import NIOHTTP1

// MARK: - CentipedeHTTPServer

/// Minimal HTTP server that adapts the NIO HTTP stack to the MCP
/// `StatefulHTTPServerTransport`, one session per connection.
///
/// Bearer-token authentication is enforced via `BearerTokenValidator` in the
/// validation pipeline that is passed to each new `StatefulHTTPServerTransport`.
actor CentipedeHTTPServer {
    struct Configuration {
        var host: String
        var port: Int
        var endpoint: String
        var authToken: String
        var sessionTimeout: TimeInterval

        init(
            host: String = "0.0.0.0",
            port: Int,
            endpoint: String = "/mcp",
            authToken: String,
            sessionTimeout: TimeInterval = 3600
        ) {
            self.host = host
            self.port = port
            self.endpoint = endpoint
            self.authToken = authToken
            self.sessionTimeout = sessionTimeout
        }
    }

    // Factory: given a session ID + transport, returns a configured MCP Server.
    typealias ServerFactory = @Sendable (String, StatefulHTTPServerTransport) async throws -> Server

    private let configuration: Configuration
    private let serverFactory: ServerFactory
    private let validationPipeline: any HTTPRequestValidationPipeline
    private var channel: Channel?
    private var sessions: [String: SessionContext] = [:]
    private var cleanupTask: Task<Void, Never>?
    nonisolated let logger: Logger

    struct SessionContext {
        let server: Server
        let transport: StatefulHTTPServerTransport
        let createdAt: Date
        var lastAccessedAt: Date
    }

    /// Every live session's server, for notifications such as
    /// `tools/list_changed`.
    func allServers() -> [Server] {
        sessions.values.map(\.server)
    }

    // MARK: - Init

    init(
        configuration: Configuration,
        serverFactory: @escaping ServerFactory,
        logger: Logger? = nil
    ) {
        self.configuration = configuration
        self.serverFactory = serverFactory

        // Build a simple static-token validator.
        let token = configuration.authToken
        let bearerValidator = StaticBearerTokenValidator(expectedToken: token)

        // The origin validator is disabled because the server is accessed from
        // remote clients (iPhone, iPad) via Tailscale — DNS-rebinding protection
        // is not applicable here.
        self.validationPipeline = StandardValidationPipeline(validators: [
            bearerValidator,
            AcceptHeaderValidator(mode: .sseRequired),
            ContentTypeValidator(),
            ProtocolVersionValidator(),
            SessionValidator(),
        ])

        self.logger = logger ?? Logger(
            label: "centipede.mcp.http",
            factory: { _ in SwiftLogNoOpLogHandler() }
        )
    }

    // MARK: - Lifecycle

    func start() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: System.coreCount)

        let bootstrap = ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.backlog, value: 256)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                channel.pipeline.configureHTTPServerPipeline().flatMap {
                    channel.pipeline.addHandler(HTTPConnectionHandler(server: self))
                }
            }
            .childChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(ChannelOptions.maxMessagesPerRead, value: 1)

        logger.info(
            "Starting centipede-mcp HTTP server",
            metadata: [
                "host": "\(configuration.host)",
                "port": "\(configuration.port)",
                "endpoint": "\(configuration.endpoint)",
            ]
        )

        let ch = try await bootstrap.bind(host: configuration.host, port: configuration.port).get()
        self.channel = ch

        cleanupTask = Task { [weak self] in
            await self?.sessionCleanupLoop()
        }

        try await ch.closeFuture.get()
    }

    func stop() async {
        cleanupTask?.cancel()
        cleanupTask = nil
        await closeAllSessions()
        try? await channel?.close()
        channel = nil
    }

    // MARK: - Request Routing

    var endpoint: String { configuration.endpoint }

    func handleHTTPRequest(_ request: HTTPRequest) async -> HTTPResponse {
        let sessionID = request.header(HTTPHeaderName.sessionID)

        // Route to existing session
        if let sessionID, var session = sessions[sessionID] {
            session.lastAccessedAt = Date()
            sessions[sessionID] = session

            let response = await session.transport.handleRequest(request)

            if request.method.uppercased() == "DELETE" && response.statusCode == 200 {
                sessions.removeValue(forKey: sessionID)
            }

            return response
        }

        // No session — check for initialize request
        if request.method.uppercased() == "POST",
            let body = request.body,
            isInitializeRequest(body)
        {
            return await createSessionAndHandle(request)
        }

        if sessionID != nil {
            return .error(statusCode: 404, .invalidRequest("Session not found or expired"))
        }
        return .error(
            statusCode: 400,
            .invalidRequest("Missing \(HTTPHeaderName.sessionID) header")
        )
    }

    // MARK: - OAuth 2.1 shim
    //
    // Anthropic-managed MCP clients (claude.ai web, the iPhone/iPad app) won't
    // accept a static bearer-token entry box when adding a custom connector —
    // they expect to discover OAuth metadata, dynamically register, redirect
    // the user through an authorization page, and exchange a code for a token.
    //
    // This shim implements just enough of that surface (RFC 8414 metadata +
    // RFC 7591 dynamic client registration + OAuth 2.1 auth-code flow) to
    // satisfy the connector dialog. Internally it's still a single shared
    // secret: every issued access_token is the same `configuration.authToken`
    // that the existing StaticBearerTokenValidator already enforces on /mcp.
    //
    // Out of scope: real PKCE verification, refresh
    // tokens, multi-user identity, scope gating. Those become real when we
    // need real multi-user support — for now the trust boundary is "anyone
    // who reaches this Tailscale Funnel can also see the static token".

    /// Build the OAuth metadata response (RFC 8414).
    func handleOAuthMetadata(_ request: HTTPRequest) -> RawHTTPResponse {
        let issuer = externalBaseURL(for: request)
        let body: [String: Any] = [
            "issuer": issuer,
            "authorization_endpoint": "\(issuer)/oauth/authorize",
            "token_endpoint": "\(issuer)/oauth/token",
            "registration_endpoint": "\(issuer)/oauth/register",
            "response_types_supported": ["code"],
            "grant_types_supported": ["authorization_code"],
            "code_challenge_methods_supported": ["S256"],
            "token_endpoint_auth_methods_supported": ["none"],
        ]
        return RawHTTPResponse.json(200, body)
    }

    /// RFC 7591 Dynamic Client Registration. We don't actually store anything
    /// — every registration returns the same synthetic client_id so the
    /// downstream auth flow has something to echo. No client_secret is issued
    /// (public client, PKCE-friendly).
    func handleOAuthRegister(_ request: HTTPRequest) -> RawHTTPResponse {
        let body: [String: Any] = [
            "client_id": "centipede-mcp",
            "client_id_issued_at": Int(Date().timeIntervalSince1970),
            "token_endpoint_auth_method": "none",
            "grant_types": ["authorization_code"],
            "response_types": ["code"],
        ]
        return RawHTTPResponse.json(201, body)
    }

    /// GET /oauth/authorize?...
    /// If the caller's `Authorization: Bearer` matches the static token, 302
    /// straight to redirect_uri with `code=<token>` so the round-trip is
    /// invisible. Otherwise serve a small HTML form that POSTs the token back
    /// (lets a browser-driven user paste the secret without re-running curl).
    func handleOAuthAuthorize(_ request: HTTPRequest, fullURI: String) -> RawHTTPResponse {
        let query = parseQuery(fullURI: fullURI)
        guard let redirectURI = query["redirect_uri"], !redirectURI.isEmpty else {
            return RawHTTPResponse.text(400, "Missing redirect_uri")
        }
        let state = query["state"] ?? ""

        // Allow the caller to short-circuit by presenting the bearer up front.
        let bearer = request.header(HTTPHeaderName.authorization)?
            .stripping(prefix: "Bearer ")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let bearer, bearer == configuration.authToken {
            return redirect(to: redirectURI, code: bearer, state: state)
        }

        // Form path: also accept ?token=... as a query convenience for
        // copy-paste users; otherwise show an HTML page that POSTs back here.
        if let queryToken = query["token"], queryToken == configuration.authToken {
            return redirect(to: redirectURI, code: queryToken, state: state)
        }

        return RawHTTPResponse.html(200, authorizeHTML(redirectURI: redirectURI, state: state))
    }

    /// POST /oauth/token — exchanges the code for an access_token.
    /// Single-secret shim: the code IS the access token. We just verify it
    /// matches the configured static token, then echo it back.
    func handleOAuthToken(_ request: HTTPRequest) -> RawHTTPResponse {
        guard request.method.uppercased() == "POST" else {
            return RawHTTPResponse.text(405, "Method Not Allowed")
        }
        guard let body = request.body, let bodyString = String(data: body, encoding: .utf8) else {
            return oauthError(400, "invalid_request", "Empty body")
        }
        let form = parseFormURLEncoded(bodyString)
        guard form["grant_type"] == "authorization_code" else {
            return oauthError(400, "unsupported_grant_type", "Only authorization_code is supported")
        }
        guard let code = form["code"], !code.isEmpty else {
            return oauthError(400, "invalid_request", "Missing code")
        }
        guard code == configuration.authToken else {
            return oauthError(400, "invalid_grant", "Code does not match")
        }
        // Accept (but don't validate) PKCE — code_verifier is intentionally
        // ignored; trust comes from the static token, not the verifier.
        let body_: [String: Any] = [
            "access_token": configuration.authToken,
            "token_type": "Bearer",
            "expires_in": 86400,
            "scope": "mcp",
        ]
        return RawHTTPResponse.json(200, body_)
    }

    private func redirect(to redirectURI: String, code: String, state: String) -> RawHTTPResponse {
        guard var comps = URLComponents(string: redirectURI) else {
            return RawHTTPResponse.text(400, "Invalid redirect_uri")
        }
        var items = comps.queryItems ?? []
        items.append(URLQueryItem(name: "code", value: code))
        if !state.isEmpty {
            items.append(URLQueryItem(name: "state", value: state))
        }
        comps.queryItems = items
        guard let location = comps.url?.absoluteString else {
            return RawHTTPResponse.text(400, "Could not build redirect URL")
        }
        return RawHTTPResponse(
            statusCode: 302,
            headers: ["Location": location, "Cache-Control": "no-store"],
            body: nil
        )
    }

    private func oauthError(_ status: Int, _ code: String, _ description: String) -> RawHTTPResponse {
        RawHTTPResponse.json(status, ["error": code, "error_description": description])
    }

    /// Compute the externally-visible base URL (scheme + host) for absolute
    /// URLs in the metadata response. Honors X-Forwarded-Proto / -Host so
    /// Tailscale Funnel (which terminates TLS and forwards as HTTP) gets
    /// `https://<funnel-host>` instead of our internal `http://0.0.0.0:port`.
    private func externalBaseURL(for request: HTTPRequest) -> String {
        let host = request.header("X-Forwarded-Host")
            ?? request.header(HTTPHeaderName.host)
            ?? "\(configuration.host):\(configuration.port)"
        let scheme = request.header("X-Forwarded-Proto") ?? "https"
        return "\(scheme)://\(host)"
    }

    private func authorizeHTML(redirectURI: String, state: String) -> String {
        // Minimal page: ask for the token, post back to /oauth/authorize as a
        // GET with the token in the query string. No secret is ever embedded
        // in the HTML — the user has to paste it.
        let escapedRedirect = htmlEscape(redirectURI)
        let escapedState = htmlEscape(state)
        return """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"><title>centipede-mcp authorization</title>
        <style>body{font-family:-apple-system,BlinkMacSystemFont,sans-serif;max-width:480px;margin:48px auto;padding:0 16px;color:#111}
        h1{font-size:18px}p{font-size:14px;color:#444}
        input[type=password]{width:100%;padding:8px;border:1px solid #ccc;border-radius:6px;font-size:14px}
        button{margin-top:12px;padding:10px 16px;font-size:14px;background:#007aff;color:#fff;border:0;border-radius:6px;cursor:pointer}</style>
        </head><body>
        <h1>Authorize Claude to access centipede-mcp</h1>
        <p>Paste your <code>mcpAuthToken</code> from <code>~/.config/centipede/config.json</code> to authorize this connector.</p>
        <form method="GET" action="/oauth/authorize">
        <input type="hidden" name="redirect_uri" value="\(escapedRedirect)">
        <input type="hidden" name="state" value="\(escapedState)">
        <input type="password" name="token" autocomplete="off" autofocus required placeholder="mcpAuthToken">
        <button type="submit">Authorize</button>
        </form>
        </body></html>
        """
    }

    // MARK: - Helpers

    /// Returns `true` if the JSON-RPC body is an `initialize` request.
    private func isInitializeRequest(_ data: Data) -> Bool {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let method = json["method"] as? String
        else { return false }
        return method == "initialize"
    }

    // MARK: - Session Management

    private struct FixedSessionIDGenerator: SessionIDGenerator {
        let sessionID: String
        func generateSessionID() -> String { sessionID }
    }

    private func createSessionAndHandle(_ request: HTTPRequest) async -> HTTPResponse {
        let sessionID = UUID().uuidString

        let transport = StatefulHTTPServerTransport(
            sessionIDGenerator: FixedSessionIDGenerator(sessionID: sessionID),
            validationPipeline: validationPipeline,
            logger: logger
        )

        do {
            let server = try await serverFactory(sessionID, transport)
            try await server.start(transport: transport)

            sessions[sessionID] = SessionContext(
                server: server,
                transport: transport,
                createdAt: Date(),
                lastAccessedAt: Date()
            )

            let response = await transport.handleRequest(request)

            if case .error = response {
                sessions.removeValue(forKey: sessionID)
                await transport.disconnect()
            }

            return response
        } catch {
            await transport.disconnect()
            return .error(
                statusCode: 500,
                .internalError("Failed to create session: \(error.localizedDescription)")
            )
        }
    }

    private func closeSession(_ sessionID: String) async {
        guard let session = sessions.removeValue(forKey: sessionID) else { return }
        await session.transport.disconnect()
    }

    private func closeAllSessions() async {
        for sessionID in sessions.keys {
            await closeSession(sessionID)
        }
    }

    private func sessionCleanupLoop() async {
        while !Task.isCancelled {
            do {
                try await Task.sleep(for: .seconds(60))
            } catch {
                // CancellationError — graceful exit on stop().
                return
            }
            if Task.isCancelled { return }
            let now = Date()
            let expired = sessions.filter { _, ctx in
                now.timeIntervalSince(ctx.lastAccessedAt) > configuration.sessionTimeout
            }
            for (id, _) in expired {
                await closeSession(id)
            }
        }
    }
}

// MARK: - RawHTTPResponse (for OAuth shim)

/// A response shape that can carry arbitrary status codes, headers, and bodies
/// — needed because MCP's `HTTPResponse.error` always serializes a JSON-RPC
/// error envelope, which is wrong for 302 redirects, HTML pages, and OAuth
/// JSON. Used only by the OAuth route handlers in `CentipedeHTTPServer`.
struct RawHTTPResponse: Sendable {
    let statusCode: Int
    let headers: [String: String]
    let body: Data?

    init(statusCode: Int, headers: [String: String] = [:], body: Data? = nil) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }

    static func json(_ status: Int, _ object: [String: Any]) -> RawHTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return RawHTTPResponse(
            statusCode: status,
            headers: [
                "Content-Type": "application/json",
                "Cache-Control": "no-store",
            ],
            body: data
        )
    }

    static func html(_ status: Int, _ html: String) -> RawHTTPResponse {
        RawHTTPResponse(
            statusCode: status,
            headers: [
                "Content-Type": "text/html; charset=utf-8",
                "Cache-Control": "no-store",
            ],
            body: Data(html.utf8)
        )
    }

    static func text(_ status: Int, _ message: String) -> RawHTTPResponse {
        RawHTTPResponse(
            statusCode: status,
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data(message.utf8)
        )
    }
}

// MARK: - OAuth helpers

private extension String {
    /// Returns a copy of this string with `prefix` removed if present, else nil.
    /// Used to extract the raw token out of an `Authorization: Bearer xyz` header.
    func stripping(prefix: String) -> String? {
        guard hasPrefix(prefix) else { return nil }
        return String(dropFirst(prefix.count))
    }
}

private func parseQuery(fullURI: String) -> [String: String] {
    let queryString = fullURI.split(separator: "?", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
    return parseFormURLEncoded(queryString)
}

private func parseFormURLEncoded(_ body: String) -> [String: String] {
    var out: [String: String] = [:]
    for pair in body.split(separator: "&") {
        let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
        guard let rawKey = parts.first, let key = String(rawKey).removingPercentEncoding else { continue }
        let rawValue = parts.count > 1 ? parts[1] : ""
        let value = String(rawValue).removingPercentEncoding ?? ""
        out[key] = value
    }
    return out
}

private func htmlEscape(_ s: String) -> String {
    s
        .replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
        .replacingOccurrences(of: "\"", with: "&quot;")
        .replacingOccurrences(of: "'", with: "&#39;")
}

// MARK: - Static Bearer Token Validator

/// HTTPRequestValidator that checks `Authorization: Bearer <token>` against
/// a fixed secret stored in config. Does NOT use OAuth machinery.
///
/// Rate-limits failed authentication attempts globally: after `lockoutThreshold`
/// failures within `failureWindow`, all auth attempts are rejected with HTTP 429
/// for `lockoutDuration` to slow down brute-force search of the token.
/// HTTPValidationContext doesn't expose source IP, so the throttle is global —
/// acceptable here because there's a single shared token, not per-user creds,
/// and a successful auth resets the failure counter.
private final class StaticBearerTokenValidator: HTTPRequestValidator, @unchecked Sendable {
    let expectedToken: String

    private static let failureWindow: TimeInterval = 60
    private static let lockoutThreshold = 10
    private static let lockoutDuration: TimeInterval = 30

    private let lock = NSLock()
    private var recentFailures: [Date] = []
    private var lockoutUntil: Date?

    init(expectedToken: String) {
        self.expectedToken = expectedToken
    }

    func validate(_ request: HTTPRequest, context: HTTPValidationContext) -> HTTPResponse? {
        if let lockoutResponse = checkLockout() {
            return lockoutResponse
        }

        guard let auth = request.header(HTTPHeaderName.authorization) else {
            recordFailure()
            return .error(
                statusCode: 401,
                .invalidRequest("Unauthorized: Missing Authorization header"),
                extraHeaders: [HTTPHeaderName.wwwAuthenticate: "Bearer"]
            )
        }

        let prefix = "Bearer "
        guard auth.hasPrefix(prefix) else {
            recordFailure()
            return .error(
                statusCode: 401,
                .invalidRequest("Unauthorized: Authorization scheme must be Bearer"),
                extraHeaders: [HTTPHeaderName.wwwAuthenticate: "Bearer"]
            )
        }

        let token = String(auth.dropFirst(prefix.count))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard token == expectedToken else {
            recordFailure()
            return .error(
                statusCode: 401,
                .invalidRequest("Unauthorized: Invalid bearer token"),
                extraHeaders: [HTTPHeaderName.wwwAuthenticate: "Bearer error=\"invalid_token\""]
            )
        }

        resetFailures()
        return nil
    }

    private func checkLockout() -> HTTPResponse? {
        lock.lock()
        defer { lock.unlock() }
        guard let until = lockoutUntil else { return nil }
        let now = Date()
        if now < until {
            let retryAfter = max(1, Int(until.timeIntervalSince(now).rounded(.up)))
            return .error(
                statusCode: 429,
                .invalidRequest("Too many failed authentication attempts; locked out for \(retryAfter)s"),
                extraHeaders: ["Retry-After": String(retryAfter)]
            )
        }
        lockoutUntil = nil
        return nil
    }

    private func recordFailure() {
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        recentFailures.append(now)
        recentFailures = recentFailures.filter { now.timeIntervalSince($0) <= Self.failureWindow }
        if recentFailures.count >= Self.lockoutThreshold {
            lockoutUntil = now.addingTimeInterval(Self.lockoutDuration)
            recentFailures.removeAll()
        }
    }

    private func resetFailures() {
        lock.lock()
        defer { lock.unlock() }
        recentFailures.removeAll()
        lockoutUntil = nil
    }
}

// MARK: - NIO HTTP Handler

/// NIO channel handler that reads HTTP request parts, assembles them into an
/// `HTTPRequest`, delegates to `CentipedeHTTPServer`, and writes back the response.
private final class HTTPConnectionHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    private let server: CentipedeHTTPServer

    private struct RequestState {
        var head: HTTPRequestHead
        var bodyBuffer: ByteBuffer
    }
    private var requestState: RequestState?

    init(server: CentipedeHTTPServer) {
        self.server = server
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let part = unwrapInboundIn(data)

        switch part {
        case .head(let head):
            requestState = RequestState(
                head: head,
                bodyBuffer: context.channel.allocator.buffer(capacity: 0)
            )
        case .body(var buffer):
            requestState?.bodyBuffer.writeBuffer(&buffer)
        case .end:
            guard let state = requestState else { return }
            requestState = nil
            nonisolated(unsafe) let ctx = context
            Task { @MainActor in
                await self.handleRequest(state: state, context: ctx)
            }
        }
    }

    // MARK: - Request Processing

    private func handleRequest(state: RequestState, context: ChannelHandlerContext) async {
        let head = state.head
        let path = head.uri.split(separator: "?").first.map(String.init) ?? head.uri
        let endpoint = await server.endpoint
        let httpRequest = makeHTTPRequest(from: state)

        // OAuth shim routes are public — no bearer required because they ARE
        // the auth dance. The trust boundary is whoever can reach this funnel
        // can also see the static token; gating the dance itself adds nothing.
        switch path {
        case "/.well-known/oauth-authorization-server":
            let raw = await server.handleOAuthMetadata(httpRequest)
            await writeRaw(raw, version: head.version, context: context)
        case "/oauth/register":
            let raw = await server.handleOAuthRegister(httpRequest)
            await writeRaw(raw, version: head.version, context: context)
        case "/oauth/authorize":
            let raw = await server.handleOAuthAuthorize(httpRequest, fullURI: head.uri)
            await writeRaw(raw, version: head.version, context: context)
        case "/oauth/token":
            let raw = await server.handleOAuthToken(httpRequest)
            await writeRaw(raw, version: head.version, context: context)
        case endpoint:
            let response = await server.handleHTTPRequest(httpRequest)
            await writeResponse(response, version: head.version, context: context)
        default:
            await writeResponse(
                .error(statusCode: 404, .invalidRequest("Not Found")),
                version: head.version,
                context: context
            )
        }
    }

    private func writeRaw(
        _ response: RawHTTPResponse,
        version: HTTPVersion,
        context: ChannelHandlerContext
    ) async {
        nonisolated(unsafe) let ctx = context
        let eventLoop = ctx.eventLoop
        eventLoop.execute {
            var head = HTTPResponseHead(
                version: version,
                status: HTTPResponseStatus(statusCode: response.statusCode)
            )
            for (name, value) in response.headers {
                head.headers.add(name: name, value: value)
            }
            if let body = response.body, !body.isEmpty {
                head.headers.add(name: "Content-Length", value: String(body.count))
                ctx.write(self.wrapOutboundOut(.head(head)), promise: nil)
                var buffer = ctx.channel.allocator.buffer(capacity: body.count)
                buffer.writeBytes(body)
                ctx.write(self.wrapOutboundOut(.body(.byteBuffer(buffer))), promise: nil)
            } else {
                head.headers.add(name: "Content-Length", value: "0")
                ctx.write(self.wrapOutboundOut(.head(head)), promise: nil)
            }
            ctx.writeAndFlush(self.wrapOutboundOut(.end(nil)), promise: nil)
        }
    }

    // MARK: - NIO ↔ HTTPRequest/HTTPResponse Conversion

    private func makeHTTPRequest(from state: RequestState) -> HTTPRequest {
        var headers: [String: String] = [:]
        for (name, value) in state.head.headers {
            if let existing = headers[name] {
                headers[name] = existing + ", " + value
            } else {
                headers[name] = value
            }
        }

        let body: Data?
        if state.bodyBuffer.readableBytes > 0,
            let bytes = state.bodyBuffer.getBytes(at: 0, length: state.bodyBuffer.readableBytes)
        {
            body = Data(bytes)
        } else {
            body = nil
        }

        let path = String(state.head.uri.split(separator: "?").first ?? Substring(state.head.uri))

        return HTTPRequest(
            method: state.head.method.rawValue,
            headers: headers,
            body: body,
            path: path
        )
    }

    private func writeResponse(
        _ response: HTTPResponse,
        version: HTTPVersion,
        context: ChannelHandlerContext
    ) async {
        nonisolated(unsafe) let ctx = context
        let eventLoop = ctx.eventLoop
        let statusCode = response.statusCode
        let headers = response.headers

        switch response {
        case .stream(let stream, _):
            eventLoop.execute {
                var head = HTTPResponseHead(
                    version: version,
                    status: HTTPResponseStatus(statusCode: statusCode)
                )
                for (name, value) in headers {
                    head.headers.add(name: name, value: value)
                }
                ctx.write(self.wrapOutboundOut(.head(head)), promise: nil)
                ctx.flush()
            }

            do {
                for try await chunk in stream {
                    eventLoop.execute {
                        var buffer = ctx.channel.allocator.buffer(capacity: chunk.count)
                        buffer.writeBytes(chunk)
                        ctx.writeAndFlush(
                            self.wrapOutboundOut(.body(.byteBuffer(buffer))), promise: nil)
                    }
                }
            } catch {
                // Stream ended with error — close
            }

            eventLoop.execute {
                ctx.writeAndFlush(self.wrapOutboundOut(.end(nil)), promise: nil)
            }

        default:
            let bodyData = response.bodyData
            eventLoop.execute {
                var head = HTTPResponseHead(
                    version: version,
                    status: HTTPResponseStatus(statusCode: statusCode)
                )
                for (name, value) in headers {
                    head.headers.add(name: name, value: value)
                }

                ctx.write(self.wrapOutboundOut(.head(head)), promise: nil)

                if let body = bodyData {
                    var buffer = ctx.channel.allocator.buffer(capacity: body.count)
                    buffer.writeBytes(body)
                    ctx.write(self.wrapOutboundOut(.body(.byteBuffer(buffer))), promise: nil)
                }

                ctx.writeAndFlush(self.wrapOutboundOut(.end(nil)), promise: nil)
            }
        }
    }
}
