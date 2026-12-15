// SPDX-License-Identifier: MPL-2.0
// BUG-090: a small real `kinolune-core.db` for tests. The core creates the
// file and its schema; the rows a scan and a metadata run would write are
// inserted here with SQL (PACore has no call that writes them).
import Foundation
import SQLite3
@testable import TVApp

enum CoreLibrarySeed {
    struct Failure: Error { let message: String }

    static func poster(_ id: String) -> String { "https://img.example/\(id).jpg" }
    static func still(_ id: String) -> String { "https://img.example/\(id)-still.jpg" }

    /// Movies 1…`movies` (the last is the newest) and, as work 900, a show
    /// with two episodes; every one has a poster, the episodes a still.
    static func create(at url: URL, movies: Int = 3) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        _ = try CoreLibrary(path: url.path) // creates and migrates the file
        var sql = """
        BEGIN;
        INSERT INTO sources (id, kind, name, uri, created_at_ms) VALUES (1, 'local', 'Disk', 'file:///media', 0);
        INSERT INTO works (id, kind, title, created_at_ms, updated_at_ms) VALUES (900, 'show', 'Sample Show', 0, 0);
        INSERT INTO external_ids (work_id, provider, ext_kind, ext_id) VALUES (900, 'tmdb', 'tv', '9000');
        INSERT INTO artwork (work_id, kind, provider, url) VALUES (900, 'poster', 'tmdb', '\(poster("s900"))');
        """
        for n in 1 ... max(1, movies) {
            sql += """
            INSERT INTO works (id, kind, title, year, created_at_ms, updated_at_ms)
              VALUES (\(n), 'movie', 'Sample Movie \(n)', \(2000 + n % 20), 0, 0);
            INSERT INTO external_ids (work_id, provider, ext_kind, ext_id)
              VALUES (\(n), 'tmdb', 'movie', '\(100 + n)');
            INSERT INTO files (id, source_id, path, size_bytes, duration_ms, added_at_ms)
              VALUES (\(n), 1, 'm\(n).mkv', 1, 6000000, \(1000 + n));
            INSERT INTO matches (id, file_id, work_id, confidence, state, decided_by, created_at_ms, updated_at_ms)
              VALUES (\(n), \(n), \(n), 1, 'auto', 'rule', 0, 0);
            INSERT INTO artwork (work_id, kind, provider, url)
              VALUES (\(n), 'poster', 'tmdb', '\(poster("m\(n)"))');
            """
        }
        for e in 1 ... 2 {
            sql += """
            INSERT INTO episodes (id, work_id, season_number, episode_number, title)
              VALUES (\(e), 900, 1, \(e), 'Episode \(e)');
            INSERT INTO files (id, source_id, path, size_bytes, duration_ms, added_at_ms)
              VALUES (\(9000 + e), 1, 'show/s1e\(e).mkv', 1, 2700000, \(e));
            INSERT INTO matches (id, file_id, work_id, confidence, state, decided_by, created_at_ms, updated_at_ms)
              VALUES (\(9000 + e), \(9000 + e), 900, 1, 'auto', 'rule', 0, 0);
            INSERT INTO match_episodes (match_id, position, episode_id) VALUES (\(9000 + e), 0, \(e));
            INSERT INTO artwork (episode_id, kind, provider, url)
              VALUES (\(e), 'still', 'tmdb', '\(still("e\(e)"))');
            """
        }
        try execute(sql + "COMMIT;", at: url)
    }

    static func execute(_ sql: String, at url: URL) throws {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { throw Failure(message: "open") }
        var error: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &error) == SQLITE_OK else {
            defer { sqlite3_free(error) }
            throw Failure(message: error.map { String(cString: $0) } ?? "sqlite")
        }
    }
}
