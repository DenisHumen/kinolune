// SPDX-License-Identifier: MPL-2.0
//! Ways to one file (LIB-034): the one place that says which files of the
//! library are the same file and which of them is played.
//!
//! The same folder is often in the library twice: as a Samba share and
//! through the user's own Kinolune server, as a local disk and its share.
//! Two rows of `files` are **the same file** when both the size and the
//! OSHash ([`crate::fingerprint`]) are equal; the size alone or the name
//! alone never is enough, and a file without a hash is only itself. Such
//! rows are *ways* to one file:
//!
//! - they are one [`Version`](crate::Version) of a title
//!   ([`version_key!`]), so nothing asks which of them to play;
//! - the item plays the best way ([`way_rank!`], [`play_order!`]): a copy
//!   downloaded to this device, a local disk, the user's Kinolune server,
//!   then shares and other servers, then clouds; a source that is switched
//!   off comes after all of them;
//! - when a way does not answer, also in the middle of a film,
//!   [`SourceOpener`](crate::SourceOpener) goes on with the next one
//!   ([`others`]): the bytes are the same, so any offset continues;
//! - what is known about one of them is not read again for another
//!   ([`share_facts`]).
//!
//! Nothing is stored: the groups come from `files.oshash` and
//! `files.size_bytes` when a list is read, so no migration is needed and a
//! source that goes away takes only its own ways with it.

use pa_library::rusqlite::{Connection, OptionalExtension, params};
use pa_vfs::VfsPath;

use crate::{Catalog, Error};

/// Order of the ways to a file, lowest first, as SQL on `files AS f` and
/// `sources AS s`.
macro_rules! way_rank {
    () => {
        "(CASE WHEN EXISTS (SELECT 1 FROM offline_files wo
                  JOIN offline_copies wc ON wc.id = wo.copy_id
                  JOIN storage_items wi ON wi.id = wc.storage_item_id AND wi.trashed_at_ms IS NULL
                 WHERE wo.source_id = f.source_id AND wo.path = f.path) THEN 0
        ELSE (CASE s.kind WHEN 'local' THEN 1 WHEN 'twitch_archive' THEN 1
                          WHEN 'kinolune' THEN 2
                          WHEN 'mega' THEN 4 WHEN 'gdrive' THEN 4 WHEN 'onedrive' THEN 4
                          WHEN 'dropbox' THEN 4 WHEN 'playlist' THEN 4
                          ELSE 3 END)
             + (CASE WHEN s.enabled THEN 0 ELSE 8 END) END)"
    };
}
pub(crate) use way_rank;

/// Key of one place a version is at, as SQL on `files AS f`: `NULL` for the
/// second and later parts of a split file (they belong to the way of
/// part 1), the disc group for a file of a disc, else the file itself.
macro_rules! way_key {
    () => {
        "(CASE WHEN EXISTS (SELECT 1 FROM file_group_members vp
                    WHERE vp.file_id = f.id AND vp.role = 'part' AND vp.part_no > 1) THEN NULL
       ELSE ifnull((SELECT 'g' || vg.id FROM file_group_members vm
                      JOIN file_groups vg ON vg.id = vm.group_id
                     WHERE vm.file_id = f.id AND vg.kind = 'disc' LIMIT 1), 'f' || f.id) END)"
    };
}
pub(crate) use way_key;

/// Key of what the file `f` plays (LIB-010, LIB-034), as SQL on
/// `files AS f`: distinct keys of a work or an episode are its versions.
/// `NULL` as in [`way_key!`]. A file is its size and OSHash; a split film
/// and a disc are those of all their files; while a hash is missing, the
/// way itself.
macro_rules! version_key {
    () => {
        "(CASE WHEN EXISTS (SELECT 1 FROM file_group_members vp
                    WHERE vp.file_id = f.id AND vp.role = 'part' AND vp.part_no > 1) THEN NULL
       ELSE ifnull(
         (SELECT ifnull(
              (SELECT CASE WHEN count(*) = count(vf.oshash)
                           THEN 's' || group_concat(vf.size_bytes || ':' || vf.oshash, ','
                                                    ORDER BY vf.size_bytes, vf.oshash) END
                 FROM file_group_members vn
                 JOIN files vf ON vf.id = vn.file_id AND vf.missing_since_ms IS NULL
                WHERE vn.group_id = vm.group_id
                  AND (vn.role = 'part'
                       OR (vg.kind = 'disc' AND vn.role NOT IN ('extra', 'sample', 'ignore')))),
              CASE WHEN vg.kind = 'disc' THEN 'g' || vg.id ELSE 'f' || f.id END)
            FROM file_group_members vm JOIN file_groups vg ON vg.id = vm.group_id
           WHERE vm.file_id = f.id AND (vg.kind = 'disc' OR vm.role = 'part')
           ORDER BY vg.kind = 'disc' DESC, vg.id LIMIT 1),
         CASE WHEN f.oshash IS NULL THEN 'f' || f.id
              ELSE 'h' || f.size_bytes || ':' || f.oshash END) END)"
    };
}
pub(crate) use version_key;

/// A file as itself, as SQL on `files AS f`: equal for the same file in two
/// places.
macro_rules! file_key {
    () => {
        "(CASE WHEN f.oshash IS NULL THEN 'f' || f.id
               ELSE 'h' || f.size_bytes || ':' || f.oshash END)"
    };
}
pub(crate) use file_key;

/// The name in the path of the `files` row `$f`, as SQL.
macro_rules! file_name {
    ($f:literal) => {
        concat!(
            "replace(",
            $f,
            ".path, rtrim(",
            $f,
            ".path, replace(",
            $f,
            ".path, '/', '')), '')"
        )
    };
}
pub(crate) use file_name;

/// What an item plays among its files, as SQL on `files AS f`,
/// `sources AS s` and `matches AS m`: the row with the lowest value. First
/// the version (the one of the file `$chosen`, an expression, else the
/// oldest: the lowest id among the same files of the work), then the best
/// way to it, then the lowest id.
macro_rules! play_order {
    ($chosen:literal) => {
        concat!(
            "(((CASE WHEN f.id = ",
            $chosen,
            " OR EXISTS (SELECT 1 FROM files cf WHERE cf.id = ",
            $chosen,
            " AND cf.oshash = f.oshash AND cf.size_bytes = f.size_bytes) THEN 0
          ELSE ifnull((SELECT min(tf.id) FROM files tf
                         JOIN matches tm ON tm.file_id = tf.id AND tm.state <> 'rejected'
                        WHERE tf.oshash = f.oshash AND tf.size_bytes = f.size_bytes
                          AND tf.missing_since_ms IS NULL AND tm.work_id = m.work_id), f.id)
          END) << 34) | (",
            $crate::ways::way_rank!(),
            " << 30) | (f.id & 1073741823))"
        )
    };
}
pub(crate) use play_order;

/// Whether the track `t` of the file `f` in the source `s` is a worse way to
/// a track that is listed (LIB-034), as SQL: the same bytes on the same
/// album, or in another source. Two copies in folders of one source without
/// an album stay two tracks: the folders are what tells them apart.
macro_rules! track_elsewhere {
    () => {
        concat!(
            "EXISTS (SELECT 1 FROM files bf
                JOIN music_tracks bt ON bt.file_id = bf.id
               WHERE f.oshash IS NOT NULL AND bf.oshash = f.oshash
                 AND bf.size_bytes = f.size_bytes AND bf.id <> f.id
                 AND bf.missing_since_ms IS NULL
                 AND (bt.album_id = t.album_id OR bf.source_id <> f.source_id)
                 AND ",
            pa_library::file_visible!("bf"),
            "
                 AND ((SELECT ",
            $crate::ways::way_rank!(),
            " FROM files f JOIN sources s ON s.id = f.source_id WHERE f.id = bf.id), bf.id)
                   < (",
            $crate::ways::way_rank!(),
            ", f.id))"
        )
    };
}
pub(crate) use track_elsewhere;

/// A place one version of an item can be played from.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Way {
    /// `files.id` (the first file of a disc or a split file).
    pub file_id: i64,
    pub source_id: i64,
    /// `sources.kind`: `local`, `kinolune`, `smb`…
    pub source_kind: String,
    pub source_name: String,
    /// Path relative to the source root.
    pub rel_path: String,
    /// Absolute local path for `file://` sources.
    pub local_path: Option<String>,
}

const OTHERS_SQL: &str = concat!(
    "
SELECT f.source_id, f.path
FROM files o
JOIN files f ON f.oshash = o.oshash AND f.size_bytes = o.size_bytes AND f.id <> o.id
            AND f.missing_since_ms IS NULL
JOIN sources s ON s.id = f.source_id
WHERE o.source_id = ?1 AND o.path = ?2 AND o.size_bytes > 0
  -- Known to be other titles: not this file, whatever the hash says.
  AND NOT EXISTS (SELECT 1 FROM matches ma JOIN matches mb ON mb.work_id <> ma.work_id
                   WHERE ma.file_id = o.id AND ma.state <> 'rejected'
                     AND mb.file_id = f.id AND mb.state <> 'rejected')
ORDER BY ",
    way_rank!(),
    ", f.id"
);

/// The other ways to the file `path` of source `source_id`, best first.
/// Whether the active profile may open them is for the caller to ask.
pub(crate) fn others(
    conn: &Connection,
    source_id: i64,
    path: &str,
) -> Result<Vec<(i64, VfsPath)>, Error> {
    let mut stmt = conn.prepare_cached(OTHERS_SQL)?;
    let rows = stmt
        .query_map(params![source_id, path], |r| {
            Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?))
        })?
        .collect::<Result<Vec<_>, _>>()?;
    rows.into_iter()
        .map(|(s, p)| Ok((s, VfsPath::parse(&p)?)))
        .collect()
}

/// The track that is listed for the file of track `track`: itself, or the
/// better way to the same file.
pub(crate) fn listed_track(conn: &Connection, track: i64) -> Result<i64, Error> {
    let best: Option<i64> = conn
        .prepare_cached(concat!(
            "SELECT t.id FROM music_tracks o JOIN files fo ON fo.id = o.file_id
             JOIN files f ON f.oshash = fo.oshash AND f.size_bytes = fo.size_bytes
                         AND f.missing_since_ms IS NULL
             JOIN music_tracks t ON t.file_id = f.id
             JOIN sources s ON s.id = f.source_id
             WHERE o.id = ?1
               AND (f.id = fo.id OR t.album_id = o.album_id OR f.source_id <> fo.source_id)
               AND ",
            pa_library::file_visible!("f"),
            " ORDER BY ",
            way_rank!(),
            ", f.id LIMIT 1"
        ))?
        .query_row([track], |r| r.get(0))
        .optional()?;
    Ok(best.unwrap_or(track))
}

/// A track among the ways to one song.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct TrackAt {
    pub album: Option<i64>,
    pub source: i64,
    /// Relative to the source root.
    pub path: String,
}

/// The tracks the lists leave out ([`track_elsewhere!`]), each with the one
/// they show instead. When a source has only a part of an album, the rest
/// comes from the other one, and both are still one album (and one
/// audiobook).
pub(crate) fn moved_tracks(conn: &Connection) -> Result<Vec<(TrackAt, TrackAt)>, Error> {
    let mut stmt = conn.prepare_cached(concat!(
        "SELECT o.id, t.id, t.album_id, f.source_id, f.path
         FROM music_tracks o JOIN files fo ON fo.id = o.file_id AND fo.missing_since_ms IS NULL
         JOIN files f ON f.oshash = fo.oshash AND f.size_bytes = fo.size_bytes
                     AND f.missing_since_ms IS NULL
         JOIN music_tracks t ON t.file_id = f.id
         JOIN sources s ON s.id = f.source_id
         WHERE EXISTS (SELECT 1 FROM files x WHERE x.oshash = fo.oshash
                         AND x.size_bytes = fo.size_bytes AND x.id <> fo.id
                         AND x.missing_since_ms IS NULL)
           AND (f.id = fo.id OR t.album_id = o.album_id OR f.source_id <> fo.source_id)
           AND ",
        pa_library::file_visible!("f"),
        " ORDER BY o.id, ",
        way_rank!(),
        ", f.id"
    ))?;
    let mut rows = stmt.query([])?;
    let mut out = Vec::new();
    // Of each track: its best way, then the row that is the track itself.
    let mut best: Option<(i64, i64, TrackAt)> = None;
    while let Some(r) = rows.next()? {
        let (of, id): (i64, i64) = (r.get(0)?, r.get(1)?);
        let at = TrackAt {
            album: r.get(2)?,
            source: r.get(3)?,
            path: crate::items::relative(&r.get::<_, String>(4)?),
        };
        if best.as_ref().is_none_or(|(o, ..)| *o != of) {
            best = Some((of, id, at.clone()));
        }
        if id == of
            && let Some((_, b, shown)) = &best
            && *b != of
        {
            out.push((at, shown.clone()));
        }
    }
    Ok(out)
}

/// Gives the files of `source_id` that were not read yet what the library
/// knows about the same file in another place: the probe (length, streams)
/// and the skip marks. A server or a share is not read for it again.
/// Returns how many files needed no probe.
pub(crate) fn share_facts(conn: &Connection, source_id: i64) -> Result<usize, Error> {
    let known = conn.execute(
        "UPDATE files SET
             container = k.container, duration_ms = k.duration_ms, video_json = k.video_json,
             audio_langs = k.audio_langs, sub_langs = k.sub_langs,
             audio_formats = k.audio_formats, embedded_tags_json = k.embedded_tags_json,
             probed_at_ms = k.probed_at_ms
         FROM files k
         WHERE files.source_id = ?1 AND files.probed_at_ms IS NULL
           AND files.oshash IS NOT NULL AND files.missing_since_ms IS NULL
           AND k.id = (SELECT x.id FROM files x
                        WHERE x.oshash = files.oshash AND x.size_bytes = files.size_bytes
                          AND x.id <> files.id AND x.probed_at_ms IS NOT NULL
                          AND x.container IS NOT NULL
                        ORDER BY x.id LIMIT 1)",
        [source_id],
    )?;
    // The marks keep the time stamp of the file they are given to: that is
    // how a changed file is told (`pa_library::skip`).
    for sql in [
        "INSERT OR IGNORE INTO skip_segments
             (file_id, kind, origin, start_ms, end_ms, confidence, updated_at_ms)
         SELECT f.id, g.kind, g.origin, g.start_ms, g.end_ms, g.confidence, g.updated_at_ms
         FROM files f
         JOIN files k ON k.oshash = f.oshash AND k.size_bytes = f.size_bytes AND k.id <> f.id
         JOIN skip_segments g ON g.file_id = k.id
         WHERE f.source_id = ?1 AND f.missing_since_ms IS NULL
           AND NOT EXISTS (SELECT 1 FROM skip_analysis a WHERE a.file_id = f.id)",
        "INSERT OR IGNORE INTO skip_analysis
             (file_id, version, size_bytes, mtime_ms, duration_ms, intro_fp, intro_fp_start_ms,
              outro_fp, outro_fp_start_ms, video_credits_start_ms, video_credits_end_ms,
              error, analyzed_at_ms)
         SELECT f.id, a.version, f.size_bytes, f.mtime_ms, a.duration_ms, a.intro_fp,
                a.intro_fp_start_ms, a.outro_fp, a.outro_fp_start_ms,
                a.video_credits_start_ms, a.video_credits_end_ms, NULL, a.analyzed_at_ms
         FROM files f
         JOIN files k ON k.oshash = f.oshash AND k.size_bytes = f.size_bytes AND k.id <> f.id
         JOIN skip_analysis a ON a.file_id = k.id AND a.error IS NULL
                             AND a.size_bytes = k.size_bytes AND a.mtime_ms IS k.mtime_ms
         WHERE f.source_id = ?1 AND f.missing_since_ms IS NULL",
    ] {
        conn.execute(sql, [source_id])?;
    }
    Ok(known)
}

/// The live match of `file_id` follows the user's own answer about the same
/// file in another place (a source added later must not bring a film the
/// user corrected back as a second one). Only under the same file name.
pub(crate) fn follow_decision(conn: &Connection, file_id: i64) -> Result<bool, Error> {
    let decided: Option<i64> = conn
        .prepare_cached(concat!(
            "SELECT m.id FROM files f
             JOIN files k ON k.oshash = f.oshash AND k.size_bytes = f.size_bytes AND k.id <> f.id
                         AND k.missing_since_ms IS NULL
             JOIN matches m ON m.file_id = k.id AND m.state IN ('user_confirmed', 'user_set')
             WHERE f.id = ?1
               AND ",
            file_name!("k"),
            " = ",
            file_name!("f"),
            " ORDER BY m.updated_at_ms DESC, m.id LIMIT 1"
        ))?
        .query_row([file_id], |r| r.get(0))
        .optional()?;
    let Some(from) = decided else {
        return Ok(false);
    };
    conn.execute(
        "DELETE FROM matches WHERE file_id = ?1 AND state <> 'rejected'",
        [file_id],
    )?;
    conn.execute(
        "INSERT INTO matches (file_id, work_id, scheme_used, confidence, state, decided_by,
                              features_json, explanation_json, model_version,
                              created_at_ms, updated_at_ms)
         SELECT ?1, work_id, scheme_used, confidence, state, decided_by,
                features_json, explanation_json, model_version, created_at_ms, updated_at_ms
         FROM matches WHERE id = ?2",
        params![file_id, from],
    )?;
    let id = conn.last_insert_rowid();
    conn.execute(
        "INSERT INTO match_episodes (match_id, position, episode_id)
         SELECT ?1, position, episode_id FROM match_episodes WHERE match_id = ?2",
        params![id, from],
    )?;
    Ok(true)
}

impl Catalog {
    /// What the file of a movie or an episode is, `<size>:<OSHash>`: equal in
    /// two libraries that have the same file. `None` before it is hashed.
    pub fn content_id(&self, item: &crate::Item) -> Result<Option<String>, Error> {
        if !matches!(item.kind, crate::ItemKind::Movie | crate::ItemKind::Episode) {
            return Ok(None);
        }
        let conn = self.lock();
        let id: Option<Option<String>> = conn
            .prepare_cached(
                "SELECT size_bytes || ':' || oshash FROM files WHERE source_id = ?1 AND path = ?2",
            )?
            .query_row(
                params![item.source_id, format!("/{}", item.rel_path)],
                |r| r.get(0),
            )
            .optional()?;
        Ok(id.flatten())
    }

    /// The other ways to the file `path` of source `source_id` the active
    /// profile may open, best first.
    pub(crate) fn other_ways(
        &self,
        source_id: i64,
        path: &VfsPath,
    ) -> Result<Vec<(i64, VfsPath)>, Error> {
        let found = others(&self.lock(), source_id, path.as_str())?;
        let mut out = Vec::with_capacity(found.len());
        for (s, p) in found {
            if self.may_open(s, p.as_str())? {
                out.push((s, p));
            }
        }
        Ok(out)
    }
}
