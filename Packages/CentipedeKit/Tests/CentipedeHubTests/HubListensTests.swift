import Foundation
import XCTest
import HQPlayerKit
import LastFM
import ListenBrainz
@testable import CentipedeHub

/// Records the calls each stub saw; shared by both stubs in a test.
private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ s: String) { lock.lock(); items.append(s); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return items }
}

private struct StubLastFM: LastFMFetching {
    let calls: Calls
    var recent: [LastFMRecentTrack] = []
    func topArtists(window: LastFMWindow, limit: Int) async throws -> [LastFMArtistRanking] {
        calls.add("lastfm.artists \(window.rawValue) \(limit)")
        return [LastFMArtistRanking(name: "A", playcount: 9, mbid: "am", url: "https://last.fm/a")]
    }
    func topAlbums(window: LastFMWindow, limit: Int) async throws -> [LastFMAlbumRanking] {
        calls.add("lastfm.albums \(window.rawValue) \(limit)")
        return [LastFMAlbumRanking(name: "R", artist: "A", playcount: 7, url: "https://last.fm/r")]
    }
    func topTracks(window: LastFMWindow, limit: Int) async throws -> [LastFMTrackRanking] {
        calls.add("lastfm.tracks \(window.rawValue) \(limit)")
        return [LastFMTrackRanking(name: "S", artist: "A", playcount: 3)]
    }
    func recentTracks(limit: Int) async throws -> [LastFMRecentTrack] {
        calls.add("lastfm.recent \(limit)")
        return recent
    }
    func lovedTracks(limit: Int) async throws -> [LastFMTrackRanking] {
        calls.add("lastfm.loved \(limit)")
        return [LastFMTrackRanking(name: "S", artist: "A", playcount: 0, mbid: "sm", url: "https://last.fm/s")]
    }
}

private struct StubListenBrainz: ListenBrainzFetching {
    let calls: Calls
    var stats = LBStats(entries: [LBStatEntry(name: "S", artist: "B", release: "R", listenCount: 4, mbid: "m")])
    var now: LBListen?
    var error: ListenBrainzError?
    func stats(_ kind: LBStatKind, range: ListenBrainzRange, count: Int) async throws -> LBStats {
        calls.add("lb.\(kind.rawValue) \(range.rawValue) \(count)")
        if let error { throw error }
        return stats
    }
    func recentListens(count: Int) async throws -> [LBListen] {
        calls.add("lb.recent \(count)")
        if let error { throw error }
        return [LBListen(track: "S", artist: "B", release: "R", listenedAt: Date(timeIntervalSince1970: 0))]
    }
    func lovedRecordings(count: Int) async throws -> [LBListen] {
        calls.add("lb.loved \(count)")
        return [LBListen(track: "S", artist: "B", recordingMBID: "m")]
    }
    func playingNow() async throws -> LBListen? {
        calls.add("lb.now")
        return now
    }
}

final class HubListensTests: XCTestCase {
    private var dir: URL!
    private var calls: Calls!

    override func setUp() async throws {
        dir = try HubFixtures.tempDir()
        calls = Calls()
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    private func configure(listenbrainz: String? = nil, lastfm: String? = nil) throws {
        if let listenbrainz {
            try listenbrainz.write(to: dir.appendingPathComponent("listenbrainz.json"), atomically: true, encoding: .utf8)
        }
        if let lastfm {
            try lastfm.write(to: dir.appendingPathComponent("lastfm.json"), atomically: true, encoding: .utf8)
        }
    }

    private let lbJSON = #"{"username":"u"}"#
    private let lfmJSON = #"{"apiKey":"k","username":"u"}"#

    private func hub(lastfm: StubLastFM? = nil, listenbrainz: StubListenBrainz? = nil) -> Hub {
        let calls = calls!
        let lfm = lastfm ?? StubLastFM(calls: calls)
        let lb = listenbrainz ?? StubListenBrainz(calls: calls)
        let ext = ExternalServices(
            makeHQPlayer: { HQPlayerClient(host: $0, port: $1) },
            makeLastFM: { _ in lfm },
            makeListenBrainz: { _, _ in lb })
        return HubFixtures.makeHub(FakeRoon(), configDir: dir, external: ext)
    }

    private func badRequest(_ body: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async -> String {
        do {
            try await body()
            XCTFail("expected bad_request", file: file, line: line)
        } catch let e as HubError {
            XCTAssertEqual(e.code, .badRequest, file: file, line: line)
            return e.message
        } catch {
            XCTFail("unexpected \(error)", file: file, line: line)
        }
        return ""
    }

    // MARK: source resolution

    func test_configuredListenSources() throws {
        XCTAssertEqual(configuredListenSources(in: dir), [])
        try configure(lastfm: lfmJSON)
        XCTAssertEqual(configuredListenSources(in: dir), [.lastfm])
        try configure(listenbrainz: lbJSON)
        XCTAssertEqual(configuredListenSources(in: dir), [.listenbrainz, .lastfm])
    }

    func test_sourceDefaultsToListenBrainzWhenBoth() async throws {
        try configure(listenbrainz: lbJSON, lastfm: lfmJSON)
        let r = try await hub().listensRecent(limit: 3, source: nil)
        XCTAssertEqual(r.source, .listenbrainz)
        XCTAssertEqual(calls.all, ["lb.recent 3"])
    }

    func test_sourceFallsBackToLastFM() async throws {
        try configure(lastfm: lfmJSON)
        let r = try await hub().listensLoved(limit: 2, source: nil)
        XCTAssertEqual(r.source, .lastfm)
        XCTAssertEqual(r.items, [ListensLovedItem(name: "S", artist: "A", mbid: "sm", url: "https://last.fm/s")])
    }

    func test_namedSourceWins() async throws {
        try configure(listenbrainz: lbJSON, lastfm: lfmJSON)
        let r = try await hub().listensLoved(limit: 2, source: .lastfm)
        XCTAssertEqual(r.source, .lastfm)
    }

    func test_noSourceConfigured400NamesBothFiles() async throws {
        let msg = await badRequest { _ = try await self.hub().listensNow(source: nil) }
        XCTAssertTrue(msg.contains("listenbrainz.json"), msg)
        XCTAssertTrue(msg.contains("lastfm.json"), msg)
        XCTAssertEqual(calls.all, [])
    }

    func test_namedSourceNotConfigured400() async throws {
        try configure(lastfm: lfmJSON)
        let msg = await badRequest { _ = try await self.hub().listensNow(source: .listenbrainz) }
        XCTAssertTrue(msg.contains("listenbrainz.json"), msg)
        XCTAssertFalse(msg.contains("lastfm.json"), msg)
    }

    func test_malformedListenBrainzConfigCountsAsUnconfigured() async throws {
        try configure(listenbrainz: #"{"token":"t0ps3cret"}"#, lastfm: lfmJSON)
        XCTAssertEqual(configuredListenSources(in: dir), [.lastfm])
        let r = try await hub().listensNow(source: nil)
        XCTAssertEqual(r.source, .lastfm)
    }

    // MARK: mapping

    func test_topTracksListenBrainzMapping() async throws {
        try configure(listenbrainz: lbJSON)
        let t = try await hub().listensTop(type: .tracks, period: .halfYear, limit: 5, source: nil)
        XCTAssertEqual(calls.all, ["lb.recordings half_yearly 5"])
        XCTAssertEqual(t.source, .listenbrainz)
        XCTAssertEqual(t.type, .tracks)
        XCTAssertEqual(t.period, .halfYear)
        XCTAssertFalse(t.pending)
        XCTAssertEqual(t.items, .tracks([ListensTrack(name: "S", artist: "B", album: "R", plays: 4, mbid: "m", url: nil)]))
    }

    func test_topAlbumsAndArtistsListenBrainzKinds() async throws {
        try configure(listenbrainz: lbJSON)
        let lb = StubListenBrainz(calls: calls, stats: LBStats(entries: [LBStatEntry(name: "R", artist: "B", listenCount: 2, mbid: "r")]))
        let h = hub(listenbrainz: lb)
        let albums = try await h.listensTop(type: .albums, period: .thisWeek, limit: 1, source: nil)
        XCTAssertEqual(albums.items, .albums([ListensAlbum(name: "R", artist: "B", plays: 2, mbid: "r", url: nil)]))
        _ = try await h.listensTop(type: .artists, period: .allTime, limit: 1, source: nil)
        XCTAssertEqual(calls.all, ["lb.releases this_week 1", "lb.artists all_time 1"])
    }

    func test_topAlbumsLastFMMapping() async throws {
        try configure(lastfm: lfmJSON)
        let t = try await hub().listensTop(type: .albums, period: .quarter, limit: 5, source: nil)
        XCTAssertEqual(calls.all, ["lastfm.albums 3month 5"])
        XCTAssertFalse(t.pending)
        XCTAssertEqual(t.items, .albums([ListensAlbum(name: "R", artist: "A", plays: 7, mbid: nil, url: "https://last.fm/r")]))
    }

    func test_lastFMPeriodMapping() async throws {
        try configure(lastfm: lfmJSON)
        let h = hub()
        for p in [ListensPeriod.week, .month, .quarter, .halfYear, .year, .allTime] {
            _ = try await h.listensTop(type: .artists, period: p, limit: 1, source: .lastfm)
        }
        XCTAssertEqual(calls.all.map { $0.split(separator: " ")[1] },
                       ["7day", "1month", "3month", "6month", "12month", "overall"])
    }

    func test_thisWeekOnLastFM400() async throws {
        try configure(listenbrainz: lbJSON, lastfm: lfmJSON)
        let msg = await badRequest { _ = try await self.hub().listensTop(type: .artists, period: .thisWeek, limit: 5, source: .lastfm) }
        XCTAssertEqual(msg, "period 'this_week' is ListenBrainz only")
        XCTAssertEqual(calls.all, [])
    }

    func test_pendingPassesThrough() async throws {
        try configure(listenbrainz: lbJSON)
        let lb = StubListenBrainz(calls: calls, stats: LBStats(entries: [], pending: true))
        let t = try await hub(listenbrainz: lb).listensTop(type: .artists, period: .thisWeek, limit: 5, source: nil)
        XCTAssertTrue(t.pending)
        XCTAssertEqual(t.items, .artists([]))
    }

    func test_recentListenBrainz() async throws {
        try configure(listenbrainz: lbJSON)
        let r = try await hub().listensRecent(limit: 1, source: nil)
        XCTAssertEqual(r.items, [ListensRecentItem(name: "S", artist: "B", album: "R", playedAt: "1970-01-01T00:00:00Z")])
    }

    func test_nowNothingPlaying() async throws {
        try configure(listenbrainz: lbJSON, lastfm: lfmJSON)
        let h = hub(lastfm: StubLastFM(calls: calls, recent: [LastFMRecentTrack(name: "Old", artist: "A", playedAt: Date())]))
        let lb = try await h.listensNow(source: .listenbrainz)
        XCTAssertEqual(lb, ListensNow(source: .listenbrainz, item: nil))
        let lfm = try await h.listensNow(source: .lastfm)
        XCTAssertEqual(lfm, ListensNow(source: .lastfm, item: nil))
    }

    func test_nowListenBrainzPlaying() async throws {
        try configure(listenbrainz: lbJSON)
        let lb = StubListenBrainz(calls: calls, now: LBListen(track: "S", artist: "B", release: "R"))
        let n = try await hub(listenbrainz: lb).listensNow(source: nil)
        XCTAssertEqual(n.item, ListensNowItem(name: "S", artist: "B", album: "R"))
    }

    func test_nowLastFMUsesUndatedRecent() async throws {
        try configure(lastfm: lfmJSON)
        let lfm = StubLastFM(calls: calls, recent: [
            LastFMRecentTrack(name: "Now", artist: "A", album: "R", playedAt: nil),
            LastFMRecentTrack(name: "Old", artist: "A", playedAt: Date()),
        ])
        let n = try await hub(lastfm: lfm).listensNow(source: nil)
        XCTAssertEqual(n.item, ListensNowItem(name: "Now", artist: "A", album: "R"))
        // Two, so Last.fm always answers with an array (a lone track may come back as an object).
        XCTAssertEqual(calls.all, ["lastfm.recent 2"])
    }

    func test_recentLastFMDropsNowPlaying() async throws {
        try configure(lastfm: lfmJSON)
        let lfm = StubLastFM(calls: calls, recent: [
            LastFMRecentTrack(name: "Now", artist: "A", playedAt: nil),
            LastFMRecentTrack(name: "Old", artist: "A", playedAt: Date(timeIntervalSince1970: 60)),
        ])
        let r = try await hub(lastfm: lfm).listensRecent(limit: 2, source: nil)
        XCTAssertEqual(r.items, [ListensRecentItem(name: "Old", artist: "A", album: nil, playedAt: "1970-01-01T00:01:00Z")])
    }

    func test_rateLimitedIsUpstream() async throws {
        try configure(listenbrainz: #"{"username":"u","token":"t0ps3cret"}"#)
        let lb = StubListenBrainz(calls: calls, error: .rateLimited(retryIn: 7))
        do {
            _ = try await hub(listenbrainz: lb).listensRecent(limit: 1, source: nil)
            XCTFail("expected error")
        } catch let e as HubError {
            XCTAssertEqual(e.code, .upstreamError)
            XCTAssertTrue(e.message.contains("retry in 7"), e.message)
            XCTAssertFalse(e.message.contains("t0ps3cret"))
        }
    }

    func test_hubSharesOneSpacerAcrossClients() async throws {
        try configure(listenbrainz: lbJSON)
        let seen = SpacerBox()
        let calls = calls!
        let ext = ExternalServices(
            makeHQPlayer: { HQPlayerClient(host: $0, port: $1) },
            makeLastFM: { _ in StubLastFM(calls: calls) },
            makeListenBrainz: { _, spacer in seen.add(spacer); return StubListenBrainz(calls: calls) })
        let h = HubFixtures.makeHub(FakeRoon(), configDir: dir, external: ext)
        _ = try await h.listensNow(source: nil)
        _ = try await h.listensNow(source: nil)
        XCTAssertEqual(seen.count, 2)
        XCTAssertTrue(seen.allSame)
    }
}

private final class SpacerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var spacers: [RequestSpacer] = []
    func add(_ s: RequestSpacer) { lock.lock(); spacers.append(s); lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return spacers.count }
    var allSame: Bool {
        lock.lock(); defer { lock.unlock() }
        return spacers.allSatisfy { $0 === spacers.first }
    }
}
