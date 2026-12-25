// SPDX-License-Identifier: MPL-2.0
//! Local sources inside the folder of another one (BUG-363). A scan of the
//! outer source leaves out a folder that is a source itself, so what is
//! nested decides what the outer source has.

use rusqlite::Connection;

/// To call when the local source at `uri` is removed, turned on or off for
/// the library, or moves: the scanned sources around it are owed a full
/// scan, which takes its files in or lets them go. The change watcher does
/// it when it starts next.
pub fn owe_outer_scans(conn: &Connection, uri: &str) -> rusqlite::Result<usize> {
    conn.execute(
        "UPDATE sources SET last_scan_finished_at_ms = NULL
          WHERE kind = 'local' AND last_scan_started_at_ms IS NOT NULL AND uri <> ?1
            AND substr(?1, 1, length(rtrim(uri, '/')) + 1) = rtrim(uri, '/') || '/'",
        [uri],
    )
}
