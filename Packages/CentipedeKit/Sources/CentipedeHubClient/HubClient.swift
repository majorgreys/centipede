import Foundation
import enum CentipedeCore.CentipedePaths
import CentipedeHub

/// Why a hub call failed.
public enum HubClientError: Error, Equatable, Sendable {
    /// No hub to talk to: `hub.json` missing/unreadable, or nothing answered
    /// within the connect timeout. The CLI turns this into exit 69.
    case notRunning
    /// The hub answered with an error (or something unparseable, mapped to
    /// `upstream_error`).
    case hub(HubError)
}

/// HTTP client for the embedded hub. A value type holding one hub address and
/// token; build a fresh one per CLI invocation / MCP tool call with
/// `fromConfig`, because the app may restart on a different port with a new
/// token.
public struct HubClient: HubAPI {
    public let url: URL
    public let token: String
    public let connectTimeout: Duration
    public let requestTimeout: Duration
    private let isUnavailable: Bool
    /// `ask` and `askConfirm` run a model loop on the hub, so they wait longer.
    public static let askTimeout: Duration = .seconds(150)

    public init(url: URL, token: String, connectTimeout: Duration = .seconds(2),
                requestTimeout: Duration = .seconds(30)) {
        self.url = url
        self.token = token
        self.connectTimeout = connectTimeout
        self.requestTimeout = requestTimeout
        self.isUnavailable = false
    }

    /// A client for "no hub": every call throws `.notRunning` at once and no
    /// socket is ever opened. For callers that must hand a client to code
    /// that reports a missing hub itself (argument errors come first).
    public static let unavailable = HubClient(unavailableURL: URL(string: "http://127.0.0.1:1")!)

    private init(unavailableURL: URL) {
        self.url = unavailableURL
        self.token = ""
        self.connectTimeout = .seconds(2)
        self.requestTimeout = .seconds(30)
        self.isUnavailable = true
    }

    /// Reads `<dir>/hub.json` (`{url, token}`) now. Throws `.notRunning` when
    /// it is missing or malformed. Never cached.
    public static func fromConfig(_ dir: URL = CentipedePaths.configDir) throws -> HubClient {
        struct HubFile: Decodable { let url: String; let token: String }
        let file = dir.appendingPathComponent(CentipedePaths.hubFileName, isDirectory: false)
        guard let data = try? Data(contentsOf: file),
              let parsed = try? JSONDecoder().decode(HubFile.self, from: data),
              let url = URL(string: parsed.url), let host = url.host,
              ["127.0.0.1", "localhost", "::1"].contains(host.lowercased()) else {
            throw HubClientError.notRunning
        }
        return HubClient(url: url, token: parsed.token)
    }

    // MARK: transport

    private static func seconds(_ d: Duration) -> Double {
        Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }

    private static let routes: [HubAPIMethod: Route] = {
        var m: [HubAPIMethod: Route] = [:]
        for r in Routes.all { if let method = r.method { m[method] = r } }
        return m
    }()

    /// One path segment: everything but unreserved characters is escaped
    /// (image keys may contain `/`).
    private static let segmentAllowed = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private func makeRequest(_ method: HubAPIMethod, params: [String: String],
                             query: [(String, String?)], body: Data?,
                             timeout: Duration? = nil) throws -> URLRequest {
        guard let route = Self.routes[method] else { throw HubClientError.hub(HubError(.upstreamError, "no route for \(method)")) }
        var path = Routes.prefix
        for seg in route.path.split(separator: "/") {
            path += "/"
            if seg.hasPrefix("{") && seg.hasSuffix("}") {
                let name = String(seg.dropFirst().dropLast())
                let value = params[name] ?? ""
                path += value.addingPercentEncoding(withAllowedCharacters: Self.segmentAllowed) ?? value
            } else {
                path += seg
            }
        }
        var q = ""
        let items = query.compactMap { k, v in v.map { (k, $0) } }
        if !items.isEmpty {
            q = "?" + items.map { k, v in
                (k.addingPercentEncoding(withAllowedCharacters: Self.segmentAllowed) ?? k) + "="
                    + (v.addingPercentEncoding(withAllowedCharacters: Self.segmentAllowed) ?? v)
            }.joined(separator: "&")
        }
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw HubClientError.notRunning }
        comps.percentEncodedPath = path
        comps.percentEncodedQuery = q.isEmpty ? nil : String(q.dropFirst())
        guard let full = comps.url else { throw HubClientError.notRunning }
        var req = URLRequest(url: full, cachePolicy: .reloadIgnoringLocalCacheData,
                             timeoutInterval: Self.seconds(timeout ?? requestTimeout))
        req.httpMethod = route.verb.rawValue
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if route.verb == .post {
            req.httpBody = body ?? Data("{}".utf8)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return req
    }

    private func session(timeout: Duration? = nil) -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = Self.seconds(timeout ?? requestTimeout)
        c.timeoutIntervalForResource = Self.seconds(timeout ?? requestTimeout)
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCache = nil
        c.connectionProxyDictionary = [:]   // never route loopback through a proxy
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }

    /// Fails with `.notRunning` unless a TCP connection to the hub opens
    /// within `connectTimeout` (URLSession has no separate connect timeout).
    private func probe() async throws {
        guard let host = url.host else { throw HubClientError.notRunning }
        let port = url.port ?? 80
        let timeoutMs = Int32(max(1, Self.seconds(connectTimeout) * 1000))
        let reachable: Bool = await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                cont.resume(returning: Self.canConnect(host: host, port: port, timeoutMs: timeoutMs))
            }
        }
        if !reachable { throw HubClientError.notRunning }
    }

    private static func canConnect(host: String, port: Int, timeoutMs: Int32) -> Bool {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &res) == 0, let first = res else { return false }
        defer { freeaddrinfo(res) }
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeoutMs) * 1_000_000
        var ai: UnsafeMutablePointer<addrinfo>? = first
        while let a = ai {
            ai = a.pointee.ai_next
            let fd = socket(a.pointee.ai_family, a.pointee.ai_socktype, a.pointee.ai_protocol)
            if fd < 0 { continue }
            defer { close(fd) }
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
            var rc = connect(fd, a.pointee.ai_addr, a.pointee.ai_addrlen)
            if rc != 0 && errno == EINPROGRESS {
                let now = DispatchTime.now().uptimeNanoseconds
                guard now < deadline else { return false }
                var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                var ready: Int32
                repeat {
                    let t = DispatchTime.now().uptimeNanoseconds
                    guard t < deadline else { return false }
                    ready = poll(&pfd, 1, max(1, Int32((deadline - t) / 1_000_000)))
                } while ready < 0 && errno == EINTR
                guard ready > 0 else { continue }
                var err: Int32 = 0
                var len = socklen_t(MemoryLayout<Int32>.size)
                getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
                rc = err == 0 ? 0 : -1
            }
            if rc == 0 { return true }
        }
        return false
    }

    private func send(_ method: HubAPIMethod, params: [String: String] = [:],
                      query: [(String, String?)] = [], body: Data? = nil,
                      timeout: Duration? = nil) async throws -> Data {
        if isUnavailable { throw HubClientError.notRunning }
        let req = try makeRequest(method, params: params, query: query, body: body, timeout: timeout)
        try await probe()
        let s = session(timeout: timeout)
        defer { s.finishTasksAndInvalidate() }
        let data: Data, response: URLResponse
        do {
            (data, response) = try await s.data(for: req)
        } catch let e as URLError {
            switch e.code {
            case .cannotConnectToHost, .notConnectedToInternet, .cannotFindHost:
                throw HubClientError.notRunning
            case .networkConnectionLost:
                // Mid-request: a write may already have taken effect.
                throw HubClientError.hub(HubError(.upstreamError, "connection to Centipede lost"))
            case .timedOut:
                throw HubClientError.hub(HubError(.upstreamError, "request timed out"))
            default:
                throw HubClientError.hub(HubError(.upstreamError, e.localizedDescription))
            }
        }
        guard let http = response as? HTTPURLResponse else {
            throw HubClientError.hub(HubError(.upstreamError, "not an HTTP response"))
        }
        guard (200..<300).contains(http.statusCode) else {
            if let b = try? HubJSON.decoder.decode(HubErrorBody.self, from: data) { throw HubClientError.hub(b.error) }
            throw HubClientError.hub(HubError(.upstreamError, "HTTP \(http.statusCode)"))
        }
        return data
    }

    private func encode<T: Encodable>(_ v: T) throws -> Data {
        do { return try HubJSON.encoder.encode(v) } catch {
            throw HubClientError.hub(HubError(.badRequest, "cannot encode request: \(error)"))
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try HubJSON.decoder.decode(T.self, from: data) } catch {
            throw HubClientError.hub(HubError(.upstreamError, "unexpected response from hub"))
        }
    }

    private func get<T: Decodable>(_ m: HubAPIMethod, params: [String: String] = [:],
                                   query: [(String, String?)] = []) async throws -> T {
        try decode(T.self, try await send(m, params: params, query: query))
    }

    private func postDecoding<T: Decodable>(_ m: HubAPIMethod, params: [String: String] = [:], _ body: some Encodable) async throws -> T {
        try decode(T.self, try await send(m, params: params, body: try encode(body)))
    }

    private func post(_ m: HubAPIMethod, params: [String: String] = [:], _ body: some Encodable) async throws {
        _ = try await send(m, params: params, body: try encode(body))
    }

    // MARK: bodies

    private struct ZoneBody: Encodable { let zone: String }
    private struct OutputsBody: Encodable { let outputs: [String] }
    private struct TransferBody: Encodable { let from: String; let to: String }
    private struct TransportBody: Encodable { let command: TransportCommand; let zone: String? }
    private struct SeekBody: Encodable { let seconds: Int; let zone: String? }
    private struct VolumeBody: Encodable {
        let change: VolumeChange; let zone: String?; let output: String?
        private enum Keys: String, CodingKey { case zone, output }
        func encode(to encoder: Encoder) throws {
            try change.encode(to: encoder)
            var c = encoder.container(keyedBy: Keys.self)
            try c.encodeIfPresent(zone, forKey: .zone)
            try c.encodeIfPresent(output, forKey: .output)
        }
    }
    private struct MuteBody: Encodable { let muted: Bool; let zone: String?; let output: String? }
    private struct RepeatBody: Encodable { let mode: RepeatMode; let zone: String? }
    private struct OnBody: Encodable { let on: Bool; let zone: String? }
    private struct QueuePlayBody: Encodable {
        let id: Int; let zone: String?
        private enum Keys: String, CodingKey { case queueItemId = "queue_item_id", zone }
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: Keys.self)
            try c.encode(id, forKey: .queueItemId)
            try c.encodeIfPresent(zone, forKey: .zone)
        }
    }
    private struct NameBody: Encodable { let name: String }
    private struct SecondsBody: Encodable { let seconds: Int }
    private struct HQSetBody: Encodable {
        let request: HQSetRequest
        func encode(to encoder: Encoder) throws { try request.encodeBody(to: encoder) }
    }

    // MARK: HubAPI

    public func health() async throws -> HubHealth { try await get(.health) }

    public func zones() async throws -> [ZoneInfo] { try await get(.zones) }
    public func nowPlaying(zone: String?) async throws -> NowPlaying { try await get(.nowPlaying, query: [("zone", zone)]) }
    public func queue(zone: String?, limit: Int) async throws -> QueueList {
        try await get(.queue, query: [("zone", zone), ("limit", String(limit))])
    }
    public func selectZone(_ zone: String) async throws { try await post(.selectZone, ZoneBody(zone: zone)) }
    public func group(outputs: [String]) async throws { try await post(.group, OutputsBody(outputs: outputs)) }
    public func ungroup(outputs: [String]) async throws { try await post(.ungroup, OutputsBody(outputs: outputs)) }
    public func transfer(from: String, to: String) async throws { try await post(.transfer, TransferBody(from: from, to: to)) }

    public func transport(_ command: TransportCommand, zone: String?) async throws {
        try await post(.transport, TransportBody(command: command, zone: zone))
    }
    public func seek(seconds: Int, zone: String?) async throws { try await post(.seek, SeekBody(seconds: seconds, zone: zone)) }
    public func setVolume(_ change: VolumeChange, zone: String?, output: String?) async throws {
        try await post(.setVolume, VolumeBody(change: change, zone: zone, output: output))
    }
    public func setMute(_ muted: Bool, zone: String?, output: String?) async throws {
        try await post(.setMute, MuteBody(muted: muted, zone: zone, output: output))
    }
    public func setRepeat(_ mode: RepeatMode, zone: String?) async throws { try await post(.setRepeat, RepeatBody(mode: mode, zone: zone)) }
    public func setShuffle(_ on: Bool, zone: String?) async throws { try await post(.setShuffle, OnBody(on: on, zone: zone)) }
    public func setAutoRadio(_ on: Bool, zone: String?) async throws { try await post(.setAutoRadio, OnBody(on: on, zone: zone)) }
    public func playFromQueue(id: Int, zone: String?) async throws { try await post(.playFromQueue, QueuePlayBody(id: id, zone: zone)) }

    public func search(_ query: String, limit: Int) async throws -> SearchResult {
        try await get(.search, query: [("q", query), ("limit", String(limit))])
    }
    public func browse(_ request: BrowseRequest) async throws -> BrowsePage { try await postDecoding(.browse, request) }
    public func play(_ request: PlayRequest) async throws -> PlayResult { try await postDecoding(.play, request) }
    public func playlists(limit: Int) async throws -> PlaylistsPage { try await get(.playlists, query: [("limit", String(limit))]) }
    public func image(key: String, width: Int?, height: Int?, format: ImageFormat) async throws -> Data {
        try await send(.image, params: ["key": key],
                       query: [("w", width.map(String.init)), ("h", height.map(String.init)), ("format", format.rawValue)])
    }

    public func librarySearch(query: String, types: [String]?, limit: Int) async throws -> LibrarySearchResult {
        try await get(.librarySearch, query: [("q", query), ("types", types?.joined(separator: ",")), ("limit", String(limit))])
    }
    public func libraryArtist(name: String) async throws -> LibraryArtistResult { try await get(.libraryArtist, query: [("name", name)]) }
    public func libraryAlbum(title: String, artist: String?) async throws -> LibraryAlbumResult {
        try await get(.libraryAlbum, query: [("title", title), ("artist", artist)])
    }
    public func libraryAlbumTracks(title: String, artist: String?, imageKey: String?) async throws -> AlbumTracksResult {
        try await get(.libraryAlbumTracks, query: [("title", title), ("artist", artist), ("image_key", imageKey)])
    }
    public func libraryRandom(limit: Int) async throws -> LibraryTracks { try await get(.libraryRandom, query: [("limit", String(limit))]) }
    public func libraryStats() async throws -> LibraryStats { try await get(.libraryStats) }
    public func libraryRebuild() async throws -> LibraryRebuildStarted {
        try decode(LibraryRebuildStarted.self, try await send(.libraryRebuild))
    }
    public func libraryRebuildStatus() async throws -> LibraryRebuildStatus { try await get(.libraryRebuildStatus) }

    public func historyRecent(window: String, zone: String?, limit: Int) async throws -> HistoryEvents {
        try await get(.historyRecent, query: [("window", window), ("zone", zone), ("limit", String(limit))])
    }
    public func historyToday() async throws -> HistoryEvents { try await get(.historyToday) }
    public func historyArtist(_ artist: String, limit: Int) async throws -> HistoryEvents {
        try await get(.historyArtist, query: [("artist", artist), ("limit", String(limit))])
    }
    public func historyAlbum(_ album: String, limit: Int) async throws -> HistoryEvents {
        try await get(.historyAlbum, query: [("album", album), ("limit", String(limit))])
    }
    public func historyLast(track: String?, album: String?) async throws -> HistoryLastResult {
        try await get(.historyLast, query: [("track", track), ("album", album)])
    }

    public func mood(name: String) async throws -> MoodText { try await get(.mood, params: ["name": name]) }
    public func listensTop(type: ListensType, period: ListensPeriod, limit: Int, source: ListenSource?) async throws -> ListensTop {
        try await get(.listensTop, query: [("type", type.rawValue), ("period", period.rawValue),
                                          ("limit", String(limit)), ("source", source?.rawValue)])
    }
    public func listensRecent(limit: Int, source: ListenSource?) async throws -> ListensRecent {
        try await get(.listensRecent, query: [("limit", String(limit)), ("source", source?.rawValue)])
    }
    public func listensLoved(limit: Int, source: ListenSource?) async throws -> ListensLoved {
        try await get(.listensLoved, query: [("limit", String(limit)), ("source", source?.rawValue)])
    }
    public func listensNow(source: ListenSource?) async throws -> ListensNow {
        try await get(.listensNow, query: [("source", source?.rawValue)])
    }

    public func hqStatus() async throws -> HQStatusInfo { try await get(.hqStatus) }
    public func hqInfo() async throws -> HQInfoResult { try await get(.hqInfo) }
    public func hqProfiles() async throws -> HQProfiles { try await get(.hqProfiles) }
    public func hqList(_ kind: HQListKind) async throws -> HQListResult { try await get(.hqList, params: ["kind": kind.rawValue]) }
    public func hqApplyProfile(_ name: String) async throws { try await post(.hqApplyProfile, NameBody(name: name)) }
    public func hqSet(_ request: HQSetRequest) async throws {
        try await post(.hqSet, params: ["setting": request.setting.rawValue], HQSetBody(request: request))
    }
    public func hqTransport(_ command: HQTransportCommand) async throws {
        _ = try await send(.hqTransport, params: ["command": command.rawValue], body: Data("{}".utf8))
    }
    public func hqSeek(_ seconds: Int) async throws { try await post(.hqSeek, SecondsBody(seconds: seconds)) }

    public func ask(_ request: AskRequest) async throws -> AskResult {
        try decode(AskResult.self, try await send(.ask, body: try encode(request), timeout: Self.askTimeout))
    }
    public func askConfirm(_ request: AskConfirmRequest) async throws -> AskResult {
        try decode(AskResult.self, try await send(.askConfirm, body: try encode(request), timeout: Self.askTimeout))
    }
}
