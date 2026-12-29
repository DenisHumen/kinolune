// SPDX-License-Identifier: MPL-2.0
//! The same file in two sources (LIB-034): equal size and equal OSHash.
//! The catalog groups them when it reads; this is what a source that goes
//! away leaves to the others.

use rusqlite::Connection;

/// To call before source `source_id` is deleted, in the same transaction:
/// the default version of a film whose file is there (`version_prefs`)
/// stays with the same file in another source.
pub fn keep_choices(conn: &Connection, source_id: i64) -> rusqlite::Result<usize> {
    conn.execute(
        "UPDATE version_prefs SET file_id = k.id
         FROM files f
         JOIN files k ON k.oshash = f.oshash AND k.size_bytes = f.size_bytes
                     AND k.source_id <> f.source_id
         WHERE f.id = version_prefs.file_id AND f.source_id = ?1
           AND k.missing_since_ms IS NULL
           AND EXISTS (SELECT 1 FROM matches m WHERE m.file_id = k.id
                         AND m.state <> 'rejected' AND m.work_id = version_prefs.work_id)",
        [source_id],
    )
}
