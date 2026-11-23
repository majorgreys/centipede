import XCTest
@testable import CentipedeUITestHost  // fixture host (same Centipede/ sources); see project.yml
import RoonKit

final class PlaybackListTests: XCTestCase {

    // MARK: - Builders

    /// `NowPlaying.ThreeLine` has no public memberwise init, so it goes
    /// through the wire decoder like the fixtures do.
    private func threeLine(_ title: String, _ artist: String?, _ album: String?) -> NowPlaying.ThreeLine {
        var obj: [String: Any] = ["line1": title]
        if let artist { obj["line2"] = artist }
        if let album { obj["line3"] = album }
        let data = try! JSONSerialization.data(withJSONObject: obj)
        return try! RoonJSON.decoder.decode(NowPlaying.ThreeLine.self, from: data)
    }

    private func item(
        _ id: Int?, _ title: String,
        album: String = "Album", artist: String = "Artist",
        image: String? = "img-album", length: Int? = 200
    ) -> QueueItem {
        QueueItem(
            queueItemId: id,
            length: length,
            imageKey: image.map { ImageKey(rawValue: $0) },
            threeLine: threeLine(title, artist, album)
        )
    }

    private func nowPlaying(_ title: String = "x") -> NowPlaying {
        let obj: [String: Any] = [
            "three_line": ["line1": title, "line2": "Artist", "line3": "Album"],
            "image_key": "img-album",
            "length": 200,
        ]
        let data = try! JSONSerialization.data(withJSONObject: obj)
        return try! RoonJSON.decoder.decode(NowPlaying.self, from: data)
    }

    private func albumList(_ titles: [String], title: String = "Album") -> AlbumTrackList {
        AlbumTrackList(
            title: title,
            tracks: titles.enumerated().map { AlbumTrack(position: $0.offset + 1, title: $0.element) }
        )
    }

    private func key(_ album: String, _ title: String) -> String {
        SessionHistory.lengthKey(album: album, title: title)
    }

    private let fiveTitles = ["One", "Two", "Three", "Four", "Five"]

    private func resolve(
        queue: [QueueItem], history: [QueueItem] = [], album: AlbumTrackList?,
        shuffle: Bool = false, knownLengths: [String: Int] = [:],
        canJumpToPlayed: Bool = false, nowPlaying np: NowPlaying? = nil
    ) -> PlaybackList {
        PlaybackList.resolve(
            nowPlaying: np ?? nowPlaying(), queue: queue, history: history,
            album: album, shuffle: shuffle, knownLengths: knownLengths,
            canJumpToPlayed: canJumpToPlayed
        )
    }

    private func albumRows(_ list: PlaybackList, file: StaticString = #filePath, line: UInt = #line)
        -> (rows: [ListRow], current: Int, total: Int)? {
        guard case let .album(rows, current, total) = list else {
            XCTFail("expected .album, got \(list)", file: file, line: line)
            return nil
        }
        return (rows, current, total)
    }

    private func queueRows(_ list: PlaybackList, file: StaticString = #filePath, line: UInt = #line) -> [ListRow]? {
        guard case let .queue(rows) = list else {
            XCTFail("expected .queue, got \(list)", file: file, line: line)
            return nil
        }
        return rows
    }

    // MARK: - Album mode

    func test_album_whenQueueTailMatchesAlbumTail() throws {
        let queue = [item(13, "Three"), item(14, "Four"), item(15, "Five")]
        let a = try XCTUnwrap(albumRows(resolve(queue: queue, album: albumList(fiveTitles))))
        XCTAssertEqual(a.current, 3)
        XCTAssertEqual(a.total, 5)
        XCTAssertEqual(a.rows.map(\.phase), [.played, .played, .current, .upcoming, .upcoming])
        XCTAssertEqual(a.rows.map(\.number), [1, 2, 3, 4, 5])
        XCTAssertEqual(a.rows.map(\.title), fiveTitles)
        XCTAssertEqual(a.rows[2].jump, nil)
        XCTAssertEqual(a.rows[3].jump, .queueItem(14))
        XCTAssertEqual(a.rows[4].jump, .queueItem(15))
        XCTAssertEqual(Set(a.rows.map(\.id)).count, 5)
    }

    func test_album_earlierRows_requeue_whenCannotJumpToPlayed() throws {
        let queue = [item(13, "Three"), item(14, "Four"), item(15, "Five")]
        let history = [item(11, "One"), item(12, "Two")]
        let a = try XCTUnwrap(albumRows(resolve(
            queue: queue, history: history, album: albumList(fiveTitles), canJumpToPlayed: false)))
        XCTAssertEqual(a.rows[0].jump, .albumRequeue(position: 1))
        XCTAssertEqual(a.rows[1].jump, .albumRequeue(position: 2))
    }

    func test_album_earlierRows_useQueueItem_whenCanAndIdKnown() throws {
        let queue = [item(13, "Three"), item(14, "Four"), item(15, "Five")]
        let history = [item(12, "Two")]  // "One" played before the app connected
        let a = try XCTUnwrap(albumRows(resolve(
            queue: queue, history: history, album: albumList(fiveTitles), canJumpToPlayed: true)))
        XCTAssertEqual(a.rows[0].jump, .albumRequeue(position: 1), "id unknown -> fallback")
        XCTAssertEqual(a.rows[1].jump, .queueItem(12))
    }

    func test_album_lengths_fromQueueAndKnownLengths_nilOtherwise() throws {
        let queue = [item(13, "Three", length: 301), item(14, "Four", length: 302), item(15, "Five", length: nil)]
        let a = try XCTUnwrap(albumRows(resolve(
            queue: queue, album: albumList(fiveTitles),
            knownLengths: [key("Album", "Two"): 222, key("Album", "Five"): 999])))
        XCTAssertEqual(a.rows.map(\.lengthSec), [nil, 222, 301, 302, 999])
    }

    func test_album_duplicateTitles_alignByTail() throws {
        let album = albumList(["A", "Interlude", "B", "Interlude", "C"])
        let a = try XCTUnwrap(albumRows(resolve(queue: [item(21, "Interlude"), item(22, "C")], album: album)))
        XCTAssertEqual(a.current, 4)
        XCTAssertEqual(a.rows.map(\.phase), [.played, .played, .played, .current, .upcoming])
        XCTAssertEqual(a.rows[4].jump, .queueItem(22))
        XCTAssertEqual(Set(a.rows.map(\.id)).count, 5, "row ids unique despite duplicate titles")
    }

    func test_album_upcomingRowWithoutId_notClickable() throws {
        let queue = [item(13, "Three"), item(nil, "Four"), item(15, "Five")]
        let a = try XCTUnwrap(albumRows(resolve(queue: queue, album: albumList(fiveTitles))))
        XCTAssertEqual(a.rows[3].phase, .upcoming)
        XCTAssertNil(a.rows[3].jump)
        XCTAssertEqual(a.rows[4].jump, .queueItem(15))
    }

    func test_album_duplicateTitles_lengthsPerTrack_notByTitle() throws {
        let titles = ["A", "Interlude", "B", "Interlude", "C"]
        var h = SessionHistory()
        h.observe(queue: [item(1, "A", length: 100), item(2, "Interlude", length: 61),
                          item(3, "B", length: 300), item(4, "Interlude", length: 94), item(5, "C", length: 200)])
        h.observe(queue: [item(2, "Interlude", length: 61), item(3, "B", length: 300),
                          item(4, "Interlude", length: 94), item(5, "C", length: 200)])
        h.observe(queue: [item(3, "B", length: 300), item(4, "Interlude", length: 94), item(5, "C", length: 200)])
        h.observe(queue: [item(4, "Interlude", length: 94), item(5, "C", length: 200)])
        let a = try XCTUnwrap(albumRows(resolve(
            queue: [item(4, "Interlude", length: 94), item(5, "C", length: 200)],
            history: h.items, album: albumList(titles), knownLengths: h.knownLengths)))
        XCTAssertEqual(a.rows.map(\.lengthSec), [100, 61, 300, 94, 200])

        // Without history (connected mid-album), a duplicated title gets no
        // fallback length rather than possibly the other track's.
        let cold = try XCTUnwrap(albumRows(resolve(
            queue: [item(5, "C", length: 200)], album: albumList(titles), knownLengths: h.knownLengths)))
        XCTAssertEqual(cold.rows.map(\.lengthSec), [100, nil, 300, nil, 200])
    }

    func test_album_sameTitleOnOtherAlbum_doesNotLendLength() throws {
        var h = SessionHistory()
        h.observe(queue: [item(1, "One", album: "Earlier", image: "img-earlier", length: 45)])
        let a = try XCTUnwrap(albumRows(resolve(
            queue: [item(13, "Three"), item(14, "Four"), item(15, "Five")],
            album: albumList(fiveTitles), knownLengths: h.knownLengths)))
        XCTAssertNil(a.rows[0].lengthSec)
    }

    func test_album_historyWalk_requiresSameArtwork() throws {
        let queue = [item(13, "Three"), item(14, "Four"), item(15, "Five")]
        let history = [item(12, "Two", image: "img-other", length: 77)]
        let a = try XCTUnwrap(albumRows(resolve(
            queue: queue, history: history, album: albumList(fiveTitles), canJumpToPlayed: true)))
        XCTAssertEqual(a.rows[1].jump, .albumRequeue(position: 2))
        XCTAssertNil(a.rows[1].lengthSec)
    }

    func test_queueMode_whenQueueAtSubscriptionLimit() throws {
        let titles = (1...120).map { "T\($0)" }
        let queue = (21...120).map { (n: Int) in item(n, "T\(n)") }
        XCTAssertEqual(queue.count, PlaybackList.queueSubscriptionLimit)
        let rows = try XCTUnwrap(queueRows(resolve(queue: queue, album: albumList(titles))))
        XCTAssertEqual(rows.count, 100)
        XCTAssertEqual(Set(rows.map(\.id)).count, 100)
        // Just under the limit, the same album still resolves to album mode.
        XCTAssertNotNil(albumRows(resolve(queue: Array(queue.dropFirst()), album: albumList(titles))))
    }

    func test_album_onLastTrack() throws {
        let a = try XCTUnwrap(albumRows(resolve(queue: [item(15, "Five")], album: albumList(fiveTitles))))
        XCTAssertEqual(a.current, 5)
        XCTAssertEqual(a.total, 5)
        XCTAssertEqual(a.rows.last?.phase, .current)
    }

    // MARK: - Queue mode

    func test_queueMode_whenShuffleOn() throws {
        let queue = [item(13, "Three"), item(14, "Four"), item(15, "Five")]
        let rows = try XCTUnwrap(queueRows(resolve(queue: queue, album: albumList(fiveTitles), shuffle: true)))
        XCTAssertEqual(rows.map(\.title), ["Three", "Four", "Five"])
    }

    func test_queueMode_whenAlbumNil() throws {
        let queue = [item(13, "Three"), item(14, "Four")]
        let rows = try XCTUnwrap(queueRows(resolve(queue: queue, album: nil)))
        XCTAssertEqual(rows.count, 2)
    }

    func test_queueMode_whenQueueMixesAlbums() throws {
        let queue = [item(13, "Three"), item(14, "Four", album: "Other", image: "img-other"), item(15, "Five")]
        XCTAssertNotNil(queueRows(resolve(queue: queue, album: albumList(fiveTitles))))
        // Same album name but different artwork also disqualifies album mode.
        let queue2 = [item(13, "Three"), item(14, "Four", image: "img-other"), item(15, "Five")]
        XCTAssertNotNil(queueRows(resolve(queue: queue2, album: albumList(fiveTitles))))
    }

    func test_queueMode_whenQueueOrderDiffersFromAlbum() throws {
        // Hand-queued tracks of one album, not a contiguous run at its end.
        let queue = [item(14, "Four"), item(13, "Three"), item(15, "Five")]
        XCTAssertNotNil(queueRows(resolve(queue: queue, album: albumList(fiveTitles))))
        let notAtEnd = [item(12, "Two"), item(13, "Three")]
        XCTAssertNotNil(queueRows(resolve(queue: notAtEnd, album: albumList(fiveTitles))))
    }

    func test_queueMode_rowsAreHistoryThenQueue() throws {
        let history = [item(1, "H1", album: "X"), item(2, "H2", album: "Y")]
        let queue = [item(3, "Now", album: "Z"), item(nil, "NoId", album: "Z"), item(5, "Next", album: "W")]
        let rows = try XCTUnwrap(queueRows(resolve(queue: queue, history: history, album: nil)))
        XCTAssertEqual(rows.map(\.title), ["H1", "H2", "Now", "NoId", "Next"])
        XCTAssertEqual(rows.map(\.phase), [.played, .played, .current, .upcoming, .upcoming])
        XCTAssertEqual(rows.map(\.subtitle), ["Artist", "Artist", "Artist", "Artist", "Artist"])
        XCTAssertEqual(rows.map(\.number), [nil, nil, nil, nil, nil])
        XCTAssertEqual(rows[0].jump, nil, "played rows not jumpable when canJumpToPlayed is false")
        XCTAssertEqual(rows[2].jump, nil, "current row")
        XCTAssertEqual(rows[3].jump, nil, "nil queueItemId")
        XCTAssertEqual(rows[4].jump, .queueItem(5))
        XCTAssertEqual(rows[0].imageKey, ImageKey(rawValue: "img-album"))
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count)

        let canJump = try XCTUnwrap(queueRows(resolve(
            queue: queue, history: history, album: nil, canJumpToPlayed: true)))
        XCTAssertEqual(canJump[0].jump, .queueItem(1))
        XCTAssertEqual(canJump[1].jump, .queueItem(2))
    }

    func test_queueMode_rowIds_uniqueWithDuplicatesAndNilIds() throws {
        let queue = [item(nil, "Same"), item(nil, "Same"), item(7, "Same"), item(7, "Same")]
        let rows = try XCTUnwrap(queueRows(resolve(queue: queue, history: [item(nil, "Same")], album: nil)))
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count)
    }

    func test_queueMode_rowId_stableWhenItemMovesIntoHistory() throws {
        let before = try XCTUnwrap(queueRows(resolve(queue: [item(3, "A"), item(4, "B")], album: nil)))
        let after = try XCTUnwrap(queueRows(resolve(queue: [item(4, "B")], history: [item(3, "A")], album: nil)))
        XCTAssertEqual(before[0].id, after[0].id)
        XCTAssertEqual(before[1].id, after[1].id)
    }

    // MARK: - None

    func test_none_whenSingleItemAndNoHistory() {
        XCTAssertEqual(resolve(queue: [item(1, "Solo", album: "Single")], album: nil), .none)
    }

    func test_none_whenQueueEmpty() {
        // Radio: nothing in the queue, even with session history.
        XCTAssertEqual(resolve(queue: [], history: [item(1, "Before")], album: nil), .none)
    }

    func test_none_whenNothingPlaying() {
        let list = PlaybackList.resolve(
            nowPlaying: nil, queue: [item(1, "A"), item(2, "B")], history: [],
            album: nil, shuffle: false, knownLengths: [:], canJumpToPlayed: false)
        XCTAssertEqual(list, .none)
    }

    func test_queueMode_singleItemWithHistory() throws {
        let rows = try XCTUnwrap(queueRows(resolve(queue: [item(2, "Now")], history: [item(1, "Then")], album: nil)))
        XCTAssertEqual(rows.map(\.phase), [.played, .current])
    }

    // MARK: - SessionHistory

    func test_observe_appendsItemThatLeftTheHead() {
        var h = SessionHistory()
        h.observe(queue: [item(1, "A"), item(2, "B"), item(3, "C")])
        XCTAssertEqual(h.items, [])
        h.observe(queue: [item(2, "B"), item(3, "C")])
        XCTAssertEqual(h.items.map(\.queueItemId), [1])
        h.observe(queue: [item(3, "C")])
        XCTAssertEqual(h.items.map(\.queueItemId), [1, 2])
    }

    func test_observe_skipForward_appendsOnlyTheOldHead() {
        var h = SessionHistory()
        h.observe(queue: [item(1, "A"), item(2, "B"), item(3, "C")])
        h.observe(queue: [item(3, "C")])  // jumped from A to C; B never played
        XCTAssertEqual(h.items.map(\.queueItemId), [1])
    }

    func test_observe_isIdempotentForSameQueue() {
        var h = SessionHistory()
        let q1 = [item(1, "A"), item(2, "B")]
        let q2 = [item(2, "B")]
        h.observe(queue: q1)
        h.observe(queue: q2)
        let snapshot = h
        h.observe(queue: q2)
        h.observe(queue: q2)
        XCTAssertEqual(h, snapshot)
        XCTAssertEqual(h.items.map(\.queueItemId), [1])
    }

    func test_observe_emptyQueue_isIgnored() {
        var h = SessionHistory()
        h.observe(queue: [item(1, "A"), item(2, "B")])
        h.observe(queue: [])
        h.observe(queue: [item(1, "A"), item(2, "B")])
        XCTAssertEqual(h.items, [])
    }

    func test_observe_capsAt50_droppingOldest() {
        var h = SessionHistory()
        for i in 0...60 {
            h.observe(queue: [item(i, "T\(i)"), item(i + 1, "T\(i + 1)")])
        }
        XCTAssertEqual(SessionHistory.capacity, 50)
        XCTAssertEqual(h.items.count, 50)
        XCTAssertEqual(h.items.first?.queueItemId, 10, "oldest kept")
        XCTAssertEqual(h.items.last?.queueItemId, 59, "newest last")
    }

    func test_observe_jumpBackToHistoryItem_truncatesHistoryFromIt() {
        var h = SessionHistory()
        h.observe(queue: [item(1, "A"), item(2, "B"), item(3, "C"), item(4, "D")])
        h.observe(queue: [item(2, "B"), item(3, "C"), item(4, "D")])
        h.observe(queue: [item(3, "C"), item(4, "D")])
        h.observe(queue: [item(4, "D")])
        XCTAssertEqual(h.items.map(\.queueItemId), [1, 2, 3])
        h.observe(queue: [item(2, "B"), item(3, "C"), item(4, "D")])
        XCTAssertEqual(h.items.map(\.queueItemId), [1])
    }

    func test_observe_recordsLengthsByTitle() {
        var h = SessionHistory()
        h.observe(queue: [item(1, "A", length: 100), item(2, "B", length: 120), item(3, "C", length: nil)])
        XCTAssertEqual(h.knownLengths, [key("Album", "A"): 100, key("Album", "B"): 120])
        h.observe(queue: [item(2, "B", length: 120)])
        XCTAssertEqual(h.knownLengths[key("Album", "A")], 100, "kept after the track leaves the queue")
        XCTAssertEqual(key("Album", " a "), key("album", "A"), "normalized like the alignment")
    }

    func test_reset_clearsEverything() {
        var h = SessionHistory()
        h.observe(queue: [item(1, "A"), item(2, "B")])
        h.observe(queue: [item(2, "B")])
        h.reset()
        XCTAssertEqual(h, SessionHistory())
        h.observe(queue: [item(3, "C")])
        XCTAssertEqual(h.items, [], "no stale head after reset")
    }
}
