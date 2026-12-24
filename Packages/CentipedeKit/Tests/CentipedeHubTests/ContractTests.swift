import Foundation
import XCTest
@testable import CentipedeHub

final class ContractTests: XCTestCase {
    // MARK: helpers

    private func object<T: Encodable>(_ value: T) throws -> [String: Any] {
        let data = try HubJSON.encoder.encode(value)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func keys<T: Encodable>(_ value: T) throws -> Set<String> { Set(try object(value).keys) }

    private func json<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try HubJSON.encoder.encode(value), as: UTF8.self)
    }

    private func roundTrip<T: Codable & Equatable>(_ value: T, file: StaticString = #filePath, line: UInt = #line) throws {
        let data = try HubJSON.encoder.encode(value)
        XCTAssertEqual(try HubJSON.decoder.decode(T.self, from: data), value, file: file, line: line)
    }

    private let item = BrowseItemInfo(title: "T", subtitle: "S", imageKey: "ik", itemKey: "k", hint: "list")

    // MARK: Step 0 table (array vs envelope), as encoded here
    // zones              bare array     [ZoneInfo]           (CLI zone list: printJSON(payload))
    // queue              envelope       {items}              (Queue.swift:44)
    // search             envelope       {top_level,artists,albums,tracks}
    // browse             envelope       {items,session_key,list_title?,list_level?}
    // playlists          envelope       {playlists,session_key}
    // library search     envelope       {artists,albums,tracks}
    // library artist     envelope       {artist|null,albums}
    // library album      envelope       {album|null,tracks}
    // library random     envelope       {tracks}
    // library stats      object         flat counts
    // history *          envelope       {events} / {event|null}
    // listens top        envelope       {source,type,period,pending,items}; recent/loved {source,items}; now {source,item|null}
    // hqplayer status    object         flat;  list filters/shapers/rates/modes/profiles: envelope {<kind>:[…]}

    func test_modelKeysMatchCLI() throws {
        let vol = VolumeInfo(value: 1, min: 0, max: 100, isMuted: false)
        XCTAssertEqual(try keys(vol), ["value", "min", "max", "is_muted"])
        let out = OutputInfo(id: "o", displayName: "O", volume: vol)
        XCTAssertEqual(try keys(out), ["id", "display_name", "volume"])
        let zone = ZoneInfo(id: "z", displayName: "Z", state: "playing", outputs: [out],
                            nowPlaying: ZoneNowPlaying(track: "t", artist: "a", album: "b"))
        XCTAssertEqual(try keys(zone), ["id", "display_name", "state", "outputs", "now_playing"])
        XCTAssertEqual(try keys(ZoneNowPlaying(track: "t", artist: "a", album: "b")), ["track", "artist", "album"])
        XCTAssertEqual(try keys(NowPlaying(zone: "Z", track: "t", artist: "a", album: "b", positionSec: 1,
                                           lengthSec: 2, state: "playing", imageKey: "k")),
                       ["zone", "track", "artist", "album", "position_sec", "length_sec", "state", "image_key"])
        let entry = QueueEntry(queueItemId: 1, lengthSec: 2, imageKey: "k", track: "t", artist: "a", album: "b")
        XCTAssertEqual(try keys(entry), ["queue_item_id", "length_sec", "image_key", "track", "artist", "album"])
        XCTAssertEqual(try keys(QueueList(items: [entry])), ["items"])

        XCTAssertEqual(try keys(item), ["title", "subtitle", "image_key", "item_key", "hint"])
        XCTAssertEqual(try keys(SearchResult(topLevel: [], artists: [], albums: [], tracks: [])),
                       ["top_level", "artists", "albums", "tracks"])
        XCTAssertEqual(try keys(BrowsePage(items: [], sessionKey: "s", listTitle: "t", listLevel: 1)),
                       ["items", "session_key", "list_title", "list_level"])
        XCTAssertEqual(try keys(PlaylistsPage(playlists: [], sessionKey: "s")), ["playlists", "session_key"])
        XCTAssertEqual(try keys(PlayResult(action: "Play Now")), ["action"])
        XCTAssertEqual(try keys(PlayResult(action: "Play Now", search: .init(alternates: [item], matched: item))),
                       ["action", "alternates", "matched"])

        XCTAssertEqual(try keys(LibraryArtist(roonId: "r", name: "n", imageKey: "k", source: "s")),
                       ["roon_id", "name", "image_key", "source"])
        XCTAssertEqual(try keys(LibraryAlbum(roonId: "r", title: "t", artistId: "a", year: 1, imageKey: "k", source: "s")),
                       ["roon_id", "title", "artist_id", "year", "image_key", "source"])
        XCTAssertEqual(try keys(LibraryTrack(roonId: "r", title: "t", albumId: "a", artistId: "b", lengthSec: 1, imageKey: "k")),
                       ["roon_id", "title", "album_id", "artist_id", "length_sec", "image_key"])
        XCTAssertEqual(try keys(LibrarySearchResult(artists: [], albums: [], tracks: [])), ["artists", "albums", "tracks"])
        XCTAssertEqual(try keys(LibraryArtistResult(artist: nil, albums: [])), ["artist", "albums"])
        XCTAssertEqual(try keys(LibraryAlbumResult(album: nil, tracks: [])), ["album", "tracks"])
        XCTAssertEqual(try keys(LibraryTracks(tracks: [])), ["tracks"])
        XCTAssertEqual(try keys(LibraryStats(artistCount: 1, albumCount: 2, trackCount: 3, dbBytes: 4, lastWalkAtIso: nil)),
                       ["artist_count", "album_count", "track_count", "db_bytes", "last_walk_at_iso"])
        XCTAssertEqual(try keys(AlbumTracksResult(matched: true, title: "t", tracks: [AlbumTrackInfo(position: 1, title: "x")])),
                       ["matched", "title", "tracks"])
        XCTAssertEqual(try keys(AlbumTrackInfo(position: 1, title: "x")), ["position", "title"])
        XCTAssertEqual(try keys(LibraryRebuildStarted(sessionId: "s")), ["status", "session_id"])
        XCTAssertEqual(try keys(LibraryRebuildStatus(status: .failed, sessionId: "s", artists: 1, albums: 2, tracks: 3, error: "e")),
                       ["status", "session_id", "artists", "albums", "tracks", "error"])

        let ev = HistoryEventInfo(t: "2026-01-01T00:00:00.000Z", event: "track", zoneId: "z", zone: "Z", track: "t",
                                  artist: "a", album: "b", imageKey: "k", lengthSec: 1, state: "playing")
        XCTAssertEqual(try keys(ev), ["t", "event", "zone_id", "zone", "track", "artist", "album", "image_key", "length_sec", "state"])
        XCTAssertEqual(try keys(HistoryEvents(events: [ev])), ["events"])
        XCTAssertEqual(try keys(HistoryLastResult(event: nil)), ["event"])
        XCTAssertEqual(try keys(MoodText(prompt: "p")), ["prompt"])

        XCTAssertEqual(try keys(ListensTop(source: .listenbrainz, type: .artists, period: .month,
                                           items: .artists([ListensArtist(name: "n", plays: 1)]))),
                       ["source", "type", "period", "pending", "items"])
        XCTAssertEqual(try keys(ListensArtist(name: "n", plays: 1)), ["name", "plays", "mbid", "url"])
        XCTAssertEqual(try keys(ListensAlbum(name: "n", artist: "a", plays: 1)), ["name", "artist", "plays", "mbid", "url"])
        XCTAssertEqual(try keys(ListensTrack(name: "n", artist: "a", plays: 1)), ["name", "artist", "album", "plays", "mbid", "url"])
        XCTAssertEqual(try keys(ListensRecentItem(name: "n", artist: "a")), ["name", "artist", "album", "played_at"])
        XCTAssertEqual(try keys(ListensLovedItem(name: "n", artist: "a")), ["name", "artist", "mbid", "url"])
        XCTAssertEqual(try keys(ListensRecent(source: .lastfm, items: [])), ["source", "items"])
        XCTAssertEqual(try keys(ListensLoved(source: .lastfm, items: [])), ["source", "items"])
        XCTAssertEqual(try keys(ListensNowItem(name: "n", artist: "a")), ["name", "artist", "album"])
        XCTAssertEqual(ListenSource.allCases.map(\.rawValue), ["listenbrainz", "lastfm"])
        XCTAssertEqual(ListensType.allCases.map(\.rawValue), ["artists", "albums", "tracks"])
        XCTAssertEqual(ListensPeriod.allCases.map(\.rawValue),
                       ["week", "month", "quarter", "half_year", "year", "all_time", "this_week", "this_month", "this_year"])

        XCTAssertEqual(try keys(HQStatusInfo(attributes: ["a": "b"], activeFilter: "f", activeShaper: "s", activeMode: "m",
                                             activeRate: 1, activeBits: 2, activeChannels: 3, state: 4, position: 5,
                                             length: 6, volume: -3.5)),
                       ["attributes", "active_filter", "active_shaper", "active_mode", "active_rate", "active_bits",
                        "active_channels", "state", "position", "length", "volume"])
        XCTAssertEqual(try keys(HQInfoResult(engine: "e", name: "n", platform: "p", product: "pr", version: "v")),
                       ["engine", "name", "platform", "product", "version"])
        XCTAssertEqual(try keys(HQProfileInfo(name: "n", filter: "f", shaping: "s", mode: "m", rate: 1, volumeLimit: -1)),
                       ["name", "filter", "shaping", "mode", "rate", "volume_limit"])
        XCTAssertEqual(try keys(HQProfiles(profiles: [])), ["profiles"])
        XCTAssertEqual(try keys(HQListItem(index: "0", name: "n", value: "v")), ["index", "name", "value"])
        XCTAssertEqual(try keys(HQListResult(filters: [])), ["filters"])
        XCTAssertEqual(try keys(HQListResult(rates: [44100])), ["rates"])
        XCTAssertEqual(try keys(HQListResult(modes: ["PCM"])), ["modes"])

        XCTAssertEqual(try keys(HubHealth(hubVersion: "1", roon: .searching, coreName: "c")), ["hub_version", "roon", "core_name"])
        XCTAssertEqual(try keys(HubState(roon: .away, selectedZoneId: "z")), ["roon", "selected_zone_id"])
    }

    func test_nilOptionalsOmitted() throws {
        XCTAssertEqual(try json(QueueEntry(queueItemId: 7)), #"{"queue_item_id":7}"#)
        XCTAssertEqual(try keys(NowPlaying(zone: "Z", track: "", artist: "", album: "", positionSec: 0, lengthSec: 0, state: "stopped")),
                       ["zone", "track", "artist", "album", "position_sec", "length_sec", "state"])
        XCTAssertEqual(try keys(OutputInfo(id: "o", displayName: "O")), ["id", "display_name"])
        XCTAssertEqual(try keys(ZoneInfo(id: "z", displayName: "Z", state: "stopped", outputs: [])),
                       ["id", "display_name", "state", "outputs"])
        XCTAssertEqual(try keys(BrowseItemInfo(title: "t")), ["title"])
        XCTAssertEqual(try keys(BrowsePage(items: [], sessionKey: "s")), ["items", "session_key"])
        XCTAssertEqual(try keys(LibraryArtist(roonId: "r", name: "n")), ["roon_id", "name"])
        XCTAssertEqual(try keys(AlbumTracksResult(matched: false)), ["matched"])
        XCTAssertEqual(try keys(HubHealth(hubVersion: "1", roon: .searching)), ["hub_version", "roon"])
        XCTAssertEqual(try keys(HubState(roon: .away)), ["roon"])
        XCTAssertEqual(try keys(HQStatusInfo(attributes: [:])), ["attributes"])
        XCTAssertEqual(try keys(LibraryRebuildStatus(status: .idle, artists: 0, albums: 0, tracks: 0)),
                       ["status", "artists", "albums", "tracks"])
    }

    func test_explicitNullsWhereCLIEmitsThem() throws {
        XCTAssertEqual(try json(LibraryArtistResult(artist: nil, albums: [])), #"{"albums":[],"artist":null}"#)
        XCTAssertEqual(try json(LibraryAlbumResult(album: nil, tracks: [])), #"{"album":null,"tracks":[]}"#)
        XCTAssertEqual(try json(HistoryLastResult(event: nil)), #"{"event":null}"#)
        XCTAssertEqual(try json(LibraryStats(artistCount: 0, albumCount: 0, trackCount: 0, dbBytes: 0, lastWalkAtIso: nil)),
                       #"{"album_count":0,"artist_count":0,"db_bytes":0,"last_walk_at_iso":null,"track_count":0}"#)
        XCTAssertEqual(try json(ListensLovedItem(name: "n", artist: "a")), #"{"artist":"a","mbid":null,"name":"n","url":null}"#)
        XCTAssertEqual(try json(ListensNow(source: .lastfm, item: nil)), #"{"item":null,"source":"lastfm"}"#)
        XCTAssertEqual(try json(ListensTop(source: .listenbrainz, type: .tracks, period: .thisWeek, pending: true, items: .tracks([]))),
                       #"{"items":[],"pending":true,"period":"this_week","source":"listenbrainz","type":"tracks"}"#)
        XCTAssertEqual(try json(PlayResult(action: "Play Now", search: .init(alternates: [], matched: nil))),
                       #"{"action":"Play Now","alternates":[],"matched":null}"#)
        try roundTrip(PlayResult(action: "Play Now", search: .init(alternates: [], matched: nil)))
        try roundTrip(PlayResult(action: "Play Now"))
    }

    func test_outputMatchesCLIEncodingOptions() throws {
        XCTAssertEqual(try json(BrowseItemInfo(title: "a/b", imageKey: "x/y")), #"{"image_key":"x/y","title":"a/b"}"#)
    }

    func test_roundTrips() throws {
        try roundTrip(ZoneInfo(id: "z", displayName: "Z", state: "playing",
                               outputs: [OutputInfo(id: "o", displayName: "O", volume: VolumeInfo(value: 1, min: 0, max: 2, isMuted: true))],
                               nowPlaying: ZoneNowPlaying(track: "t", artist: "a", album: "b")))
        try roundTrip(ListensTop(source: .lastfm, type: .albums, period: .week,
                                 items: .albums([ListensAlbum(name: "n", artist: "a", plays: 3, url: "u")])))
        try roundTrip(ListensTop(source: .listenbrainz, type: .artists, period: .allTime, pending: true, items: .artists([])))
        try roundTrip(ListensTop(source: .listenbrainz, type: .tracks, period: .year,
                                 items: .tracks([ListensTrack(name: "n", artist: "a", album: "b", plays: 2, mbid: "m")])))
        try roundTrip(ListensRecent(source: .lastfm, items: [ListensRecentItem(name: "n", artist: "a", playedAt: "t")]))
        try roundTrip(ListensLoved(source: .listenbrainz, items: [ListensLovedItem(name: "n", artist: "a", mbid: "m")]))
        try roundTrip(ListensNow(source: .listenbrainz, item: ListensNowItem(name: "n", artist: "a")))
        try roundTrip(ListensNow(source: .lastfm, item: nil))
        try roundTrip(HQStatusInfo(attributes: ["state": "2"], volume: -20))
        try roundTrip(VolumeChange.absolute(40))
        try roundTrip(VolumeChange.delta(-5))
        XCTAssertEqual(try json(VolumeChange.delta(-5)), #"{"delta":-5}"#)
        XCTAssertThrowsError(try HubJSON.decoder.decode(VolumeChange.self, from: Data("{}".utf8)))
        try roundTrip(PlayRequest(query: "q", action: .queueNext))
        XCTAssertEqual(PlayAction.allCases.map(\.rawValue), ["play_now", "queue_next", "add_to_queue", "start_radio"])
        XCTAssertEqual(ImageFormat(rawValue: "jpeg-baseline"), .jpegBaseline)
    }

    func test_errorCodesAndStatuses() throws {
        let expected: [(HubError.Code, String, Int)] = [
            (.unauthorized, "unauthorized", 401),
            (.forbidden, "forbidden", 403),
            (.methodNotAllowed, "method_not_allowed", 405),
            (.roonAway, "roon_away", 503),
            (.roonAwaitingPairing, "roon_awaiting_pairing", 503),
            (.roonDisconnected, "roon_disconnected", 503),
            (.notFound, "not_found", 404),
            (.badRequest, "bad_request", 400),
            (.upstreamError, "upstream_error", 502),
        ]
        XCTAssertEqual(Set(HubError.Code.allCases), Set(expected.map(\.0)))
        for (code, raw, status) in expected {
            XCTAssertEqual(code.rawValue, raw)
            XCTAssertEqual(code.httpStatus, status)
            XCTAssertEqual(HubError(code, "m").httpStatus, status)
        }
        XCTAssertEqual(try json(HubErrorBody(HubError(.notFound, "no such zone"))),
                       #"{"error":{"code":"not_found","message":"no such zone"}}"#)
        try roundTrip(HubErrorBody(HubError(.upstreamError, "x")))
    }

    func test_eventEnvelope() throws {
        let zone = ZoneInfo(id: "z", displayName: "Z", state: "stopped", outputs: [])
        let np = NowPlaying(zone: "Z", track: "t", artist: "a", album: "b", positionSec: 1, lengthSec: 2, state: "playing")
        let cases: [(HubEvent, String)] = [
            (.zones([zone]), "zones"),
            (.nowPlaying(np), "now_playing"),
            (.queue(zone: "z", items: [QueueEntry(queueItemId: 1)]), "queue"),
            (.roon(.connected(coreName: "Core")), "roon"),
            (.hub(HubState(roon: .failed("boom"), selectedZoneId: "z")), "hub"),
        ]
        for (event, type) in cases {
            let obj = try object(event)
            XCTAssertEqual(Set(obj.keys), ["type", "data"])
            XCTAssertEqual(obj["type"] as? String, type)
            try roundTrip(event)
        }
        XCTAssertEqual(try json(HubEvent.queue(zone: "z", items: [])), #"{"data":{"items":[],"zone":"z"},"type":"queue"}"#)
        XCTAssertEqual(try json(HubEvent.roon(.connected(coreName: "Core"))),
                       #"{"data":{"core_name":"Core","state":"connected"},"type":"roon"}"#)
        XCTAssertThrowsError(try HubJSON.decoder.decode(HubEvent.self, from: Data(#"{"type":"nope","data":{}}"#.utf8)))
    }

    func test_roonStateCases() throws {
        let all: [(RoonState, String)] = [
            (.searching, "searching"), (.awaitingPairing, "awaiting_pairing"),
            (.connected(coreName: "C"), "connected"), (.reconnecting, "reconnecting"),
            (.failed("x"), "failed"), (.away, "away"),
            (.localNetworkDenied, "local_network_denied"), (.disconnected, "disconnected"),
        ]
        for (state, raw) in all {
            XCTAssertEqual(try object(state)["state"] as? String, raw)
            try roundTrip(state)
        }
    }

    // MARK: ask

    func test_askRoutes() throws {
        func route(_ m: HubAPIMethod) -> Route { Routes.all.first { $0.method == m }! }
        XCTAssertEqual(route(.ask).verb, .post)
        XCTAssertEqual(route(.ask).path, "/ask")
        XCTAssertEqual(route(.ask).body, ["text", "zone?"])
        XCTAssertEqual(route(.ask).result, "AskResult")
        XCTAssertEqual(route(.askConfirm).verb, .post)
        XCTAssertEqual(route(.askConfirm).path, "/ask/confirm")
        XCTAssertEqual(route(.askConfirm).body, ["id", "choice"])
        XCTAssertEqual(route(.askConfirm).result, "AskResult")
    }

    func test_askResultKeys() throws {
        let result = AskResult(
            status: .needsConfirmation, message: "Hold on",
            actions: [AskAction(state: .pending, line: "Play X")],
            pending: AskPending(id: "p1", lines: ["Play X"], canQueue: true, expiresInSec: 120, hasPlay: true))
        let o = try object(result)
        XCTAssertEqual(Set(o.keys), ["status", "message", "actions", "pending"])
        XCTAssertEqual(o["status"] as? String, "needs_confirmation")
        let action = try XCTUnwrap((o["actions"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(action.keys), ["state", "line"])
        let pending = try XCTUnwrap(o["pending"] as? [String: Any])
        XCTAssertEqual(Set(pending.keys), ["id", "lines", "can_queue", "expires_in_sec", "has_play"])
        XCTAssertEqual(pending["has_play"] as? Bool, true)
        try roundTrip(result)
        // An older build's plan (no has_play) still decodes, as no play.
        let old = try JSONDecoder().decode(AskPending.self, from: Data(
            #"{"id":"p","lines":["Skip"],"can_queue":false,"expires_in_sec":120}"#.utf8))
        XCTAssertFalse(old.hasPlay)

        XCTAssertEqual(try json(AskResult.failed(.notSignedIn)), #"{"actions":[],"error":"not_signed_in","status":"failed"}"#)
        XCTAssertEqual(try json(AskResult.busy), #"{"actions":[],"status":"busy"}"#)
        XCTAssertEqual(try json(AskAction(state: .failed, line: "l", detail: "d")), #"{"detail":"d","line":"l","state":"failed"}"#)
        XCTAssertEqual(AskErrorCode.planLimit.rawValue, "plan_limit")
        XCTAssertEqual(AskErrorCode.planUnavailable.rawValue, "plan_unavailable")
        XCTAssertEqual(AskErrorCode.notEligible.rawValue, "not_eligible")
    }

    /// centipede-62j: a pick whose call was sent but never answered is
    /// `unsure` on the wire; a state a newer hub adds reads as `failed`,
    /// so an older client still decodes the result.
    func test_askActionStates() throws {
        XCTAssertEqual([AskActionState.ran, .pending, .failed, .dropped, .unsure].map(\.rawValue),
                       ["ran", "pending", "failed", "dropped", "unsure"])
        XCTAssertEqual(try json(AskAction(state: .unsure, line: "l", detail: "d")),
                       #"{"detail":"d","line":"l","state":"unsure"}"#)
        try roundTrip(AskAction(state: .unsure, line: "l", detail: "d"))
        let newer = try JSONDecoder().decode(AskAction.self, from: Data(#"{"state":"exploded","line":"l"}"#.utf8))
        XCTAssertEqual(newer, AskAction(state: .failed, line: "l"))
        let result = try JSONDecoder().decode(AskResult.self, from: Data(
            #"{"status":"done","actions":[{"state":"ran","line":"a"},{"state":"later","line":"b"}]}"#.utf8))
        XCTAssertEqual(result.actions.map(\.state), [.ran, .failed])
    }

    /// centipede-0h7: `lead` and `subject` (and the plan's `parts`) are
    /// additive: absent unless set, and older JSON without them decodes as nil.
    func test_askLeadAndSubjectAreAdditive() throws {
        let action = AskAction(state: .ran, line: "Add “X” by Y to the end of the queue",
                               lead: "Added to the end of the queue", subject: "“X” by Y")
        let o = try object(action)
        XCTAssertEqual(Set(o.keys), ["state", "line", "lead", "subject"])
        XCTAssertEqual(o["lead"] as? String, "Added to the end of the queue")
        XCTAssertEqual(o["subject"] as? String, "“X” by Y")
        try roundTrip(action)
        let old = try JSONDecoder().decode(AskAction.self, from: Data(#"{"state":"failed","line":"l","detail":"d"}"#.utf8))
        XCTAssertEqual(old, AskAction(state: .failed, line: "l", detail: "d"))
        XCTAssertNil(old.lead)
        XCTAssertNil(old.subject)
        XCTAssertNil(old.title)
        XCTAssertNil(old.artist)

        let plan = AskPending(id: "p", lines: ["Play “X” by Y now, replacing what’s playing"], canQueue: true,
                              expiresInSec: 120, hasPlay: true,
                              parts: [AskLineParts(lead: "Play now, replacing what’s playing", subject: "“X” by Y")])
        let po = try object(plan)
        XCTAssertEqual(Set(po.keys), ["id", "lines", "can_queue", "expires_in_sec", "has_play", "parts"])
        let part = try XCTUnwrap((po["parts"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(part.keys), ["lead", "subject"])
        try roundTrip(plan)
        let oldPart = try JSONDecoder().decode(AskLineParts.self, from: Data(#"{"lead":"Play","subject":"“X”"}"#.utf8))
        XCTAssertEqual(oldPart, AskLineParts(lead: "Play", subject: "“X”"))
        XCTAssertNil(oldPart.title)
        XCTAssertNil(oldPart.artist)
        let oldPlan = try JSONDecoder().decode(AskPending.self, from: Data(
            #"{"id":"p","lines":["Skip"],"can_queue":false,"expires_in_sec":120,"has_play":false}"#.utf8))
        XCTAssertNil(oldPlan.parts)
    }

    /// centipede-4a1: `title` and `artist` are additive like `lead` and
    /// `subject`, so the popover can set them in two tones.
    func test_askTitleAndArtistAreAdditive() throws {
        let action = AskAction(state: .ran, line: "Add “X” by Y to the end of the queue",
                               lead: "Added to the end of the queue", subject: "“X” by Y", title: "X", artist: "Y")
        let o = try object(action)
        XCTAssertEqual(Set(o.keys), ["state", "line", "lead", "subject", "title", "artist"])
        XCTAssertEqual(o["title"] as? String, "X")
        XCTAssertEqual(o["artist"] as? String, "Y")
        try roundTrip(action)
        let noArtist = try object(AskAction(state: .ran, line: "l", lead: "Played", subject: "“X”", title: "X"))
        XCTAssertEqual(Set(noArtist.keys), ["state", "line", "lead", "subject", "title"])

        let part = AskLineParts(lead: "Add to the end of the queue", subject: "“X” by Y", title: "X", artist: "Y")
        XCTAssertEqual(Set(try object(part).keys), ["lead", "subject", "title", "artist"])
        try roundTrip(part)
    }

    func test_healthAskFieldOptional() throws {
        let old = Data(#"{"hub_version":"1","roon":{"state":"searching"}}"#.utf8)
        let health = try HubJSON.decoder.decode(HubHealth.self, from: old)
        XCTAssertNil(health.ask)

        let withAsk = HubHealth(hubVersion: "1", roon: .searching, ask: AskHealth(signedIn: true, model: "m"))
        let o = try object(withAsk)
        let ask = try XCTUnwrap(o["ask"] as? [String: Any])
        XCTAssertEqual(ask.count, 2)
        XCTAssertEqual(ask["signed_in"] as? Bool, true)
        XCTAssertEqual(ask["model"] as? String, "m")
        try roundTrip(withAsk)
    }

    func test_askTextValidation() async throws {
        let api = FakeHub()
        func dispatch(_ m: HubAPIMethod, _ body: String) async -> HubHTTPResponse {
            await HubRouter.dispatch(m, params: [:], query: [:], body: Data(body.utf8), api: api)
        }
        for body in [#"{"text":"  "}"#, #"{"text":"\n"}"#, "{}",
                     #"{"text":"\#(String(repeating: "a", count: 1001))"}"#] {
            let r = await dispatch(.ask, body)
            XCTAssertEqual(r.status, 400, body)
            XCTAssertTrue(String(decoding: r.body, as: UTF8.self).contains("bad_request"), body)
        }
        let bad = await dispatch(.askConfirm, #"{"id":"x","choice":"later"}"#)
        XCTAssertEqual(bad.status, 400)
        XCTAssertTrue(String(decoding: bad.body, as: UTF8.self).contains("bad_request"))
        XCTAssertTrue(api.calls.isEmpty)

        let ok = await dispatch(.ask, #"{"text":"  play x  ","zone":"z1"}"#)
        XCTAssertEqual(ok.status, 200)
        let max = await dispatch(.ask, #"{"text":"\#(String(repeating: "a", count: 1000))"}"#)
        XCTAssertEqual(max.status, 200)
        XCTAssertEqual(api.calls.first?.args, "text=play x zone=z1")
        let confirm = await dispatch(.askConfirm, #"{"id":"x","choice":"queue"}"#)
        XCTAssertEqual(confirm.status, 200)
    }

    func test_routeTableCoversEveryHubAPIMethod() throws {
        // Routes.all lists each HubAPIMethod exactly once (plus the events row).
        let listed = Routes.all.compactMap(\.method)
        XCTAssertEqual(listed.count, Set(listed).count, "a method appears twice in Routes.all")
        XCTAssertEqual(Set(listed), Set(HubAPIMethod.allCases))
        XCTAssertEqual(Routes.all.filter { $0.method == nil }.map(\.path), ["/events"])

        // HubAPIMethod mirrors the protocol source (func names, in HubAPI.swift).
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/CentipedeHub/HubAPI.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        let regex = try NSRegularExpression(pattern: #"^\s*func (\w+)\("#, options: .anchorsMatchLines)
        let range = NSRange(text.startIndex..., in: text)
        let protocolMethods = regex.matches(in: text, range: range).map { String(text[Range($0.range(at: 1), in: text)!]) }
        XCTAssertEqual(protocolMethods.count, Set(protocolMethods).count)
        XCTAssertEqual(Set(protocolMethods), Set(HubAPIMethod.allCases.map(\.rawValue)))
    }

    func test_routeTableValuesAreTheBindingOnes() throws {
        func route(_ m: HubAPIMethod) -> Route { Routes.all.first { $0.method == m }! }
        XCTAssertEqual(Routes.prefix, "/v1")
        XCTAssertEqual(route(.libraryRebuild).successStatus, 202)
        XCTAssertEqual(route(.libraryRebuild).verb, .post)
        XCTAssertEqual(route(.libraryRebuildStatus).verb, .get)
        XCTAssertEqual(route(.libraryRebuildStatus).path, route(.libraryRebuild).path)
        XCTAssertEqual(route(.queue).query, ["zone?", "limit?"])
        XCTAssertEqual(route(.hqApplyProfile).path, "/hqplayer/apply-profile")
        XCTAssertEqual(route(.image).path, "/image/{key}")
        XCTAssertEqual(Routes.defaultQueueLimit, 100)
        XCTAssertEqual(Routes.defaultSearchLimit, 10)
        // Every verb+path pair is unique.
        let pairs = Routes.all.map { "\($0.verb.rawValue) \($0.path)" }
        XCTAssertEqual(pairs.count, Set(pairs).count)
    }

    func test_hqplayerRoutesResolveUnambiguously() throws {
        func m(_ v: HTTPVerb, _ path: String) -> (HubAPIMethod?, [String: String])? {
            Routes.match(verb: v, path: path).map { ($0.route.method, $0.params) }
        }
        XCTAssertEqual(m(.post, "/v1/hqplayer/seek")?.0, .hqSeek)
        XCTAssertEqual(m(.post, "/v1/hqplayer/apply-profile")?.0, .hqApplyProfile)
        XCTAssertEqual(m(.get, "/v1/hqplayer/status")?.0, .hqStatus)
        for s in HQSetting.allCases {
            let r = m(.post, "/v1/hqplayer/\(s.rawValue)")
            XCTAssertEqual(r?.0, .hqSet, s.rawValue)
            XCTAssertEqual(r?.1, ["setting": s.rawValue])
        }
        for c in HQTransportCommand.allCases {
            let r = m(.post, "/v1/hqplayer/\(c.rawValue)")
            XCTAssertEqual(r?.0, .hqTransport, c.rawValue)
            XCTAssertEqual(r?.1, ["command": c.rawValue])
        }
        for k in HQListKind.allCases { XCTAssertEqual(m(.get, "/v1/hqplayer/list/\(k.rawValue)")?.0, .hqList) }
        XCTAssertNil(m(.post, "/v1/hqplayer/bogus"))
        XCTAssertNil(m(.get, "/v1/hqplayer/list/profiles"))
        XCTAssertNil(m(.get, "/v1/hqplayer/volume"))
        XCTAssertNil(m(.post, "/v1/hqplayer/"))
        // Every non-wildcard route resolves to itself; prefix and query are optional/ignored.
        for r in Routes.all where r.isLiteral {
            XCTAssertEqual(Routes.match(verb: r.verb, path: Routes.prefix + r.path)?.route, r, r.path)
        }
        XCTAssertEqual(m(.get, "/queue?zone=z&limit=5")?.0, .queue)
        // image key: one percent-encoded segment.
        let img = m(.get, "/v1/image/a%2Fb?w=10")
        XCTAssertEqual(img?.0, .image)
        XCTAssertEqual(img?.1, ["key": "a/b"])
        XCTAssertNil(m(.get, "/v1/image/a/b"))
        XCTAssertEqual(m(.get, "/v1/moods/late-night")?.1, ["name": "late-night"])
    }

    func test_wildcardValueSetsDisjointFromLiterals() throws {
        let hq = Routes.all.filter { $0.path.hasPrefix("/hqplayer/") && $0.verb == .post }
        let literals = Set(hq.filter(\.isLiteral).compactMap { $0.segments.last.map(String.init) })
        let sets = hq.filter { !$0.isLiteral }.compactMap { $0.constraints.values.first }
        XCTAssertEqual(sets.count, 2)
        for set in sets { XCTAssertTrue(set.isDisjoint(with: literals)) }
        XCTAssertTrue(sets[0].isDisjoint(with: sets[1]))
        // Every wildcard route constrained to a closed set must have one per param.
        for r in Routes.all where r.path.hasPrefix("/hqplayer/") && !r.isLiteral {
            XCTAssertFalse(r.constraints.isEmpty, r.path)
        }
    }
}
