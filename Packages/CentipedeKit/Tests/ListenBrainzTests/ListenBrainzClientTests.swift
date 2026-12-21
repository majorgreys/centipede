import Foundation
import XCTest
@testable import ListenBrainz

/// Response bodies are trimmed copies of what api.listenbrainz.org returned
/// on 2026-12-21.
final class ListenBrainzClientTests: XCTestCase {
    private let ua = "Centipede/test ( https://github.com/majorgreys/centipede )"

    private func client(token: String? = nil, _ table: [String: StubURLProtocol.Canned]) -> ListenBrainzClient {
        StubURLProtocol.reset(table)
        return ListenBrainzClient(config: ListenBrainzConfig(username: "u", token: token),
                                  spacer: RequestSpacer(interval: 0), userAgent: ua,
                                  session: StubURLProtocol.session())
    }

    private func query(_ r: URLRequest) -> [String: String] {
        let items = URLComponents(url: r.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
    }

    func test_statsArtistsDecodes() async throws {
        let c = client(["/1/stats/user/u/artists": .init(body: """
            {"payload":{"artists":[
              {"artist_mbid":"m1","artist_name":"A","listen_count":10},
              {"artist_name":"B","listen_count":3}
            ],"count":2,"range":"month","user_id":"u"}}
            """)])
        let s = try await c.stats(.artists, range: .month, count: 5)
        XCTAssertFalse(s.pending)
        XCTAssertEqual(s.entries, [
            LBStatEntry(name: "A", artist: nil, release: nil, listenCount: 10, mbid: "m1"),
            LBStatEntry(name: "B", artist: nil, release: nil, listenCount: 3, mbid: nil),
        ])
        let r = try XCTUnwrap(StubURLProtocol.requests.first)
        XCTAssertEqual(r.url?.host, "api.listenbrainz.org")
        XCTAssertEqual(query(r), ["range": "month", "count": "5"])
    }

    func test_statsReleasesDecodes() async throws {
        let c = client(["/1/stats/user/u/releases": .init(body: """
            {"payload":{"releases":[{"artist_mbids":[],"artist_name":"A","listen_count":4,"release_mbid":"","release_name":"R"}]}}
            """)])
        let s = try await c.stats(.releases, range: .halfYearly, count: 1)
        XCTAssertEqual(s.entries, [LBStatEntry(name: "R", artist: "A", release: nil, listenCount: 4, mbid: nil)])
        XCTAssertEqual(query(try XCTUnwrap(StubURLProtocol.requests.first))["range"], "half_yearly")
    }

    func test_statsRecordingsDecodes() async throws {
        let c = client(["/1/stats/user/u/recordings": .init(body: """
            {"payload":{"recordings":[{"artist_mbids":["a"],"artist_name":"B","listen_count":4,
              "recording_mbid":"m","release_mbid":"r","release_name":"R","track_name":"S"}]}}
            """)])
        let s = try await c.stats(.recordings, range: .year, count: 1)
        XCTAssertEqual(s.entries, [LBStatEntry(name: "S", artist: "B", release: "R", listenCount: 4, mbid: "m")])
    }

    func test_stats204IsPending() async throws {
        let c = client(["/1/stats/user/u/artists": .init(status: 204)])
        let s = try await c.stats(.artists, range: .thisWeek, count: 5)
        XCTAssertTrue(s.pending)
        XCTAssertEqual(s.entries, [])
    }

    func test_recentListensDecodes() async throws {
        let c = client(["/1/user/u/listens": .init(body: """
            {"payload":{"count":2,"user_id":"u","listens":[
              {"listened_at":1734790000,"recording_msid":"x","track_metadata":{
                "artist_name":"B","track_name":"S","release_name":"R",
                "additional_info":{"recording_mbid":"from-info"},
                "mbid_mapping":{"recording_mbid":"from-mapping"}}},
              {"listened_at":1734780000,"track_metadata":{"artist_name":"C","track_name":"T",
                "additional_info":{"recording_mbid":"only-info"}}}
            ]}}
            """)])
        let l = try await c.recentListens(count: 2)
        XCTAssertEqual(l, [
            LBListen(track: "S", artist: "B", release: "R",
                     listenedAt: Date(timeIntervalSince1970: 1734790000), recordingMBID: "from-mapping"),
            LBListen(track: "T", artist: "C", release: nil,
                     listenedAt: Date(timeIntervalSince1970: 1734780000), recordingMBID: "only-info"),
        ])
        XCTAssertEqual(query(try XCTUnwrap(StubURLProtocol.requests.first)), ["count": "2"])
    }

    func test_lovedDecodes() async throws {
        let c = client(["/1/feedback/user/u/get-feedback": .init(body: """
            {"count":2,"feedback":[
              {"created":1,"recording_mbid":"m","score":1,"track_metadata":{"artist_name":"B","track_name":"S","release_name":"R"}},
              {"created":2,"recording_mbid":"gone","score":1}
            ],"offset":0,"total_count":2}
            """)])
        let l = try await c.lovedRecordings(count: 2)
        XCTAssertEqual(l, [LBListen(track: "S", artist: "B", release: "R", listenedAt: nil, recordingMBID: "m")])
        XCTAssertEqual(query(try XCTUnwrap(StubURLProtocol.requests.first)),
                       ["score": "1", "count": "2", "metadata": "true"])
    }

    func test_playingNowEmptyIsNil() async throws {
        let c = client(["/1/user/u/playing-now": .init(body: #"{"payload":{"count":0,"listens":[],"playing_now":true,"user_id":"u"}}"#)])
        let now = try await c.playingNow()
        XCTAssertNil(now)
    }

    func test_playingNowDecodes() async throws {
        let c = client(["/1/user/u/playing-now": .init(body: """
            {"payload":{"count":1,"playing_now":true,"listens":[{"playing_now":true,
              "track_metadata":{"artist_name":"B","track_name":"S","release_name":"R"}}]}}
            """)])
        let now = try await c.playingNow()
        XCTAssertEqual(now, LBListen(track: "S", artist: "B", release: "R", listenedAt: nil, recordingMBID: nil))
    }

    func test_usernameIsPathEncoded() async throws {
        StubURLProtocol.reset([:])
        let c = ListenBrainzClient(config: ListenBrainzConfig(username: "a b/c"), spacer: RequestSpacer(interval: 0),
                                   userAgent: ua, session: StubURLProtocol.session())
        _ = try? await c.playingNow()
        let url = try XCTUnwrap(StubURLProtocol.requests.first?.url)
        XCTAssertEqual(url.absoluteString, "https://api.listenbrainz.org/1/user/a%20b%2Fc/playing-now")
    }

    func test_authorizationHeaderOnlyWithToken() async throws {
        let table: [String: StubURLProtocol.Canned] = ["/1/user/u/playing-now": .init(body: #"{"payload":{"listens":[]}}"#)]
        _ = try await client(token: "t", table).playingNow()
        var r = try XCTUnwrap(StubURLProtocol.requests.first)
        XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Token t")
        XCTAssertEqual(r.value(forHTTPHeaderField: "User-Agent"), ua)

        _ = try await client(token: nil, table).playingNow()
        r = try XCTUnwrap(StubURLProtocol.requests.first)
        XCTAssertNil(r.value(forHTTPHeaderField: "Authorization"))
    }

    func test_429IsRateLimited() async throws {
        let c = client(["/1/user/u/listens": .init(status: 429, headers: ["X-RateLimit-Reset-In": "7"], body: "{}")])
        do { _ = try await c.recentListens(count: 1); XCTFail("expected error") }
        catch let e as ListenBrainzError { XCTAssertEqual(e, .rateLimited(retryIn: 7)) }
    }

    func test_errorsNeverContainToken() async throws {
        let c = client(token: "t0ps3cret", ["/1/stats/user/u/artists": .init(status: 400, body: #"{"code":400,"error":"Invalid range: x"}"#)])
        do { _ = try await c.stats(.artists, range: .month, count: 1); XCTFail("expected error") }
        catch let e as ListenBrainzError {
            XCTAssertEqual(e, .http(status: 400, message: "Invalid range: x"))
            XCTAssertFalse(String(describing: e).contains("t0ps3cret"))
            XCTAssertFalse(e.localizedDescription.contains("t0ps3cret"))
        }
    }

    func test_spacerSpacesCalls() async {
        let spacer = RequestSpacer(interval: 0.2)
        let start = Date()
        for _ in 0..<3 { await spacer.wait() }
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 0.39)
    }

    func test_spacerFirstCallIsImmediate() async {
        let spacer = RequestSpacer(interval: 5)
        let start = Date()
        await spacer.wait()
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5)
    }
}
