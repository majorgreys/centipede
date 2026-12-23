import Foundation
import SQLite3

public struct CachedArtist: Sendable, Equatable {
    public let roonId: String
    public let name: String
    public let sortName: String?
    public let imageKey: String?
    public let source: String?
    public let lastSeen: Date

    public init(
        roonId: String,
        name: String,
        sortName: String? = nil,
        imageKey: String? = nil,
        source: String? = nil,
        lastSeen: Date
    ) {
        self.roonId = roonId
        self.name = name
        self.sortName = sortName
        self.imageKey = imageKey
        self.source = source
        self.lastSeen = lastSeen
    }
}

public struct CachedAlbum: Sendable, Equatable {
    public let roonId: String
    public let title: String
    public let artistId: String?
    public let year: Int?
    public let imageKey: String?
    public let source: String?
    public let lastSeen: Date

    public init(
        roonId: String,
        title: String,
        artistId: String? = nil,
        year: Int? = nil,
        imageKey: String? = nil,
        source: String? = nil,
        lastSeen: Date
    ) {
        self.roonId = roonId
        self.title = title
        self.artistId = artistId
        self.year = year
        self.imageKey = imageKey
        self.source = source
        self.lastSeen = lastSeen
    }
}

public struct CachedTrack: Sendable, Equatable {
    public let roonId: String
    public let title: String
    public let albumId: String?
    public let artistId: String?
    public let lengthSec: Int?
    public let imageKey: String?
    public let lastSeen: Date

    public init(
        roonId: String,
        title: String,
        albumId: String? = nil,
        artistId: String? = nil,
        lengthSec: Int? = nil,
        imageKey: String? = nil,
        lastSeen: Date
    ) {
        self.roonId = roonId
        self.title = title
        self.albumId = albumId
        self.artistId = artistId
        self.lengthSec = lengthSec
        self.imageKey = imageKey
        self.lastSeen = lastSeen
    }
}

public struct LibraryStats: Sendable, Equatable {
    public let artistCount: Int
    public let albumCount: Int
    public let trackCount: Int
    public let lastWalkAt: Date?
    public let dbBytes: Int64

    public init(
        artistCount: Int,
        albumCount: Int,
        trackCount: Int,
        lastWalkAt: Date?,
        dbBytes: Int64
    ) {
        self.artistCount = artistCount
        self.albumCount = albumCount
        self.trackCount = trackCount
        self.lastWalkAt = lastWalkAt
        self.dbBytes = dbBytes
    }
}

public enum LibraryCacheError: Error {
    case openFailed(String)
    case statementFailed(sql: String, message: String)
    case schemaMigrationFailed(String)
}

public actor LibraryCache {
    public static var defaultPath: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("centipede", isDirectory: true)
            .appendingPathComponent("library.db", isDirectory: false)
    }

    private let path: URL
    private var db: OpaquePointer?

    public init(path: URL = LibraryCache.defaultPath) throws {
        self.path = path
        try openAndMigrate()
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    public func close() {
        if let db {
            sqlite3_close(db)
            self.db = nil
        }
    }

    // MARK: - Writes

    // An upsert of an existing row keeps two things the new row lacks:
    // `source = 'library'` (a play of something the walk saw must not demote
    // it to 'roon-live', or the lookup and the prune would stop seeing it),
    // and any nil column the old row had a value for (a play carries no
    // year or artist image, and must not erase the walk's).

    public func upsertArtist(_ artist: CachedArtist) throws {
        let db = try requireDb()
        try executeUpsertArtist(db: db, artist: artist)
    }

    public func upsertAlbum(_ album: CachedAlbum) throws {
        let db = try requireDb()
        try executeUpsertAlbum(db: db, album: album)
    }

    public func upsertTrack(_ track: CachedTrack) throws {
        let db = try requireDb()
        try executeUpsertTrack(db: db, track: track)
    }

    public func upsertArtists(_ artists: [CachedArtist]) throws {
        let db = try requireDb()
        try inTransaction(db: db) {
            for a in artists { try executeUpsertArtist(db: db, artist: a) }
        }
    }

    public func upsertAlbums(_ albums: [CachedAlbum]) throws {
        let db = try requireDb()
        try inTransaction(db: db) {
            for a in albums { try executeUpsertAlbum(db: db, album: a) }
        }
    }

    public func upsertTracks(_ tracks: [CachedTrack]) throws {
        let db = try requireDb()
        try inTransaction(db: db) {
            for t in tracks { try executeUpsertTrack(db: db, track: t) }
        }
    }

    // MARK: - Reads

    public func findArtists(query: String, limit: Int = 50) throws -> [CachedArtist] {
        let db = try requireDb()
        let sql = """
        SELECT roon_id, name, sort_name, image_key, source, last_seen
        FROM artists
        WHERE name LIKE ? COLLATE NOCASE
        ORDER BY name COLLATE NOCASE ASC
        LIMIT ?
        """
        let stmt = try prepare(db: db, sql: sql)
        defer { sqlite3_finalize(stmt) }
        try bindText(stmt: stmt, index: 1, value: "%\(query)%", sql: sql)
        try bindInt(stmt: stmt, index: 2, value: limit, sql: sql)

        var rows: [CachedArtist] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            if rc != SQLITE_ROW { throw stepError(db: db, sql: sql) }
            rows.append(CachedArtist(
                roonId: textColumn(stmt, 0) ?? "",
                name: textColumn(stmt, 1) ?? "",
                sortName: textColumn(stmt, 2),
                imageKey: textColumn(stmt, 3),
                source: textColumn(stmt, 4),
                lastSeen: Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(stmt, 5)))
            ))
        }
        return rows
    }

    public func albumsByArtist(roonId: String, limit: Int = 100) throws -> [CachedAlbum] {
        let db = try requireDb()
        let sql = """
        SELECT roon_id, title, artist_id, year, image_key, source, last_seen
        FROM albums
        WHERE artist_id = ?
        ORDER BY (year IS NULL) ASC, year DESC, title COLLATE NOCASE ASC
        LIMIT ?
        """
        let stmt = try prepare(db: db, sql: sql)
        defer { sqlite3_finalize(stmt) }
        try bindText(stmt: stmt, index: 1, value: roonId, sql: sql)
        try bindInt(stmt: stmt, index: 2, value: limit, sql: sql)
        return try readAlbumRows(stmt: stmt, db: db, sql: sql)
    }

    public func findAlbums(title query: String, artist: String? = nil, limit: Int = 50) throws -> [CachedAlbum] {
        let db = try requireDb()
        let sql: String
        if artist != nil {
            sql = """
            SELECT al.roon_id, al.title, al.artist_id, al.year, al.image_key, al.source, al.last_seen
            FROM albums AS al
            LEFT JOIN artists AS ar ON ar.roon_id = al.artist_id
            WHERE al.title LIKE ? COLLATE NOCASE
              AND ar.name LIKE ? COLLATE NOCASE
            ORDER BY (al.year IS NULL) ASC, al.year DESC, al.title COLLATE NOCASE ASC
            LIMIT ?
            """
        } else {
            sql = """
            SELECT roon_id, title, artist_id, year, image_key, source, last_seen
            FROM albums
            WHERE title LIKE ? COLLATE NOCASE
            ORDER BY (year IS NULL) ASC, year DESC, title COLLATE NOCASE ASC
            LIMIT ?
            """
        }
        let stmt = try prepare(db: db, sql: sql)
        defer { sqlite3_finalize(stmt) }
        try bindText(stmt: stmt, index: 1, value: "%\(query)%", sql: sql)
        if let artist {
            try bindText(stmt: stmt, index: 2, value: "%\(artist)%", sql: sql)
            try bindInt(stmt: stmt, index: 3, value: limit, sql: sql)
        } else {
            try bindInt(stmt: stmt, index: 2, value: limit, sql: sql)
        }
        return try readAlbumRows(stmt: stmt, db: db, sql: sql)
    }

    public func findTracks(query: String, limit: Int = 50) throws -> [CachedTrack] {
        let db = try requireDb()
        let sql = """
        SELECT roon_id, title, album_id, artist_id, length_sec, image_key, last_seen
        FROM tracks
        WHERE title LIKE ? COLLATE NOCASE
        ORDER BY last_seen DESC
        LIMIT ?
        """
        let stmt = try prepare(db: db, sql: sql)
        defer { sqlite3_finalize(stmt) }
        try bindText(stmt: stmt, index: 1, value: "%\(query)%", sql: sql)
        try bindInt(stmt: stmt, index: 2, value: limit, sql: sql)
        return try readTrackRows(stmt: stmt, db: db, sql: sql)
    }

    public func recentTracks(limit: Int = 20) throws -> [CachedTrack] {
        let db = try requireDb()
        let sql = """
        SELECT roon_id, title, album_id, artist_id, length_sec, image_key, last_seen
        FROM tracks
        ORDER BY last_seen DESC
        LIMIT ?
        """
        let stmt = try prepare(db: db, sql: sql)
        defer { sqlite3_finalize(stmt) }
        try bindInt(stmt: stmt, index: 1, value: limit, sql: sql)
        return try readTrackRows(stmt: stmt, db: db, sql: sql)
    }

    /// Returns the tracks belonging to a specific album, ordered by `last_seen DESC`
    /// (sort order is intentionally loose for now — a future migration can add
    /// `disc_num` / `track_num` once we capture them from Roon's browse hierarchy).
    public func tracksByAlbum(albumId: String, limit: Int = 200) throws -> [CachedTrack] {
        let db = try requireDb()
        let sql = """
        SELECT roon_id, title, album_id, artist_id, length_sec, image_key, last_seen
        FROM tracks
        WHERE album_id = ?
        ORDER BY last_seen DESC
        LIMIT ?
        """
        let stmt = try prepare(db: db, sql: sql)
        defer { sqlite3_finalize(stmt) }
        try bindText(stmt: stmt, index: 1, value: albumId, sql: sql)
        try bindInt(stmt: stmt, index: 2, value: limit, sql: sql)
        return try readTrackRows(stmt: stmt, db: db, sql: sql)
    }

    /// Returns up to `limit` random tracks. Empty cache yields `[]`.
    /// `ORDER BY RANDOM() LIMIT N` is fine for the expected scale (tens of
    /// thousands of rows); when the library grows past that we can switch
    /// to a reservoir / id-pivot strategy.
    public func randomTracks(limit: Int = 1) throws -> [CachedTrack] {
        let db = try requireDb()
        let sql = """
        SELECT roon_id, title, album_id, artist_id, length_sec, image_key, last_seen
        FROM tracks
        ORDER BY RANDOM()
        LIMIT ?
        """
        let stmt = try prepare(db: db, sql: sql)
        defer { sqlite3_finalize(stmt) }
        try bindInt(stmt: stmt, index: 1, value: limit, sql: sql)
        return try readTrackRows(stmt: stmt, db: db, sql: sql)
    }

    /// Returns up to `limit` random albums. Empty cache yields `[]`.
    public func randomAlbums(limit: Int = 1) throws -> [CachedAlbum] {
        let db = try requireDb()
        let sql = """
        SELECT roon_id, title, artist_id, year, image_key, source, last_seen
        FROM albums
        ORDER BY RANDOM()
        LIMIT ?
        """
        let stmt = try prepare(db: db, sql: sql)
        defer { sqlite3_finalize(stmt) }
        try bindInt(stmt: stmt, index: 1, value: limit, sql: sql)
        return try readAlbumRows(stmt: stmt, db: db, sql: sql)
    }

    // MARK: - Library (the walk's rows)

    /// The spelling of the library artist named `name` (ASCII case ignored), or nil.
    /// Only rows the walk saw (`source = 'library'`) count.
    func libraryArtistName(equalTo name: String) throws -> String? {
        let db = try requireDb()
        let sql = """
        SELECT name FROM artists
        WHERE source = 'library' AND name = ? COLLATE NOCASE
        ORDER BY last_seen DESC
        LIMIT 1
        """
        let stmt = try prepare(db: db, sql: sql)
        defer { sqlite3_finalize(stmt) }
        try bindText(stmt: stmt, index: 1, value: name, sql: sql)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return textColumn(stmt, 0)
    }

    /// The library album titled `title` (ASCII case ignored) with its
    /// artist's name, or nil. Only rows the walk saw count.
    func libraryAlbum(titled title: String) throws -> (title: String, artistName: String?)? {
        let db = try requireDb()
        let sql = """
        SELECT al.title, ar.name
        FROM albums AS al
        LEFT JOIN artists AS ar ON ar.roon_id = al.artist_id
        WHERE al.source = 'library' AND al.title = ? COLLATE NOCASE
        ORDER BY al.last_seen DESC
        LIMIT 1
        """
        let stmt = try prepare(db: db, sql: sql)
        defer { sqlite3_finalize(stmt) }
        try bindText(stmt: stmt, index: 1, value: title, sql: sql)
        guard sqlite3_step(stmt) == SQLITE_ROW, let found = textColumn(stmt, 0) else { return nil }
        return (found, textColumn(stmt, 1))
    }

    /// True when a library row still has a browse-key id from a RoonKit 0.2.x
    /// walk (not a `synth:` id): the cache needs a fresh walk whatever its
    /// `last_walk_at` says.
    public func hasLegacyLibraryRows() throws -> Bool {
        let db = try requireDb()
        let sql = """
        SELECT EXISTS (SELECT 1 FROM artists WHERE source = 'library' AND roon_id NOT LIKE 'synth:%')
            OR EXISTS (SELECT 1 FROM albums WHERE source = 'library' AND roon_id NOT LIKE 'synth:%')
            OR EXISTS (
                SELECT 1 FROM tracks
                WHERE roon_id NOT LIKE 'synth:%'
                  AND album_id IN (SELECT roon_id FROM albums WHERE source = 'library')
            )
        """
        return try scalarInt(db: db, sql: sql) != 0
    }

    /// Deletes every library row with a RoonKit 0.2.x browse-key id (not
    /// `synth:`): library artists and albums, and tracks on a library album
    /// that have such an id or whose album does. Returns the number of rows
    /// deleted. `roon-live` rows and `synth:` rows on `synth:` albums stay.
    public func dropLegacyLibraryRows() throws -> Int {
        let db = try requireDb()
        // Children before parents, while the album rows still say which
        // albums are legacy library albums.
        let statements = [
            """
            DELETE FROM tracks
            WHERE album_id IN (SELECT roon_id FROM albums WHERE source = 'library')
              AND (roon_id NOT LIKE 'synth:%' OR album_id NOT LIKE 'synth:%')
            """,
            "DELETE FROM albums WHERE source = 'library' AND roon_id NOT LIKE 'synth:%'",
            "DELETE FROM artists WHERE source = 'library' AND roon_id NOT LIKE 'synth:%'",
        ]
        var deleted = 0
        try inTransaction(db: db) {
            for sql in statements {
                let stmt = try prepare(db: db, sql: sql)
                defer { sqlite3_finalize(stmt) }
                if sqlite3_step(stmt) != SQLITE_DONE { throw stepError(db: db, sql: sql) }
                deleted += Int(sqlite3_changes(db))
            }
        }
        return deleted
    }

    /// Deletes rows with source 'library' whose last_seen is before `date`
    /// (artists, albums, tracks). Returns the number of rows deleted.
    ///
    /// Tracks have no source: a track goes when its album is a library album
    /// and the track itself wasn't seen since `date`, even if it was played
    /// (a play doesn't keep a track on a library album). Only `roon-live`
    /// artists and albums, and the tracks on `roon-live` albums, are never
    /// pruned.
    public func pruneLibraryRows(seenBefore date: Date) throws -> Int {
        let db = try requireDb()
        let cutoff = Int(date.timeIntervalSince1970)
        let statements = [
            """
            DELETE FROM tracks
            WHERE last_seen < ?
              AND album_id IN (SELECT roon_id FROM albums WHERE source = 'library')
            """,
            "DELETE FROM albums WHERE source = 'library' AND last_seen < ?",
            "DELETE FROM artists WHERE source = 'library' AND last_seen < ?",
        ]
        var deleted = 0
        try inTransaction(db: db) {
            for sql in statements {
                let stmt = try prepare(db: db, sql: sql)
                defer { sqlite3_finalize(stmt) }
                try bindInt(stmt: stmt, index: 1, value: cutoff, sql: sql)
                if sqlite3_step(stmt) != SQLITE_DONE { throw stepError(db: db, sql: sql) }
                deleted += Int(sqlite3_changes(db))
            }
        }
        return deleted
    }

    // MARK: - Meta

    public func stats() throws -> LibraryStats {
        let db = try requireDb()
        let artistCount = try scalarInt(db: db, sql: "SELECT COUNT(*) FROM artists")
        let albumCount  = try scalarInt(db: db, sql: "SELECT COUNT(*) FROM albums")
        let trackCount  = try scalarInt(db: db, sql: "SELECT COUNT(*) FROM tracks")
        let lastWalk    = try metaValue(db: db, key: "last_walk_at").flatMap {
            TimeInterval($0).map(Date.init(timeIntervalSince1970:))
        }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: path.path)[.size] as? Int64) ?? 0
        return LibraryStats(
            artistCount: artistCount,
            albumCount: albumCount,
            trackCount: trackCount,
            lastWalkAt: lastWalk,
            dbBytes: bytes ?? 0
        )
    }

    public func setLastWalkAt(_ date: Date) throws {
        let db = try requireDb()
        let sql = """
        INSERT INTO meta (key, value) VALUES ('last_walk_at', ?)
        ON CONFLICT(key) DO UPDATE SET value = excluded.value
        """
        let stmt = try prepare(db: db, sql: sql)
        defer { sqlite3_finalize(stmt) }
        try bindText(stmt: stmt, index: 1, value: String(Int(date.timeIntervalSince1970)), sql: sql)
        if sqlite3_step(stmt) != SQLITE_DONE { throw stepError(db: db, sql: sql) }
    }

    // MARK: - Schema

    private func openAndMigrate() throws {
        let dir = path.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path.path, &handle, flags, nil)
        guard rc == SQLITE_OK, let handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "rc=\(rc)"
            if let h = handle { sqlite3_close(h) }
            throw LibraryCacheError.openFailed(msg)
        }
        self.db = handle

        try exec(db: handle, sql: "PRAGMA journal_mode=WAL;")
        try exec(db: handle, sql: "PRAGMA foreign_keys=ON;")
        try exec(db: handle, sql: Self.schemaSQL)

        let metaInit = "INSERT OR IGNORE INTO meta (key, value) VALUES ('schema_version', '1')"
        try exec(db: handle, sql: metaInit)
    }

    private static let schemaSQL = """
    CREATE TABLE IF NOT EXISTS artists (
        roon_id    TEXT PRIMARY KEY,
        name       TEXT NOT NULL,
        sort_name  TEXT,
        image_key  TEXT,
        source     TEXT,
        last_seen  INTEGER NOT NULL
    );
    CREATE INDEX IF NOT EXISTS artists_name_idx ON artists(name COLLATE NOCASE);

    CREATE TABLE IF NOT EXISTS albums (
        roon_id     TEXT PRIMARY KEY,
        title       TEXT NOT NULL,
        artist_id   TEXT,
        year        INTEGER,
        image_key   TEXT,
        source      TEXT,
        last_seen   INTEGER NOT NULL
    );
    CREATE INDEX IF NOT EXISTS albums_artist_idx ON albums(artist_id);
    CREATE INDEX IF NOT EXISTS albums_year_idx ON albums(year DESC);
    CREATE INDEX IF NOT EXISTS albums_title_idx ON albums(title COLLATE NOCASE);

    CREATE TABLE IF NOT EXISTS tracks (
        roon_id     TEXT PRIMARY KEY,
        title       TEXT NOT NULL,
        album_id    TEXT,
        artist_id   TEXT,
        length_sec  INTEGER,
        image_key   TEXT,
        last_seen   INTEGER NOT NULL
    );
    CREATE INDEX IF NOT EXISTS tracks_album_idx ON tracks(album_id);
    CREATE INDEX IF NOT EXISTS tracks_title_idx ON tracks(title COLLATE NOCASE);

    CREATE TABLE IF NOT EXISTS meta (
        key   TEXT PRIMARY KEY,
        value TEXT NOT NULL
    );
    """

    // MARK: - SQLite helpers

    private func requireDb() throws -> OpaquePointer {
        guard let db else { throw LibraryCacheError.openFailed("database is closed") }
        return db
    }

    private func executeUpsertArtist(db: OpaquePointer, artist: CachedArtist) throws {
        let sql = """
        INSERT INTO artists (roon_id, name, sort_name, image_key, source, last_seen)
        VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT(roon_id) DO UPDATE SET
            name      = excluded.name,
            sort_name = COALESCE(excluded.sort_name, artists.sort_name),
            image_key = COALESCE(excluded.image_key, artists.image_key),
            source    = CASE WHEN artists.source = 'library' THEN 'library' ELSE excluded.source END,
            last_seen = excluded.last_seen
        """
        let stmt = try prepare(db: db, sql: sql)
        defer { sqlite3_finalize(stmt) }
        try bindText(stmt: stmt, index: 1, value: artist.roonId, sql: sql)
        try bindText(stmt: stmt, index: 2, value: artist.name, sql: sql)
        try bindOptionalText(stmt: stmt, index: 3, value: artist.sortName, sql: sql)
        try bindOptionalText(stmt: stmt, index: 4, value: artist.imageKey, sql: sql)
        try bindOptionalText(stmt: stmt, index: 5, value: artist.source, sql: sql)
        try bindInt(stmt: stmt, index: 6, value: Int(artist.lastSeen.timeIntervalSince1970), sql: sql)
        if sqlite3_step(stmt) != SQLITE_DONE { throw stepError(db: db, sql: sql) }
    }

    private func executeUpsertAlbum(db: OpaquePointer, album: CachedAlbum) throws {
        let sql = """
        INSERT INTO albums (roon_id, title, artist_id, year, image_key, source, last_seen)
        VALUES (?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(roon_id) DO UPDATE SET
            title     = excluded.title,
            artist_id = excluded.artist_id,
            year      = COALESCE(excluded.year, albums.year),
            image_key = COALESCE(excluded.image_key, albums.image_key),
            source    = CASE WHEN albums.source = 'library' THEN 'library' ELSE excluded.source END,
            last_seen = excluded.last_seen
        """
        let stmt = try prepare(db: db, sql: sql)
        defer { sqlite3_finalize(stmt) }
        try bindText(stmt: stmt, index: 1, value: album.roonId, sql: sql)
        try bindText(stmt: stmt, index: 2, value: album.title, sql: sql)
        try bindOptionalText(stmt: stmt, index: 3, value: album.artistId, sql: sql)
        try bindOptionalInt(stmt: stmt, index: 4, value: album.year, sql: sql)
        try bindOptionalText(stmt: stmt, index: 5, value: album.imageKey, sql: sql)
        try bindOptionalText(stmt: stmt, index: 6, value: album.source, sql: sql)
        try bindInt(stmt: stmt, index: 7, value: Int(album.lastSeen.timeIntervalSince1970), sql: sql)
        if sqlite3_step(stmt) != SQLITE_DONE { throw stepError(db: db, sql: sql) }
    }

    private func executeUpsertTrack(db: OpaquePointer, track: CachedTrack) throws {
        let sql = """
        INSERT INTO tracks (roon_id, title, album_id, artist_id, length_sec, image_key, last_seen)
        VALUES (?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(roon_id) DO UPDATE SET
            title      = excluded.title,
            album_id   = excluded.album_id,
            artist_id  = excluded.artist_id,
            length_sec = COALESCE(excluded.length_sec, tracks.length_sec),
            image_key  = COALESCE(excluded.image_key, tracks.image_key),
            last_seen  = excluded.last_seen
        """
        let stmt = try prepare(db: db, sql: sql)
        defer { sqlite3_finalize(stmt) }
        try bindText(stmt: stmt, index: 1, value: track.roonId, sql: sql)
        try bindText(stmt: stmt, index: 2, value: track.title, sql: sql)
        try bindOptionalText(stmt: stmt, index: 3, value: track.albumId, sql: sql)
        try bindOptionalText(stmt: stmt, index: 4, value: track.artistId, sql: sql)
        try bindOptionalInt(stmt: stmt, index: 5, value: track.lengthSec, sql: sql)
        try bindOptionalText(stmt: stmt, index: 6, value: track.imageKey, sql: sql)
        try bindInt(stmt: stmt, index: 7, value: Int(track.lastSeen.timeIntervalSince1970), sql: sql)
        if sqlite3_step(stmt) != SQLITE_DONE { throw stepError(db: db, sql: sql) }
    }

    private func readAlbumRows(stmt: OpaquePointer?, db: OpaquePointer, sql: String) throws -> [CachedAlbum] {
        var rows: [CachedAlbum] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            if rc != SQLITE_ROW { throw stepError(db: db, sql: sql) }
            rows.append(CachedAlbum(
                roonId: textColumn(stmt, 0) ?? "",
                title: textColumn(stmt, 1) ?? "",
                artistId: textColumn(stmt, 2),
                year: intColumn(stmt, 3),
                imageKey: textColumn(stmt, 4),
                source: textColumn(stmt, 5),
                lastSeen: Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(stmt, 6)))
            ))
        }
        return rows
    }

    private func readTrackRows(stmt: OpaquePointer?, db: OpaquePointer, sql: String) throws -> [CachedTrack] {
        var rows: [CachedTrack] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            if rc != SQLITE_ROW { throw stepError(db: db, sql: sql) }
            rows.append(CachedTrack(
                roonId: textColumn(stmt, 0) ?? "",
                title: textColumn(stmt, 1) ?? "",
                albumId: textColumn(stmt, 2),
                artistId: textColumn(stmt, 3),
                lengthSec: intColumn(stmt, 4),
                imageKey: textColumn(stmt, 5),
                lastSeen: Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(stmt, 6)))
            ))
        }
        return rows
    }

    private func inTransaction(db: OpaquePointer, _ work: () throws -> Void) throws {
        try exec(db: db, sql: "BEGIN")
        do {
            try work()
            try exec(db: db, sql: "COMMIT")
        } catch {
            _ = sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            throw error
        }
    }

    private func exec(db: OpaquePointer, sql: String) throws {
        var errPtr: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errPtr)
        if rc != SQLITE_OK {
            let msg = errPtr.map { String(cString: $0) } ?? "rc=\(rc)"
            if let errPtr { sqlite3_free(errPtr) }
            throw LibraryCacheError.statementFailed(sql: sql, message: msg)
        }
    }

    private func prepare(db: OpaquePointer, sql: String) throws -> OpaquePointer? {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        if rc != SQLITE_OK {
            throw LibraryCacheError.statementFailed(sql: sql, message: String(cString: sqlite3_errmsg(db)))
        }
        return stmt
    }

    /// SQLITE_TRANSIENT tells SQLite to copy the bound text immediately so the
    /// buffer is safe to free as soon as bind returns. Without this, passing
    /// a Swift `String` (whose UTF-8 buffer is only borrowed for the duration
    /// of `withCString`) into SQLite is a use-after-free.
    private static let SQLITE_TRANSIENT = unsafeBitCast(
        OpaquePointer(bitPattern: -1),
        to: sqlite3_destructor_type.self
    )

    private func bindText(stmt: OpaquePointer?, index: Int32, value: String, sql: String) throws {
        let rc = value.withCString { cstr in
            sqlite3_bind_text(stmt, index, cstr, -1, Self.SQLITE_TRANSIENT)
        }
        if rc != SQLITE_OK { throw bindError(stmt: stmt, sql: sql) }
    }

    private func bindOptionalText(stmt: OpaquePointer?, index: Int32, value: String?, sql: String) throws {
        if let value {
            try bindText(stmt: stmt, index: index, value: value, sql: sql)
        } else {
            let rc = sqlite3_bind_null(stmt, index)
            if rc != SQLITE_OK { throw bindError(stmt: stmt, sql: sql) }
        }
    }

    private func bindInt(stmt: OpaquePointer?, index: Int32, value: Int, sql: String) throws {
        let rc = sqlite3_bind_int64(stmt, index, sqlite3_int64(value))
        if rc != SQLITE_OK { throw bindError(stmt: stmt, sql: sql) }
    }

    private func bindOptionalInt(stmt: OpaquePointer?, index: Int32, value: Int?, sql: String) throws {
        if let value {
            try bindInt(stmt: stmt, index: index, value: value, sql: sql)
        } else {
            let rc = sqlite3_bind_null(stmt, index)
            if rc != SQLITE_OK { throw bindError(stmt: stmt, sql: sql) }
        }
    }

    private func bindError(stmt: OpaquePointer?, sql: String) -> LibraryCacheError {
        let msg = stmt.flatMap { sqlite3_db_handle($0).map { String(cString: sqlite3_errmsg($0)) } } ?? "bind failed"
        return LibraryCacheError.statementFailed(sql: sql, message: msg)
    }

    private func stepError(db: OpaquePointer, sql: String) -> LibraryCacheError {
        LibraryCacheError.statementFailed(sql: sql, message: String(cString: sqlite3_errmsg(db)))
    }

    private func textColumn(_ stmt: OpaquePointer?, _ index: Int32) -> String? {
        guard let cstr = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: cstr)
    }

    private func intColumn(_ stmt: OpaquePointer?, _ index: Int32) -> Int? {
        if sqlite3_column_type(stmt, index) == SQLITE_NULL { return nil }
        return Int(sqlite3_column_int64(stmt, index))
    }

    private func scalarInt(db: OpaquePointer, sql: String) throws -> Int {
        let stmt = try prepare(db: db, sql: sql)
        defer { sqlite3_finalize(stmt) }
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_ROW { return Int(sqlite3_column_int64(stmt, 0)) }
        if rc == SQLITE_DONE { return 0 }
        throw stepError(db: db, sql: sql)
    }

    private func metaValue(db: OpaquePointer, key: String) throws -> String? {
        let sql = "SELECT value FROM meta WHERE key = ?"
        let stmt = try prepare(db: db, sql: sql)
        defer { sqlite3_finalize(stmt) }
        try bindText(stmt: stmt, index: 1, value: key, sql: sql)
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_ROW { return textColumn(stmt, 0) }
        if rc == SQLITE_DONE { return nil }
        throw stepError(db: db, sql: sql)
    }
}
