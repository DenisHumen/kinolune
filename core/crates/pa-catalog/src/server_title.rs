// SPDX-License-Identifier: MPL-2.0
//! A title the user's own server has and the scan has not reached yet
//! (BUG-415): its folder alone is read, so its ordinary page can open now.

use std::sync::TryLockError;
use std::time::{Duration, Instant};

use pa_library::rusqlite::{Connection, OptionalExtension, params};
use pa_scanner::{CancelToken, ScanOptions};
use pa_vfs::VfsPath;

use crate::{Catalog, Error, ItemRef, sources};

/// A title as the server names it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ServerTitle {
    /// The app's source of the server.
    pub source_id: i64,
    /// The file of a movie, the folder of a show; relative to the source.
    pub path: String,
    /// A show (or anime series), not a movie.
    pub series: bool,
    pub tmdb_id: Option<i64>,
}

/// How often a scan that runs is asked whether it has brought the title.
const LOOK: Duration = Duration::from_millis(250);

impl Catalog {
    /// The item of `title`. When the library does not have it yet, the
    /// folder of the title is read; while a scan runs, it is waited for, as
    /// that brings the title too. `None` after `wait`, or when the server
    /// does not have the title any more.
    ///
    /// Lengths, streams and pictures come with the next scan, which the
    /// source is owed then.
    pub fn bring_server_title(
        &self,
        title: &ServerTitle,
        wait: Duration,
    ) -> Result<Option<ItemRef>, Error> {
        let start = Instant::now();
        loop {
            if let Some(item) = find(&pa_library::open(&self.path)?, title)? {
                return Ok(Some(item));
            }
            let serial = match self.scan_lock.try_lock() {
                Ok(l) => Some(l),
                Err(TryLockError::Poisoned(p)) => Some(p.into_inner()),
                Err(TryLockError::WouldBlock) => None,
            };
            if serial.is_some() {
                self.read_folder(title)?;
                drop(serial);
                return find(&pa_library::open(&self.path)?, title);
            }
            if start.elapsed() >= wait {
                return Ok(None);
            }
            std::thread::sleep(LOOK);
        }
    }

    /// Lists the folder of `title` and recognizes what the server knows.
    fn read_folder(&self, title: &ServerTitle) -> Result<(), Error> {
        let mut conn = pa_library::open(&self.path)?;
        let Some(source) = sources::get(&conn, title.source_id)? else {
            return Err(Error::NotFound(format!("source {}", title.source_id)));
        };
        let path = VfsPath::parse(&absolute(&title.path))?;
        let folder = if title.series {
            path
        } else {
            path.parent().unwrap_or_else(VfsPath::root)
        };
        let vfs = self.connector().connect(&source)?;
        let vfs = vfs.as_ref();
        let skip: Vec<_> = sources::nested(&conn, &source)?
            .into_iter()
            .map(|(folder, _)| folder)
            .collect();
        let cancel = CancelToken::new();
        let options = ScanOptions {
            subtree: Some(folder.clone()),
            skip: skip.clone(),
            ..ScanOptions::default()
        };
        let report = pa_scanner::scan(
            &mut conn,
            title.source_id,
            vfs,
            &options,
            &cancel,
            &mut |_| {},
        )?;
        if vfs.knows_hashes() {
            crate::fingerprint::fill_missing(&mut conn, title.source_id, vfs, &mut |_, _| {})?;
        }
        crate::scan::analyze_subtree(&mut conn, title.source_id, vfs, &folder, &skip, &cancel);
        crate::recognize::run_known(&mut conn, title.source_id)?;
        if find(&conn, title)?.is_none() {
            // The server does not know what it is either: as in a scan.
            let _ = crate::probe::run(
                &conn,
                title.source_id,
                vfs,
                crate::probe::ProbeScope::First,
                &cancel,
                &mut |_, _| {},
            )?;
            crate::content_kind::classify(&mut conn, title.source_id)?;
            crate::recognize::run(&mut conn, title.source_id, &mut |_, _| {})?;
        }
        pa_library::search::sync(&conn)?;
        if report.added + report.changed + report.restored > 0 {
            self.owe_scan(title.source_id);
        }
        Ok(())
    }
}

/// `files.path` of a path relative to the source.
fn absolute(rel: &str) -> String {
    format!("/{}", rel.trim_matches('/'))
}

/// The item of `title` with a file of this source, if the library has it.
fn find(conn: &Connection, title: &ServerTitle) -> Result<Option<ItemRef>, Error> {
    let path = absolute(&title.path);
    // Below the folder of a show: from `folder/` up to the next character
    // after `/`.
    let (from, to) = if title.series {
        (format!("{path}/"), format!("{path}0"))
    } else {
        (path.clone(), format!("{path}\u{1}"))
    };
    let work: Option<(i64, String)> = conn
        .query_row(
            "SELECT w.id, w.kind FROM files f
             JOIN matches m ON m.file_id = f.id AND m.state <> 'rejected'
             JOIN works w ON w.id = m.work_id
             LEFT JOIN external_ids x ON x.work_id = w.id AND x.provider = 'tmdb'
                  AND x.ext_kind = ?5 AND x.ext_id = ?6
             WHERE f.source_id = ?1 AND f.missing_since_ms IS NULL
               AND (w.kind = 'movie') = ?4
               AND (x.ext_id IS NOT NULL OR (f.path >= ?2 AND f.path < ?3))
             ORDER BY x.ext_id IS NULL, f.path LIMIT 1",
            params![
                title.source_id,
                from,
                to,
                !title.series,
                if title.series { "tv" } else { "movie" },
                title.tmdb_id.map(|id| id.to_string()).unwrap_or_default(),
            ],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()?;
    Ok(work.map(|(id, kind)| {
        if kind == "movie" {
            ItemRef::Movie(id)
        } else {
            ItemRef::Show(id)
        }
    }))
}
