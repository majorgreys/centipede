import Foundation
import os

private let log = Logger(subsystem: "io.github.majorgreys.centipede", category: "lastfm-client")

/// Read-only Last.fm REST API client. Wraps `user.getTop*`,
/// `user.getRecentTracks`, and `user.getLovedTracks` — the methods needed to
/// summarize a Last.fm profile into mood-source data without write/auth.
///
/// All methods return projected domain types (see Models.swift). The wire
/// format is JSON with `format=json`; envelopes vary per method, so each
/// method has its own small decoding path that probes JSONSerialization
/// rather than building a giant Codable graph for every nested key.
public actor LastFMClient {
    public enum LastFMError: Error, Equatable {
        case invalidResponse
        case apiError(code: Int, message: String)
        case missingPayload(String)
    }

    private let config: LastFMConfig
    private let session: URLSession
    private let baseURL = URL(string: "https://ws.audioscrobbler.com/2.0/")!

    public init(config: LastFMConfig, session: URLSession = .shared) {
        self.config = config
        self.session = session
    }

    // MARK: - Public methods

    /// `user.getTopArtists` — top artists for a window.
    public func topArtists(window: LastFMWindow = .threeMonth, limit: Int = 50) async throws -> [LastFMArtistRanking] {
        let json = try await get(method: "user.getTopArtists", params: [
            "user": config.username,
            "period": window.rawValue,
            "limit": String(limit),
        ])
        guard let topartists = json["topartists"] as? [String: Any],
              let artistsArray = topartists["artist"] as? [[String: Any]]
        else {
            throw LastFMError.missingPayload("topartists.artist")
        }
        return artistsArray.compactMap(LastFMArtistRanking.decode)
    }

    /// `user.getTopAlbums` — top albums for a window.
    public func topAlbums(window: LastFMWindow = .threeMonth, limit: Int = 50) async throws -> [LastFMAlbumRanking] {
        let json = try await get(method: "user.getTopAlbums", params: [
            "user": config.username,
            "period": window.rawValue,
            "limit": String(limit),
        ])
        guard let topalbums = json["topalbums"] as? [String: Any],
              let albumsArray = topalbums["album"] as? [[String: Any]]
        else {
            throw LastFMError.missingPayload("topalbums.album")
        }
        return albumsArray.compactMap(LastFMAlbumRanking.decode)
    }

    /// `user.getTopTracks` — top tracks for a window.
    public func topTracks(window: LastFMWindow = .threeMonth, limit: Int = 50) async throws -> [LastFMTrackRanking] {
        let json = try await get(method: "user.getTopTracks", params: [
            "user": config.username,
            "period": window.rawValue,
            "limit": String(limit),
        ])
        guard let toptracks = json["toptracks"] as? [String: Any],
              let tracksArray = toptracks["track"] as? [[String: Any]]
        else {
            throw LastFMError.missingPayload("toptracks.track")
        }
        return tracksArray.compactMap(LastFMTrackRanking.decode)
    }

    /// `user.getRecentTracks` — most recent N scrobbles.
    public func recentTracks(limit: Int = 50) async throws -> [LastFMRecentTrack] {
        let json = try await get(method: "user.getRecentTracks", params: [
            "user": config.username,
            "limit": String(limit),
        ])
        guard let recenttracks = json["recenttracks"] as? [String: Any],
              let tracksArray = recenttracks["track"] as? [[String: Any]]
        else {
            throw LastFMError.missingPayload("recenttracks.track")
        }
        return tracksArray.compactMap(LastFMRecentTrack.decode)
    }

    /// `user.getLovedTracks` — the user's hearted tracks.
    public func lovedTracks(limit: Int = 50) async throws -> [LastFMTrackRanking] {
        let json = try await get(method: "user.getLovedTracks", params: [
            "user": config.username,
            "limit": String(limit),
        ])
        guard let loved = json["lovedtracks"] as? [String: Any],
              let tracksArray = loved["track"] as? [[String: Any]]
        else {
            throw LastFMError.missingPayload("lovedtracks.track")
        }
        return tracksArray.compactMap(LastFMTrackRanking.decode)
    }

    // MARK: - HTTP plumbing

    private func get(method: String, params: [String: String]) async throws -> [String: Any] {
        guard var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw LastFMError.invalidResponse
        }
        var allParams = params
        allParams["method"] = method
        allParams["api_key"] = config.apiKey
        allParams["format"] = "json"
        comps.queryItems = allParams.sorted(by: { $0.key < $1.key }).map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = comps.url else {
            throw LastFMError.invalidResponse
        }
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse else {
            throw LastFMError.invalidResponse
        }
        // Last.fm returns 200 for soft errors with an `error` key in the body
        // and HTTP 4xx for transport-level issues. Decode first so we can
        // surface the API's error message regardless of HTTP code.
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if let errCode = json["error"] as? Int {
            let message = (json["message"] as? String) ?? "unknown"
            log.error("lastfm \(method, privacy: .public) -> error \(errCode): \(message, privacy: .public)")
            throw LastFMError.apiError(code: errCode, message: message)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw LastFMError.apiError(code: http.statusCode, message: HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
        }
        return json
    }
}
