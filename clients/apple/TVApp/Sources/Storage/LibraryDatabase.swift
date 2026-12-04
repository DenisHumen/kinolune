// SPDX-License-Identifier: MPL-2.0
// TV-006: the tvOS library database in Application Support (ADR-NNNN).
//
// A small SQLite database: library items and watch progress. It is the
// app-side store until the core's library (LIB-001) is exposed over FFI;
// the schema keeps the same split, so moving to the core is a data copy.
// Progress lives in its own table and is never written by a rescan, so
// refreshing the library cannot lose it.
import Foundation
import SQLite3

/// A movie, show or episode in the library.
struct LibraryItem: Equatable, Hashable, Sendable {
    enum Kind: String, Sendable {
        case movie
        case show
        case episode
    }

    var id: String
    var kind: Kind
    var title: String
    var year: Int?
    /// Remote poster (server or metadata provider); the file is cached in
    /// Caches and fetched again after a purge.
    var posterURL: String?
    /// Source the item was found in (for a rescan).
    var sourceID: String
    var addedAt: Date
}

/// Watch progress of one item.
struct PlaybackProgress: Equatable, Sendable {
    var itemID: String
    /// Seconds.
    var position: Double
    /// Seconds.
    var duration: Double
    var watched: Bool
    var updatedAt: Date
}

enum LibraryDatabaseError: Error, Equatable {
    case open(String)
    case sqlite(code: Int32, message: String)
}

/// SQLite store of the library. All calls are serialised by a lock, so one
/// instance may be shared between the UI and background recovery.
final class LibraryDatabase: @unchecked Sendable {
    static let schemaVersion: Int32 = 1

    let url: URL
    private var db: OpaquePointer?
    private let lock = NSLock()

    init(url: URL) throws {
        self.url = url
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(url.path, &handle, flags, nil)
        guard rc == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "code \(rc)"
            sqlite3_close(handle)
            throw LibraryDatabaseError.open(message)
        }
        db = handle
        do {
            try migrate()
        } catch {
            close()
            throw error
        }
    }

    deinit { close() }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        if let db {
            sqlite3_close_v2(db)
            self.db = nil
        }
    }

    // MARK: Items

    /// Inserts or refreshes items (a scan result). Progress is untouched.
    func upsert(_ items: [LibraryItem]) throws {
        try locked {
            try exec("BEGIN IMMEDIATE")
            do {
                for item in items {
                    try run(
                        """
                        INSERT INTO items (id, kind, title, year, poster_url, source_id, added_at)
                        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
                        ON CONFLICT(id) DO UPDATE SET
                          kind = excluded.kind, title = excluded.title, year = excluded.year,
                          poster_url = excluded.poster_url, source_id = excluded.source_id
                        """,
                        [.text(item.id), .text(item.kind.rawValue), .text(item.title),
                         item.year.map { .int(Int64($0)) } ?? .null,
                         item.posterURL.map { .text($0) } ?? .null,
                         .text(item.sourceID), .real(item.addedAt.timeIntervalSince1970)]
                    )
                }
                try exec("COMMIT")
            } catch {
                try? exec("ROLLBACK")
                throw error
            }
        }
    }

    /// Items, most recently added first.
    func items() throws -> [LibraryItem] {
        try locked {
            try query(
                "SELECT id, kind, title, year, poster_url, source_id, added_at FROM items ORDER BY added_at DESC, id",
                []
            ) { row in
                LibraryItem(
                    id: row.text(0) ?? "",
                    kind: LibraryItem.Kind(rawValue: row.text(1) ?? "") ?? .movie,
                    title: row.text(2) ?? "",
                    year: row.int(3).map(Int.init),
                    posterURL: row.text(4),
                    sourceID: row.text(5) ?? "",
                    addedAt: Date(timeIntervalSince1970: row.real(6) ?? 0)
                )
            }
        }
    }

    func itemCount() throws -> Int {
        try locked {
            try query("SELECT COUNT(*) FROM items", []) { Int($0.int(0) ?? 0) }.first ?? 0
        }
    }

    // MARK: Progress

    func setProgress(_ progress: PlaybackProgress) throws {
        try locked {
            try run(
                """
                INSERT INTO progress (item_id, position, duration, watched, updated_at)
                VALUES (?1, ?2, ?3, ?4, ?5)
                ON CONFLICT(item_id) DO UPDATE SET
                  position = excluded.position, duration = excluded.duration,
                  watched = excluded.watched, updated_at = excluded.updated_at
                """,
                [.text(progress.itemID), .real(progress.position), .real(progress.duration),
                 .int(progress.watched ? 1 : 0), .real(progress.updatedAt.timeIntervalSince1970)]
            )
        }
    }

    func progress(for itemID: String) throws -> PlaybackProgress? {
        try locked {
            try query(
                "SELECT item_id, position, duration, watched, updated_at FROM progress WHERE item_id = ?1",
                [.text(itemID)],
                map: Self.progressRow
            ).first
        }
    }

    /// All progress rows, most recently updated first.
    func allProgress() throws -> [PlaybackProgress] {
        try locked {
            try query(
                "SELECT item_id, position, duration, watched, updated_at FROM progress ORDER BY updated_at DESC, item_id",
                [],
                map: Self.progressRow
            )
        }
    }

    private static func progressRow(_ row: Row) -> PlaybackProgress {
        PlaybackProgress(
            itemID: row.text(0) ?? "",
            position: row.real(1) ?? 0,
            duration: row.real(2) ?? 0,
            watched: (row.int(3) ?? 0) != 0,
            updatedAt: Date(timeIntervalSince1970: row.real(4) ?? 0)
        )
    }

    // MARK: Schema

    private func migrate() throws {
        try locked {
            try exec("PRAGMA journal_mode = WAL")
            try exec("PRAGMA foreign_keys = ON")
            let version = try query("PRAGMA user_version", []) { $0.int(0) ?? 0 }.first ?? 0
            if version < 1 {
                try exec(
                    """
                    CREATE TABLE IF NOT EXISTS items (
                      id TEXT PRIMARY KEY NOT NULL,
                      kind TEXT NOT NULL,
                      title TEXT NOT NULL,
                      year INTEGER,
                      poster_url TEXT,
                      source_id TEXT NOT NULL,
                      added_at REAL NOT NULL
                    );
                    CREATE TABLE IF NOT EXISTS progress (
                      item_id TEXT PRIMARY KEY NOT NULL,
                      position REAL NOT NULL,
                      duration REAL NOT NULL,
                      watched INTEGER NOT NULL DEFAULT 0,
                      updated_at REAL NOT NULL
                    );
                    PRAGMA user_version = 1;
                    """
                )
            }
        }
    }

    // MARK: SQLite plumbing (call with the lock held)

    enum Value {
        case null
        case int(Int64)
        case real(Double)
        case text(String)
    }

    struct Row {
        fileprivate let statement: OpaquePointer

        func isNull(_ column: Int32) -> Bool { sqlite3_column_type(statement, column) == SQLITE_NULL }

        func text(_ column: Int32) -> String? {
            guard !isNull(column), let raw = sqlite3_column_text(statement, column) else { return nil }
            return String(cString: raw)
        }

        func int(_ column: Int32) -> Int64? {
            isNull(column) ? nil : sqlite3_column_int64(statement, column)
        }

        func real(_ column: Int32) -> Double? {
            isNull(column) ? nil : sqlite3_column_double(statement, column)
        }
    }

    private func locked<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private func handle() throws -> OpaquePointer {
        guard let db else { throw LibraryDatabaseError.open("database is closed") }
        return db
    }

    private func error(_ code: Int32) -> LibraryDatabaseError {
        let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "closed"
        return .sqlite(code: code, message: message)
    }

    private func exec(_ sql: String) throws {
        let rc = sqlite3_exec(try handle(), sql, nil, nil, nil)
        guard rc == SQLITE_OK else { throw error(rc) }
    }

    private func prepare(_ sql: String, _ values: [Value]) throws -> OpaquePointer {
        var statement: OpaquePointer?
        let rc = sqlite3_prepare_v2(try handle(), sql, -1, &statement, nil)
        guard rc == SQLITE_OK, let statement else { throw error(rc) }
        // SQLITE_TRANSIENT: SQLite copies the bound text.
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in values.enumerated() {
            let position = Int32(index + 1)
            let bound: Int32 = switch value {
            case .null: sqlite3_bind_null(statement, position)
            case let .int(v): sqlite3_bind_int64(statement, position, v)
            case let .real(v): sqlite3_bind_double(statement, position, v)
            case let .text(v): sqlite3_bind_text(statement, position, v, -1, transient)
            }
            guard bound == SQLITE_OK else {
                sqlite3_finalize(statement)
                throw error(bound)
            }
        }
        return statement
    }

    private func run(_ sql: String, _ values: [Value]) throws {
        let statement = try prepare(sql, values)
        defer { sqlite3_finalize(statement) }
        let rc = sqlite3_step(statement)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else { throw error(rc) }
    }

    private func query<T>(_ sql: String, _ values: [Value], map: (Row) throws -> T) throws -> [T] {
        let statement = try prepare(sql, values)
        defer { sqlite3_finalize(statement) }
        var out: [T] = []
        while true {
            let rc = sqlite3_step(statement)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw error(rc) }
            out.append(try map(Row(statement: statement)))
        }
        return out
    }
}
