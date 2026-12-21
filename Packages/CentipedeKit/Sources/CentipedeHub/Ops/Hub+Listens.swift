import Foundation
import LastFM
import ListenBrainz

/// The user's scrobble-service stats, from ListenBrainz or Last.fm. Config
/// files are read on every call, so a newly added one needs no restart.
extension Hub {
    public func listensTop(type: ListensType, period: ListensPeriod, limit: Int, source: ListenSource?) async throws -> ListensTop {
        let n = Self.clampListensLimit(limit)
        switch try resolveListenSource(source) {
        case .listenbrainz(let lb):
            let kind: LBStatKind = switch type {
            case .artists: .artists
            case .albums: .releases
            case .tracks: .recordings
            }
            let stats = try await listenBrainzCall { try await lb.stats(kind, range: period.listenBrainzRange, count: n) }
            let e = stats.entries
            let items: ListensTop.Items = switch type {
            case .artists: .artists(e.map { ListensArtist(name: $0.name, plays: $0.listenCount, mbid: $0.mbid) })
            case .albums: .albums(e.map { ListensAlbum(name: $0.name, artist: $0.artist ?? "", plays: $0.listenCount, mbid: $0.mbid) })
            case .tracks: .tracks(e.map {
                ListensTrack(name: $0.name, artist: $0.artist ?? "", album: $0.release, plays: $0.listenCount, mbid: $0.mbid)
            })
            }
            return ListensTop(source: .listenbrainz, type: type, period: period, pending: stats.pending, items: items)

        case .lastfm(let lfm):
            guard let window = period.lastFMWindow else {
                throw HubError(.badRequest, "period '\(period.rawValue)' is ListenBrainz only")
            }
            let items: ListensTop.Items = try await lastFMCall {
                switch type {
                case .artists:
                    return .artists(try await lfm.topArtists(window: window, limit: n).map {
                        ListensArtist(name: $0.name, plays: $0.playcount, mbid: $0.mbid, url: $0.url)
                    })
                case .albums:
                    return .albums(try await lfm.topAlbums(window: window, limit: n).map {
                        ListensAlbum(name: $0.name, artist: $0.artist, plays: $0.playcount, mbid: $0.mbid, url: $0.url)
                    })
                case .tracks:
                    return .tracks(try await lfm.topTracks(window: window, limit: n).map {
                        ListensTrack(name: $0.name, artist: $0.artist, plays: $0.playcount, mbid: $0.mbid, url: $0.url)
                    })
                }
            }
            return ListensTop(source: .lastfm, type: type, period: period, items: items)
        }
    }

    public func listensRecent(limit: Int, source: ListenSource?) async throws -> ListensRecent {
        let n = Self.clampListensLimit(limit)
        let fmt = ISO8601DateFormatter()
        switch try resolveListenSource(source) {
        case .listenbrainz(let lb):
            let listens = try await listenBrainzCall { try await lb.recentListens(count: n) }
            return ListensRecent(source: .listenbrainz, items: listens.map {
                ListensRecentItem(name: $0.track, artist: $0.artist, album: $0.release, playedAt: $0.listenedAt.map(fmt.string(from:)))
            })
        case .lastfm(let lfm):
            let tracks = try await lastFMCall { try await lfm.recentTracks(limit: n) }
            // The undated entry is what's playing now, not a listen.
            return ListensRecent(source: .lastfm, items: tracks.compactMap { t in
                t.playedAt.map { ListensRecentItem(name: t.name, artist: t.artist, album: t.album, playedAt: fmt.string(from: $0)) }
            })
        }
    }

    public func listensLoved(limit: Int, source: ListenSource?) async throws -> ListensLoved {
        let n = Self.clampListensLimit(limit)
        switch try resolveListenSource(source) {
        case .listenbrainz(let lb):
            let loved = try await listenBrainzCall { try await lb.lovedRecordings(count: n) }
            return ListensLoved(source: .listenbrainz, items: loved.map {
                ListensLovedItem(name: $0.track, artist: $0.artist, mbid: $0.recordingMBID)
            })
        case .lastfm(let lfm):
            let loved = try await lastFMCall { try await lfm.lovedTracks(limit: n) }
            return ListensLoved(source: .lastfm, items: loved.map {
                ListensLovedItem(name: $0.name, artist: $0.artist, mbid: $0.mbid, url: $0.url)
            })
        }
    }

    public func listensNow(source: ListenSource?) async throws -> ListensNow {
        switch try resolveListenSource(source) {
        case .listenbrainz(let lb):
            let now = try await listenBrainzCall { try await lb.playingNow() }
            return ListensNow(source: .listenbrainz, item: now.map { ListensNowItem(name: $0.track, artist: $0.artist, album: $0.release) })
        case .lastfm(let lfm):
            // Two, not one: with a single result Last.fm may send `track` as an
            // object instead of an array. The undated entry is the one playing.
            let recent = try await lastFMCall { try await lfm.recentTracks(limit: 2) }
            let now = recent.first { $0.playedAt == nil }
            return ListensNow(source: .lastfm, item: now.map { ListensNowItem(name: $0.name, artist: $0.artist, album: $0.album) })
        }
    }

    // MARK: - Helpers

    private enum ResolvedListenSource {
        case listenbrainz(any ListenBrainzFetching)
        case lastfm(any LastFMFetching)
    }

    static func clampListensLimit(_ limit: Int) -> Int { max(1, min(200, limit)) }

    /// The named source, or the first configured one. Unconfigured sources
    /// are a 400 with the setup hint.
    private func resolveListenSource(_ requested: ListenSource?) throws -> ResolvedListenSource {
        let configured = configuredListenSources(in: configDir)
        let source: ListenSource
        if let requested {
            guard configured.contains(requested) else {
                throw HubError(.badRequest, "\(requested.displayName) isn't set up: \(requested.setupHint(configDir: configDir)).")
            }
            source = requested
        } else if let first = configured.first {
            source = first
        } else {
            let hints = ListenSource.allCases.map { $0.setupHint(configDir: configDir) }
            throw HubError(.badRequest, "No listening service is set up: \(hints.joined(separator: ", or ")).")
        }
        let file = configDir.appendingPathComponent(source.configFile, isDirectory: false)
        switch source {
        case .listenbrainz:
            guard let cfg = ListenBrainzConfig.load(from: file) else {
                throw HubError(.badRequest, "ListenBrainz isn't set up: \(source.setupHint(configDir: configDir)).")
            }
            return .listenbrainz(external.makeListenBrainz(cfg, listenBrainzSpacer))
        case .lastfm:
            guard let cfg = LastFMConfig.load(from: file) else {
                throw HubError(.badRequest, "Last.fm isn't set up: \(source.setupHint(configDir: configDir)).")
            }
            return .lastfm(external.makeLastFM(cfg))
        }
    }

    private func listenBrainzCall<T>(_ body: () async throws -> T) async throws -> T {
        do { return try await body() }
        catch let e as ListenBrainzError { throw HubError(.upstreamError, e.description) }
        catch let e as HubError { throw e }
        catch { throw HubError(.upstreamError, "ListenBrainz request failed: \(error.localizedDescription)") }
    }

    private func lastFMCall<T>(_ body: () async throws -> T) async throws -> T {
        do { return try await body() }
        catch let LastFMClient.LastFMError.apiError(code, message) {
            throw HubError(.upstreamError, "Last.fm API error \(code): \(message)")
        }
        catch let e as HubError { throw e }
        catch { throw HubError(.upstreamError, "Last.fm request failed: \(error.localizedDescription)") }
    }
}

extension ListenSource {
    var displayName: String {
        switch self {
        case .listenbrainz: return "ListenBrainz"
        case .lastfm: return "Last.fm"
        }
    }
}

extension ListensPeriod {
    var listenBrainzRange: ListenBrainzRange {
        switch self {
        case .week: return .week
        case .month: return .month
        case .quarter: return .quarter
        case .halfYear: return .halfYearly
        case .year: return .year
        case .allTime: return .allTime
        case .thisWeek: return .thisWeek
        case .thisMonth: return .thisMonth
        case .thisYear: return .thisYear
        }
    }

    /// nil for the ListenBrainz-only `this_*` periods.
    var lastFMWindow: LastFMWindow? {
        switch self {
        case .week: return .sevenDay
        case .month: return .oneMonth
        case .quarter: return .threeMonth
        case .halfYear: return .sixMonth
        case .year: return .twelveMonth
        case .allTime: return .overall
        case .thisWeek, .thisMonth, .thisYear: return nil
        }
    }
}
