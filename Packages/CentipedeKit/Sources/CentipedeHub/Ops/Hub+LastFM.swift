import Foundation
import LastFM

extension Hub {
    public func lastfm(kind: LastFMKind, window: String, limit: Int) async throws -> LastFMSummary {
        let file = configDir.appendingPathComponent("lastfm.json", isDirectory: false)
        guard let cfg = LastFMConfig.load(from: file) else {
            throw HubError(.badRequest,
                "Last.fm not configured. Create \(file.path) with " +
                "{\"apiKey\": \"...\", \"username\": \"...\"} (key from https://www.last.fm/api/account/create).")
        }
        guard let win = LastFMWindow(rawValue: window) else {
            let valid = LastFMWindow.allCases.map(\.rawValue).joined(separator: ", ")
            throw HubError(.badRequest, "Invalid window '\(window)'. Allowed: \(valid)")
        }
        let n = max(1, min(200, limit))
        let lfm = external.makeLastFM(cfg)
        do {
            switch kind {
            case .artists:
                let items = try await lfm.topArtists(window: win, limit: n)
                return LastFMSummary(window: win.rawValue, items: .artists(
                    items.map { LastFMArtistItem(name: $0.name, playcount: $0.playcount, url: $0.url) }))
            case .albums:
                let items = try await lfm.topAlbums(window: win, limit: n)
                return LastFMSummary(window: win.rawValue, items: .albums(
                    items.map { LastFMTopItem(name: $0.name, artist: $0.artist, playcount: $0.playcount, url: $0.url) }))
            case .tracks:
                let items = try await lfm.topTracks(window: win, limit: n)
                return LastFMSummary(window: win.rawValue, items: .tracks(
                    items.map { LastFMTopItem(name: $0.name, artist: $0.artist, playcount: $0.playcount, url: $0.url) }))
            case .recent:
                let items = try await lfm.recentTracks(limit: n)
                let fmt = ISO8601DateFormatter()
                return LastFMSummary(items: .recent(items.map {
                    LastFMRecentItem(name: $0.name, artist: $0.artist, album: $0.album,
                                     playedAt: $0.playedAt.map { fmt.string(from: $0) }, url: $0.url)
                }))
            case .loved:
                let items = try await lfm.lovedTracks(limit: n)
                return LastFMSummary(items: .loved(
                    items.map { LastFMLovedItem(name: $0.name, artist: $0.artist, url: $0.url) }))
            }
        } catch let LastFMClient.LastFMError.apiError(code, message) {
            throw HubError(.upstreamError, "Last.fm API error \(code): \(message)")
        } catch {
            throw HubError(.upstreamError, "Last.fm request failed: \(error.localizedDescription)")
        }
    }
}
