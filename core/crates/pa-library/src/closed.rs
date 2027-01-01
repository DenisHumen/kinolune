// SPDX-License-Identifier: MPL-2.0
//! UI-076: a library that was closed in order is opened without reading all
//! of it first.
//!
//! `PRAGMA quick_check` reads every page, and the first screen waited for it
//! on each start: the longer, the larger the library. Damage of the kind
//! BUG-076 repairs comes from a process or a computer that stopped in the
//! middle. So the last checkpoint before the app quits leaves a mark next to
//! the database ([`remember`]), and [`crate::open_known`] trusts a file that
//! is still exactly the one the mark speaks of. The check is not dropped: it
//! comes after the first screen, on the open database, and a mark older than
//! [`TRUSTED_MS`] since the last check that did run is not believed.
//!
//! Every opening takes the mark away: a crash leaves none, and the next start
//! checks the file before anything else, as always.

use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use crate::Error;
use crate::repair::{io, sibling};

/// How long a check of the whole file is believed.
pub const TRUSTED_MS: i64 = 7 * 24 * 60 * 60 * 1000;

/// Unix milliseconds, as the marks count them.
pub fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| i64::try_from(d.as_millis()).unwrap_or(i64::MAX))
}

fn mark(db: &Path) -> PathBuf {
    sibling(db, ".closed")
}

/// The size and the time of the last change of the file, and that nothing
/// waits in its log; `None`: the log holds something, or a file is not
/// readable.
fn state(db: &Path) -> Option<(u64, u128)> {
    match std::fs::metadata(sibling(db, "-wal")) {
        Ok(wal) if wal.len() > 0 => return None,
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => return None,
        _ => {}
    }
    let meta = std::fs::metadata(db).ok()?;
    let changed = meta.modified().ok()?.duration_since(UNIX_EPOCH).ok()?;
    (meta.len() > 0).then_some((meta.len(), changed.as_nanos()))
}

/// Leaves the mark for the database at `db`, whose whole log has just been
/// written into it and which was last found healthy at `checked_at_ms` (Unix
/// ms).
pub fn remember(db: &Path, checked_at_ms: i64) -> Result<(), Error> {
    let Some((len, changed)) = state(db) else {
        return Ok(());
    };
    std::fs::write(mark(db), format!("1 {len} {changed} {checked_at_ms}")).map_err(io)
}

/// Takes the mark away. Returns when the file was last checked, if it is
/// unchanged since the mark was left.
pub(crate) fn take(db: &Path) -> Option<i64> {
    let mark = mark(db);
    let text = std::fs::read_to_string(&mark).ok()?;
    // A mark that stays would outlive a crash.
    std::fs::remove_file(&mark).ok()?;
    let mut parts = text.split(' ');
    let known = parts.next() == Some("1");
    let len: u64 = parts.next()?.parse().ok()?;
    let changed: u128 = parts.next()?.parse().ok()?;
    let checked: i64 = parts.next()?.parse().ok()?;
    let fresh = (0..TRUSTED_MS).contains(&now_ms().saturating_sub(checked));
    (known && fresh && state(db)? == (len, changed)).then_some(checked)
}
