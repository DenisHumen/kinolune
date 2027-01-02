// SPDX-License-Identifier: MPL-2.0
//! Media sources (`sources`).

use std::path::{Path, PathBuf};

use pa_library::rusqlite::{Connection, OptionalExtension, Row, TransactionBehavior, params};
use pa_vfs::VfsPath;

use crate::{Catalog, Error, uri};

/// A place the library scans.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Source {
    /// `sources.id`.
    pub id: i64,
    /// `local` (a folder) or `smb`.
    pub kind: String,
    pub name: String,
    /// Root URI without credentials: `file:///…` or `smb://host/share/dir`.
    pub uri: String,
    pub username: Option<String>,
    /// Local path of the root for `file://` sources.
    pub local_root: Option<PathBuf>,
    /// Rescanned automatically (NET-011 `auto_scan`, and the source is
    /// enabled and scanned into the library): the change watcher
    /// ([`crate::watch`]) follows it.
    pub auto_scan: bool,
}

const COLUMNS: &str =
    "id, kind, name, uri, username, (enabled AND scan_into_library AND auto_scan)";

fn source_from_row(r: &Row<'_>) -> pa_library::rusqlite::Result<Source> {
    let uri: String = r.get(3)?;
    Ok(Source {
        id: r.get(0)?,
        kind: r.get(1)?,
        name: r.get(2)?,
        local_root: uri::file_uri_to_path(&uri),
        uri,
        username: r.get(4)?,
        auto_scan: r.get(5)?,
    })
}

pub(crate) fn list(conn: &Connection) -> Result<Vec<Source>, Error> {
    let mut stmt = conn.prepare(&format!(
        // `twitch_archive`: folders of saved Twitch files (TWI-019), not
        // media library sources.
        "SELECT {COLUMNS} FROM sources WHERE kind <> 'twitch_archive' ORDER BY position, name, id"
    ))?;
    let rows = stmt.query_map([], source_from_row)?;
    Ok(rows.collect::<Result<_, _>>()?)
}

pub(crate) fn get(conn: &Connection, id: i64) -> Result<Option<Source>, Error> {
    Ok(conn
        .query_row(
            &format!("SELECT {COLUMNS} FROM sources WHERE id = ?1"),
            [id],
            source_from_row,
        )
        .optional()?)
}

/// The files of source `id` are on this device; also when there is no such
/// source (any more).
pub(crate) fn is_local(conn: &Connection, id: i64) -> Result<bool, Error> {
    Ok(conn
        .query_row("SELECT kind FROM sources WHERE id = ?1", [id], |r| {
            r.get::<_, String>(0)
        })
        .optional()?
        .is_none_or(|kind| kind == "local"))
}

/// Whether "Add files to the library" is off for source `id` (BUG-474).
pub(crate) fn outside_library(conn: &Connection, id: i64) -> Result<bool, Error> {
    Ok(conn
        .query_row(
            "SELECT NOT scan_into_library FROM sources WHERE id = ?1",
            [id],
            |r| r.get(0),
        )
        .optional()?
        .unwrap_or(false))
}

/// The folders of the local source `outer` that are library sources of their
/// own (BUG-363): scanned as part of `outer` too, every file in them would be
/// there twice. Each with the id of its source. A folder that shares files
/// with a personal library or a profile's white list of `outer` is not one of
/// them: they read the files of `outer`, and would lose these.
pub(crate) fn nested(conn: &Connection, outer: &Source) -> Result<Vec<(VfsPath, i64)>, Error> {
    let Some(root) = &outer.local_root else {
        return Ok(Vec::new());
    };
    let mut stmt = conn.prepare(
        "SELECT uri, id FROM sources
          WHERE id <> ?1 AND kind = 'local' AND enabled AND scan_into_library",
    )?;
    let inner = stmt
        .query_map([outer.id], |r| {
            Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?))
        })?
        .collect::<Result<Vec<_>, _>>()?;
    if inner.is_empty() {
        return Ok(Vec::new());
    }
    let mut stmt = conn.prepare(
        "SELECT path FROM personal_library_folders WHERE source_id = ?1
         UNION SELECT path FROM profile_folders WHERE source_id = ?1
         UNION SELECT f.path FROM personal_library_files p JOIN files f ON f.id = p.file_id
                WHERE f.source_id = ?1",
    )?;
    let used = stmt
        .query_map([outer.id], |r| r.get::<_, String>(0))?
        .collect::<Result<Vec<_>, _>>()?;
    Ok(inner
        .iter()
        .filter_map(|(uri, id)| Some((below(root, &uri::file_uri_to_path(uri)?)?, *id)))
        .filter(|(p, _)| {
            let p = Path::new(p.as_str());
            let shared = |u: &String| Path::new(u).starts_with(p) || p.starts_with(u);
            !used.iter().any(shared)
        })
        .collect())
}

/// Where `folder` is in `root`; `None` if it is not below it. The same folder
/// can have several paths: iOS has `/var/…` and `/private/var/…`. A link in
/// `root` that leads out of it is in it too: the scan follows links.
fn below(root: &Path, folder: &Path) -> Option<VfsPath> {
    let real = root.canonicalize().ok().zip(folder.canonicalize().ok());
    let rest = real
        .as_ref()
        .and_then(|(root, folder)| folder.strip_prefix(root).ok())
        .or_else(|| folder.strip_prefix(root).ok())?;
    let mut path = VfsPath::root();
    for name in rest {
        path = path.join(name.to_str()?).ok()?;
    }
    (!path.is_root()).then_some(path)
}

/// Id of the source with this URI, if any.
pub(crate) fn by_uri(conn: &Connection, uri: &str) -> Result<Option<i64>, Error> {
    Ok(conn
        .query_row(
            "SELECT id FROM sources WHERE uri = ?1 AND kind <> 'twitch_archive'",
            [uri],
            |r| r.get(0),
        )
        .optional()?)
}

/// Inserts a source and returns its id.
pub(crate) fn insert(
    conn: &Connection,
    kind: &str,
    name: &str,
    uri: &str,
    username: Option<&str>,
    now: i64,
) -> Result<i64, Error> {
    conn.execute(
        "INSERT INTO sources (kind, name, uri, username, position, created_at_ms)
         VALUES (?1, ?2, ?3, ?4, (SELECT ifnull(max(position), 0) + 1 FROM sources), ?5)",
        params![kind, name, uri, username, now],
    )?;
    Ok(conn.last_insert_rowid())
}

/// A source and what its last scan left (NET-011 columns), for a status
/// screen (TV-011 «Состояние»). Errors have their secrets masked already.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SourceScan {
    pub source: Source,
    /// Start of the last scan (Unix ms); `None` if it was never scanned.
    pub started_at_ms: Option<i64>,
    /// End of the last scan; `None` while it runs or was cut short.
    pub finished_at_ms: Option<i64>,
    /// The last connection or scan error and when it happened.
    pub last_error: Option<String>,
    pub last_error_at_ms: Option<i64>,
}

impl Catalog {
    /// Every source, whatever the active profile (the watcher, scans).
    pub(crate) fn all_sources(&self) -> Result<Vec<Source>, Error> {
        list(&self.lock())
    }

    /// Whether the library has any file, whatever the active profile.
    pub fn has_files(&self) -> Result<bool, Error> {
        Ok(self
            .lock()
            .query_row("SELECT EXISTS(SELECT 1 FROM main.files)", [], |r| r.get(0))?)
    }

    /// Sources in display order. A profile with a folder white list sees
    /// only the sources it has folders in (LIB-012).
    pub fn sources(&self) -> Result<Vec<Source>, Error> {
        let conn = self.lock();
        let mut all = list(&conn)?;
        let restricted: Option<bool> = conn
            .query_row(
                "SELECT restrict_folders FROM temp.active_profile",
                [],
                |r| r.get(0),
            )
            .optional()?;
        if restricted != Some(false) {
            let mut stmt = conn.prepare_cached(
                "SELECT 1 FROM temp.active_profile ap
                   JOIN profile_folders pf ON pf.profile_id = ap.profile_id
                  WHERE pf.source_id = ?1",
            )?;
            let mut kept = Vec::with_capacity(all.len());
            for s in all {
                if stmt.exists([s.id])? {
                    kept.push(s);
                }
            }
            all = kept;
        }
        Ok(all)
    }

    /// The sources the active profile sees ([`Catalog::sources`]) with the
    /// state of their last scan. Only reads.
    pub fn source_scans(&self) -> Result<Vec<SourceScan>, Error> {
        let sources = self.sources()?;
        let conn = self.lock();
        let mut stmt = conn.prepare_cached(
            "SELECT last_scan_started_at_ms, last_scan_finished_at_ms, last_error, last_error_at_ms
               FROM sources WHERE id = ?1",
        )?;
        let mut out = Vec::with_capacity(sources.len());
        for source in sources {
            let (started_at_ms, finished_at_ms, last_error, last_error_at_ms) = stmt
                .query_row([source.id], |r| {
                    Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?))
                })?;
            out.push(SourceScan {
                source,
                started_at_ms,
                finished_at_ms,
                last_error,
                last_error_at_ms,
            });
        }
        Ok(out)
    }

    /// Adds a source, or updates source `id` if given. `kind` is `local`
    /// (then `location` is an absolute folder path) or `smb` (then it is an
    /// `smb://` URI).
    pub fn add_source(
        &self,
        id: Option<i64>,
        kind: &str,
        name: &str,
        location: &str,
        username: Option<&str>,
    ) -> Result<Source, Error> {
        let uri = match kind {
            "local" => {
                let path = PathBuf::from(location);
                if !path.is_absolute() {
                    return Err(Error::Invalid(format!("not an absolute path: {location}")));
                }
                uri::path_to_file_uri(&path)
            }
            "smb" => {
                if !location.starts_with("smb://") {
                    return Err(Error::Invalid(format!("not an smb:// URI: {location}")));
                }
                location.to_owned()
            }
            other => return Err(Error::Invalid(format!("source kind {other}"))),
        };
        let conn = self.lock();
        let id = match id {
            Some(id) if get(&conn, id)?.is_some() => {
                conn.execute(
                    "UPDATE sources SET kind = ?2, name = ?3, uri = ?4, username = ?5 WHERE id = ?1",
                    params![id, kind, name, uri, username],
                )?;
                id
            }
            _ => insert(&conn, kind, name, &uri, username, crate::now_ms())?,
        };
        get(&conn, id)?.ok_or_else(|| Error::NotFound(format!("source {id}")))
    }

    /// Removes a source with its files, matches and tracks, and the works,
    /// episodes and music entities left without files.
    pub fn remove_source(&self, id: i64) -> Result<(), Error> {
        let mut conn = self.lock();
        // BUG-411: it reads before it writes, and a read that turns into a
        // write while another connection wrote is refused at once, without
        // the busy timeout. Taking the write lock first makes it wait.
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let local: Option<String> = tx
            .query_row(
                "SELECT uri FROM sources WHERE id = ?1 AND kind = 'local'",
                [id],
                |r| r.get(0),
            )
            .optional()?;
        pa_library::same_files::keep_choices(&tx, id)?;
        tx.execute("DELETE FROM sources WHERE id = ?1", [id])?;
        if let Some(uri) = local {
            pa_library::nested_sources::owe_outer_scans(&tx, &uri)?;
        }
        crate::recognize::remove_orphans(&tx)?;
        pa_library::music::remove_orphans(&tx)?;
        tx.commit()?;
        pa_library::search::sync(&conn)?;
        Ok(())
    }
}
