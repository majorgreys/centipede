import Foundation

/// A complete HTTP answer before it is put on the wire.
struct HubHTTPResponse: Sendable {
    var status: Int
    var contentType: String?
    var body: Data

    static func json<T: Encodable>(_ value: T, status: Int = 200) throws -> HubHTTPResponse {
        HubHTTPResponse(status: status, contentType: "application/json", body: try HubJSON.encoder.encode(value))
    }

    static let empty = HubHTTPResponse(status: 200, contentType: nil, body: Data())

    /// `{"error":{"code","message"}}` with the code's status.
    static func error(_ error: HubError) -> HubHTTPResponse {
        let data = (try? HubJSON.encoder.encode(HubErrorBody(error))) ?? Data()
        return HubHTTPResponse(status: error.httpStatus, contentType: "application/json", body: data)
    }
}

/// Turns a matched route (from `Routes.match`) plus its query and body into
/// one `HubAPI` call and its response. Absent optional parameters get the
/// same defaults as today's CLI.
enum HubRouter {
    static let defaultPlaylistsLimit = 100
    static let defaultLibrarySearchLimit = 25
    static let defaultLibraryRandomLimit = 1
    static let defaultHistoryWindow = "1d"
    static let defaultHistoryLimit = 100
    static let defaultListensPeriod = ListensPeriod.month
    static let defaultListensLimit = 50

    /// Runs the call. Contract errors map to their status; malformed input
    /// is `400 bad_request`; anything else the hub throws is `502 upstream_error`.
    static func dispatch(_ method: HubAPIMethod, params: [String: String], query: [String: String],
                         body: Data, api: HubAPI) async -> HubHTTPResponse {
        do {
            return try await call(method, Request(params: params, query: query, body: body), api: api)
        } catch let e as HubError {
            return .error(e)
        } catch let e as BadRequest {
            return .error(HubError(.badRequest, e.message))
        } catch {
            return .error(HubError(.upstreamError, String(describing: error)))
        }
    }

    struct BadRequest: Error { let message: String }

    struct Request {
        let params: [String: String]
        let query: [String: String]
        let body: Data

        func required(_ name: String) throws -> String {
            guard let v = query[name], !v.isEmpty else { throw BadRequest(message: "missing query parameter '\(name)'") }
            return v
        }

        func optional(_ name: String) -> String? {
            guard let v = query[name], !v.isEmpty else { return nil }
            return v
        }

        func int(_ name: String) throws -> Int? {
            guard let raw = optional(name) else { return nil }
            guard let v = Int(raw) else { throw BadRequest(message: "query parameter '\(name)' must be an integer") }
            return v
        }

        /// A required query parameter that must be one of `T`'s raw values.
        func enumValue<T: RawRepresentable & CaseIterable>(_ name: String, _: T.Type) throws -> T where T.RawValue == String {
            let raw = try required(name)
            return try parse(name, raw, T.self)
        }

        func optionalEnum<T: RawRepresentable & CaseIterable>(_ name: String, _: T.Type) throws -> T? where T.RawValue == String {
            guard let raw = optional(name) else { return nil }
            return try parse(name, raw, T.self)
        }

        private func parse<T: RawRepresentable & CaseIterable>(_ name: String, _ raw: String, _: T.Type) throws -> T where T.RawValue == String {
            guard let v = T(rawValue: raw) else {
                let allowed = T.allCases.map(\.rawValue).joined(separator: ", ")
                throw BadRequest(message: "unknown \(name) '\(raw)' (allowed: \(allowed))")
            }
            return v
        }

        func param(_ name: String) throws -> String {
            guard let v = params[name] else { throw BadRequest(message: "missing path parameter '\(name)'") }
            return v
        }

        func decode<T: Decodable>(_ type: T.Type, userInfo: [CodingUserInfoKey: Any] = [:]) throws -> T {
            let decoder = HubJSON.decoder
            decoder.userInfo = userInfo
            // A POST with no body reads as `{}` so all-optional bodies may be omitted.
            do {
                return try decoder.decode(T.self, from: body.isEmpty ? Data("{}".utf8) : body)
            } catch let e as DecodingError {
                throw BadRequest(message: "invalid request body: \(Self.describe(e))")
            }
        }

        private static func describe(_ e: DecodingError) -> String {
            func path(_ p: [CodingKey]) -> String { p.map(\.stringValue).joined(separator: ".") }
            switch e {
            case .keyNotFound(let key, let ctx): return "missing field '\(path(ctx.codingPath + [key]))'"
            case .typeMismatch(_, let ctx), .valueNotFound(_, let ctx):
                return "wrong type for '\(path(ctx.codingPath))'"
            case .dataCorrupted(let ctx):
                return ctx.codingPath.isEmpty ? ctx.debugDescription : "invalid value for '\(path(ctx.codingPath))'"
            @unknown default: return "malformed JSON"
            }
        }
    }

    // MARK: bodies

    private struct ZoneBody: Decodable { let zone: String }
    private struct OutputsBody: Decodable { let outputs: [String] }
    private struct TransferBody: Decodable { let from: String; let to: String }
    private struct TransportBody: Decodable { let command: TransportCommand; let zone: String? }
    private struct SeekBody: Decodable { let seconds: Int; let zone: String? }
    private struct ZoneOutputBody: Decodable { let zone: String?; let output: String? }
    private struct MuteBody: Decodable { let muted: Bool; let zone: String?; let output: String? }
    private struct RepeatBody: Decodable { let mode: RepeatMode; let zone: String? }
    private struct OnBody: Decodable { let on: Bool; let zone: String? }
    private struct QueuePlayBody: Decodable {
        let queueItemId: Int; let zone: String?
        private enum CodingKeys: String, CodingKey { case queueItemId = "queue_item_id", zone }
    }
    private struct NameBody: Decodable { let name: String }
    private struct SecondsBody: Decodable { let seconds: Int }
    static let maxAskTextLength = 1000
    private struct HQSetBody: Decodable {
        static let settingKey = CodingUserInfoKey(rawValue: "hqSetting")!
        let request: HQSetRequest
        init(from decoder: Decoder) throws {
            guard let setting = decoder.userInfo[Self.settingKey] as? HQSetting else {
                throw BadRequest(message: "unknown HQPlayer setting")
            }
            request = try HQSetRequest.decodeBody(setting: setting, from: decoder)
        }
    }

    // MARK: dispatch

    private static func call(_ method: HubAPIMethod, _ r: Request, api: HubAPI) async throws -> HubHTTPResponse {
        switch method {
        case .health: return try .json(try await api.health())

        case .zones: return try .json(try await api.zones())
        case .nowPlaying: return try .json(try await api.nowPlaying(zone: r.optional("zone")))
        case .queue:
            return try .json(try await api.queue(zone: r.optional("zone"), limit: try r.int("limit") ?? Routes.defaultQueueLimit))
        case .selectZone: try await api.selectZone(try r.decode(ZoneBody.self).zone); return .empty
        case .group: try await api.group(outputs: try r.decode(OutputsBody.self).outputs); return .empty
        case .ungroup: try await api.ungroup(outputs: try r.decode(OutputsBody.self).outputs); return .empty
        case .transfer:
            let b = try r.decode(TransferBody.self)
            try await api.transfer(from: b.from, to: b.to); return .empty

        case .transport:
            let b = try r.decode(TransportBody.self)
            try await api.transport(b.command, zone: b.zone); return .empty
        case .seek:
            let b = try r.decode(SeekBody.self)
            try await api.seek(seconds: b.seconds, zone: b.zone); return .empty
        case .setVolume:
            let change = try r.decode(VolumeChange.self)
            let b = try r.decode(ZoneOutputBody.self)
            try await api.setVolume(change, zone: b.zone, output: b.output); return .empty
        case .setMute:
            let b = try r.decode(MuteBody.self)
            try await api.setMute(b.muted, zone: b.zone, output: b.output); return .empty
        case .setRepeat:
            let b = try r.decode(RepeatBody.self)
            try await api.setRepeat(b.mode, zone: b.zone); return .empty
        case .setShuffle:
            let b = try r.decode(OnBody.self)
            try await api.setShuffle(b.on, zone: b.zone); return .empty
        case .setAutoRadio:
            let b = try r.decode(OnBody.self)
            try await api.setAutoRadio(b.on, zone: b.zone); return .empty
        case .playFromQueue:
            let b = try r.decode(QueuePlayBody.self)
            try await api.playFromQueue(id: b.queueItemId, zone: b.zone); return .empty

        case .search:
            return try .json(try await api.search(try r.required("q"), limit: try r.int("limit") ?? Routes.defaultSearchLimit))
        case .browse: return try .json(try await api.browse(try r.decode(BrowseRequest.self)))
        case .play: return try .json(try await api.play(try r.decode(PlayRequest.self)))
        case .playlists: return try .json(try await api.playlists(limit: try r.int("limit") ?? defaultPlaylistsLimit))
        case .image:
            let format: ImageFormat
            if let raw = r.optional("format") {
                guard let f = ImageFormat(rawValue: raw) else { throw BadRequest(message: "unknown image format '\(raw)'") }
                format = f
            } else {
                format = .jpeg
            }
            let data = try await api.image(key: try r.param("key"), width: try r.int("w"), height: try r.int("h"), format: format)
            return HubHTTPResponse(status: 200, contentType: format == .png ? "image/png" : "image/jpeg", body: data)

        case .librarySearch:
            let types = r.optional("types").map {
                $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            }
            return try .json(try await api.librarySearch(query: try r.required("q"), types: types,
                                                         limit: try r.int("limit") ?? defaultLibrarySearchLimit))
        case .libraryArtist: return try .json(try await api.libraryArtist(name: try r.required("name")))
        case .libraryAlbum:
            return try .json(try await api.libraryAlbum(title: try r.required("title"), artist: r.optional("artist")))
        case .libraryAlbumTracks:
            return try .json(try await api.libraryAlbumTracks(title: try r.required("title"), artist: r.optional("artist"),
                                                              imageKey: r.optional("image_key")))
        case .libraryRandom: return try .json(try await api.libraryRandom(limit: try r.int("limit") ?? defaultLibraryRandomLimit))
        case .libraryStats: return try .json(try await api.libraryStats())
        case .libraryRebuild:
            let route = Routes.all.first { $0.method == .libraryRebuild }
            return try .json(try await api.libraryRebuild(), status: route?.successStatus ?? 202)
        case .libraryRebuildStatus: return try .json(try await api.libraryRebuildStatus())

        case .historyRecent:
            return try .json(try await api.historyRecent(window: r.optional("window") ?? defaultHistoryWindow,
                                                         zone: r.optional("zone"),
                                                         limit: try r.int("limit") ?? defaultHistoryLimit))
        case .historyToday: return try .json(try await api.historyToday())
        case .historyArtist:
            return try .json(try await api.historyArtist(try r.required("artist"), limit: try r.int("limit") ?? defaultHistoryLimit))
        case .historyAlbum:
            return try .json(try await api.historyAlbum(try r.required("album"), limit: try r.int("limit") ?? defaultHistoryLimit))
        case .historyLast:
            return try .json(try await api.historyLast(track: r.optional("track"), album: r.optional("album")))

        case .mood: return try .json(try await api.mood(name: try r.param("name")))
        case .listensTop:
            return try .json(try await api.listensTop(
                type: try r.enumValue("type", ListensType.self),
                period: try r.optionalEnum("period", ListensPeriod.self) ?? defaultListensPeriod,
                limit: try r.int("limit") ?? defaultListensLimit,
                source: try r.optionalEnum("source", ListenSource.self)))
        case .listensRecent:
            return try .json(try await api.listensRecent(limit: try r.int("limit") ?? defaultListensLimit,
                                                         source: try r.optionalEnum("source", ListenSource.self)))
        case .listensLoved:
            return try .json(try await api.listensLoved(limit: try r.int("limit") ?? defaultListensLimit,
                                                        source: try r.optionalEnum("source", ListenSource.self)))
        case .listensNow:
            return try .json(try await api.listensNow(source: try r.optionalEnum("source", ListenSource.self)))

        case .hqStatus: return try .json(try await api.hqStatus())
        case .hqInfo: return try .json(try await api.hqInfo())
        case .hqProfiles: return try .json(try await api.hqProfiles())
        case .hqList:
            let raw = try r.param("kind")
            guard let kind = HQListKind(rawValue: raw) else { throw BadRequest(message: "unknown list '\(raw)'") }
            return try .json(try await api.hqList(kind))
        case .hqApplyProfile: try await api.hqApplyProfile(try r.decode(NameBody.self).name); return .empty
        case .hqSet:
            let raw = try r.param("setting")
            guard let setting = HQSetting(rawValue: raw) else { throw BadRequest(message: "unknown setting '\(raw)'") }
            try await api.hqSet(try r.decode(HQSetBody.self, userInfo: [HQSetBody.settingKey: setting]).request)
            return .empty
        case .hqTransport:
            let raw = try r.param("command")
            guard let command = HQTransportCommand(rawValue: raw) else { throw BadRequest(message: "unknown command '\(raw)'") }
            try await api.hqTransport(command); return .empty
        case .hqSeek: try await api.hqSeek(try r.decode(SecondsBody.self).seconds); return .empty

        case .ask:
            let b = try r.decode(AskRequest.self)
            let text = b.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw BadRequest(message: "text must not be empty") }
            guard text.count <= maxAskTextLength else {
                throw BadRequest(message: "text must be at most \(maxAskTextLength) characters")
            }
            return try .json(try await api.ask(AskRequest(text: text, zone: b.zone)))
        case .askConfirm: return try .json(try await api.askConfirm(try r.decode(AskConfirmRequest.self)))
        }
    }
}
