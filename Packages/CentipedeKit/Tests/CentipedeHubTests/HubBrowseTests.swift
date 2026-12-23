import XCTest
import RoonKit
@testable import CentipedeHub

final class HubBrowseTests: XCTestCase {
    private func makeConnected() async throws -> (Hub, FakeRoon) {
        let fake = FakeRoon()
        let hub = HubFixtures.makeHub(fake, configDir: try HubFixtures.tempDir())
        fake.setConnected()
        fake.sendZones([HubFixtures.zone(id: "z1", name: "Office", outputs: [("o1", "Out")])])
        await eventually { (try? await hub.zones().count) == 1 }
        return (hub, fake)
    }

    func test_searchShape() async throws {
        let (hub, fake) = try await makeConnected()
        await fake.setSearchResults(SearchResults(
            topLevel: [BrowseItem(title: "Kid A", subtitle: "Radiohead", imageKey: "img1", itemKey: "k1", hint: .list)],
            artists: [BrowseItem(title: "Radiohead")],
            albums: [], tracks: [BrowseItem(title: "Idioteque", subtitle: "Radiohead")]))
        let r = try await hub.search("radiohead", limit: 5)
        XCTAssertEqual(r.topLevel, [BrowseItemInfo(title: "Kid A", subtitle: "Radiohead", imageKey: "img1", itemKey: "k1", hint: "list")])
        XCTAssertEqual(r.artists.map(\.title), ["Radiohead"])
        XCTAssertTrue(r.albums.isEmpty)
        XCTAssertEqual(r.tracks.first?.subtitle, "Radiohead")
        let calls = await fake.calls
        XCTAssertTrue(calls.contains("search radiohead 5"))
    }

    func test_searchEmptyQueryIsBadRequest() async throws {
        let (hub, _) = try await makeConnected()
        do { _ = try await hub.search("", limit: 5); XCTFail() }
        catch let e as HubError { XCTAssertEqual(e.code, .badRequest) }
    }

    func test_browseReturnsSessionKeyAndDrillsIn() async throws {
        let (hub, fake) = try await makeConnected()
        await fake.setBrowsePage("", .init(items: [BrowseItem(title: "Albums", itemKey: "a1", hint: .list)],
                                           sessionKey: "S1", listTitle: "Library", listLevel: 0))
        await fake.setBrowsePage("a1", .init(items: [BrowseItem(title: "Kid A", itemKey: "a2", hint: .actionList)],
                                             sessionKey: "S1", listTitle: "Albums", listLevel: 1))
        let top = try await hub.browse(BrowseRequest())
        XCTAssertEqual(top.sessionKey, "S1")
        XCTAssertEqual(top.listTitle, "Library")
        XCTAssertEqual(top.listLevel, 0)
        XCTAssertEqual(top.items.first?.itemKey, "a1")

        let next = try await hub.browse(BrowseRequest(itemKey: "a1", sessionKey: top.sessionKey, count: 7))
        XCTAssertEqual(next.items.map(\.title), ["Kid A"])
        XCTAssertEqual(next.listLevel, 1)
        let calls = await fake.calls
        XCTAssertTrue(calls.contains("browseLibrary browse item=- session=- limit=100"))
        XCTAssertTrue(calls.contains("browseLibrary browse item=a1 session=S1 limit=7"))
    }

    func test_playlists() async throws {
        let (hub, fake) = try await makeConnected()
        await fake.setBrowsePage("", .init(items: [BrowseItem(title: "Mix", itemKey: "p1")], sessionKey: "SP"))
        let p = try await hub.playlists(limit: 100)
        XCTAssertEqual(p.sessionKey, "SP")
        XCTAssertEqual(p.playlists.map(\.title), ["Mix"])
        let calls = await fake.calls
        XCTAssertTrue(calls.contains("browseLibrary playlists item=- session=- limit=100"))
    }

    func test_playlistsHonoursLimit() async throws {
        let (hub, fake) = try await makeConnected()
        await fake.setBrowsePage("", .init(items: [], sessionKey: "SP"))
        _ = try await hub.playlists(limit: 3)
        let calls = await fake.calls
        XCTAssertTrue(calls.contains("browseLibrary playlists item=- session=- limit=3"))
    }

    func test_playActionsMap() async throws {
        let (hub, fake) = try await makeConnected()
        let expected: [(PlayAction, String)] = [
            (.playNow, "play_now"), (.queueNext, "queue_next"),
            (.addToQueue, "add_to_queue"), (.startRadio, "start_radio"),
        ]
        for (action, name) in expected {
            await fake.setPlayResult(BrowsePlayResult(matchedItem: nil, action: BrowseAction.recognized.first { $0.displayName == name }!, alternates: []))
            let r = try await hub.play(PlayRequest(itemKey: "k", sessionKey: "S", hierarchy: "playlists", action: action, zone: "z1"))
            XCTAssertEqual(r, PlayResult(action: name), "item-key play yields just {action}")
        }
        let calls = await fake.calls
        for (_, name) in expected {
            XCTAssertTrue(calls.contains("playByItemKey k S playlists z1 \(name)"), name)
        }
    }

    func test_playItemKeyDefaultsHierarchyAndZone() async throws {
        let (hub, fake) = try await makeConnected()
        _ = try await hub.play(PlayRequest(itemKey: "k", sessionKey: "S"))
        let calls = await fake.calls
        XCTAssertTrue(calls.contains("playByItemKey k S browse z1 play_now"))
    }

    func test_playByQuery() async throws {
        let (hub, fake) = try await makeConnected()
        await fake.setPlayResult(BrowsePlayResult(
            matchedItem: BrowseItem(title: "Kid A", subtitle: "Radiohead", itemKey: "m"),
            action: .addToQueue,
            alternates: [BrowseItem(title: "Kid A (Live)")]))
        let r = try await hub.play(PlayRequest(query: "kid a", action: .addToQueue, zone: "o1"))
        XCTAssertEqual(r.action, "add_to_queue")
        XCTAssertEqual(r.search?.matched?.title, "Kid A")
        XCTAssertEqual(r.search?.alternates.map(\.title), ["Kid A (Live)"])
        let calls = await fake.calls
        XCTAssertTrue(calls.contains("searchAndPlay kid a z1 add_to_queue"), "output id resolves to its zone: \(calls)")
    }

    func test_playValidation() async throws {
        let (hub, _) = try await makeConnected()
        for req in [PlayRequest(), PlayRequest(itemKey: "k"), PlayRequest(sessionKey: "S")] {
            do { _ = try await hub.play(req); XCTFail("expected bad_request") }
            catch let e as HubError { XCTAssertEqual(e.code, .badRequest) }
        }
        do { _ = try await hub.play(PlayRequest(query: "x", zone: "nope")); XCTFail() }
        catch let e as HubError { XCTAssertEqual(e.code, .notFound) }
    }

    func test_browseErrorsMapToHubErrors() async throws {
        let (hub, fake) = try await makeConnected()
        await fake.setBrowseError(BrowseError.noResults)
        do { _ = try await hub.play(PlayRequest(query: "zzz")); XCTFail() }
        catch let e as HubError { XCTAssertEqual(e.code, .notFound); XCTAssertEqual(e.message, "No results for query 'zzz'.") }
        await fake.setBrowseError(BrowseError.noPlayableMatch)
        do { _ = try await hub.play(PlayRequest(query: "zzz")); XCTFail() }
        catch let e as HubError { XCTAssertEqual(e.code, .notFound); XCTAssertEqual(e.message, "No playable match found for query 'zzz'.") }
        await fake.setBrowseError(BrowseError.actionNotAvailable(requested: .startRadio, available: [.playNow]))
        do { _ = try await hub.play(PlayRequest(query: "zzz", action: .startRadio)); XCTFail() }
        catch let e as HubError {
            XCTAssertEqual(e.code, .badRequest)
            XCTAssertEqual(e.message, "Action 'start_radio' not available for matched item. Available: play_now")
        }
        await fake.setBrowseError(URLError(.timedOut))
        do { _ = try await hub.search("q", limit: 1); XCTFail() }
        catch let e as HubError { XCTAssertEqual(e.code, .upstreamError) }
    }

    // MARK: kind + artist

    func test_playWithKindPassesMatchToRoon() async throws {
        let (hub, fake) = try await makeConnected()
        _ = try await hub.play(PlayRequest(query: "White Rabbit", action: .queueNext,
                                           artist: "Jefferson Airplane", kind: .track))
        _ = try await hub.play(PlayRequest(query: "Music Box", artist: "Mariah Carey", kind: .album))
        _ = try await hub.play(PlayRequest(query: "Juan Atkins", kind: .artist))
        let calls = await fake.calls.filter { $0.hasPrefix("searchAndPlay") }
        XCTAssertEqual(calls, [
            "searchAndPlay White Rabbit z1 queue_next match=track/Jefferson Airplane",
            "searchAndPlay Music Box z1 play_now match=album/Mariah Carey",
            "searchAndPlay Juan Atkins z1 play_now match=artist/-",
        ])
    }

    func test_playArtistWithoutKindIsBadRequest() async throws {
        let (hub, fake) = try await makeConnected()
        do { _ = try await hub.play(PlayRequest(query: "White Rabbit", artist: "Jefferson Airplane")); XCTFail() }
        catch let e as HubError { XCTAssertEqual(e.code, .badRequest) }
        let calls = await fake.calls.filter { $0.hasPrefix("searchAndPlay") }
        XCTAssertEqual(calls, [], "nothing played")
    }

    func test_playNoMatchingItemIsNotFound() async throws {
        let (hub, fake) = try await makeConnected()
        await fake.setBrowseError(BrowseError.noMatchingItem(kind: .track, artist: "Jefferson Airplane"))
        do { _ = try await hub.play(PlayRequest(query: "White Rabbit", artist: "Jefferson Airplane", kind: .track)); XCTFail() }
        catch let e as HubError {
            XCTAssertEqual(e.code, .notFound)
            XCTAssertEqual(e.message, "No track \u{201C}White Rabbit\u{201D} by Jefferson Airplane in Roon")
        }
        await fake.setBrowseError(BrowseError.noMatchingItem(kind: .album, artist: nil))
        do { _ = try await hub.play(PlayRequest(query: "Music Box", kind: .album)); XCTFail() }
        catch let e as HubError {
            XCTAssertEqual(e.code, .notFound)
            XCTAssertEqual(e.message, "No album \u{201C}Music Box\u{201D} in Roon")
        }
    }

    func test_playBlankArtistIsNone() async throws {
        let (hub, fake) = try await makeConnected()
        _ = try await hub.play(PlayRequest(query: "kid a", artist: "  "))
        _ = try await hub.play(PlayRequest(query: "Kid A", artist: " ", kind: .album))
        _ = try await hub.play(PlayRequest(query: "Kid A", artist: " Radiohead ", kind: .album))
        let calls = await fake.calls.filter { $0.hasPrefix("searchAndPlay") }
        XCTAssertEqual(calls, ["searchAndPlay kid a z1 play_now",
                               "searchAndPlay Kid A z1 play_now match=album/-",
                               "searchAndPlay Kid A z1 play_now match=album/Radiohead"])
    }

    func test_playWithoutKindIsUnchanged() async throws {
        let (hub, fake) = try await makeConnected()
        _ = try await hub.play(PlayRequest(query: "kid a"))
        let calls = await fake.calls.filter { $0.hasPrefix("searchAndPlay") }
        XCTAssertEqual(calls, ["searchAndPlay kid a z1 play_now"], "no match passed")
    }

    func test_playRequestEncodesArtistAndKind() throws {
        let r = PlayRequest(query: "q", artist: "A", kind: .track)
        let obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(r)) as? [String: Any]
        XCTAssertEqual(obj?["artist"] as? String, "A")
        XCTAssertEqual(obj?["kind"] as? String, "track")
        XCTAssertThrowsError(try JSONDecoder().decode(PlayRequest.self, from: Data(#"{"query":"q","action":"play_now","kind":"bogus"}"#.utf8)))
        XCTAssertEqual(try JSONDecoder().decode(PlayRequest.self, from: JSONEncoder().encode(r)), r)
    }
}
