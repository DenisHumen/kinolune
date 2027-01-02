// SPDX-License-Identifier: MPL-2.0
//! Versions, favorites, collections and playlists (LIB-010) on the items of
//! the catalog, for the default profile.
//!
//! - **Versions** ([`Catalog::versions`]): the files of one work that each
//!   play the whole movie (or episode) — 4K and 1080p copies, a Director's
//!   Cut — are versions of one item; the library shows one card
//!   ([`Item::version_count`]). Parts of a split file and the files of one
//!   disc are one version, and the same file in two places is one version
//!   with two [ways](Version::ways) (LIB-034, [`crate::ways`]). A movie has a default version
//!   ([`Catalog::set_default_version`]): the item plays it, else its first
//!   file. Progress is kept per item, so it is shared by the versions.
//! - **Favorites** ([`Catalog::set_favorite`]): movies and shows by work,
//!   episodes and tracks by their stable media key; each is shown in the
//!   Favorites row of Home unless unpinned
//!   ([`Catalog::set_favorite_pinned`]).
//! - **Collections** ([`Catalog::collections`]): the user's own and the TMDB
//!   collections the metadata run found (`belongs_to_collection`).
//! - **Video playlists** ([`Catalog::playlists`]): movies and episodes in
//!   order, by media key, so they survive rescans.

use pa_library::lists::{self, Entry, PlaylistKind};
use pa_library::rusqlite::{Connection, OptionalExtension, Row};
use pa_model::MediaKey;

pub use pa_library::lists::CollectionKind;

use crate::items::{self, Item, ItemRef};
use crate::progress::{item_of_key, key_of, profile};
use crate::ways::Way;
use crate::{Catalog, Error, now_ms};

/// One version of a movie or episode: a file (or a disc, or a split file)
/// that plays the whole item.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Version {
    /// `files.id` of the version (the first file of a disc or a split file).
    pub file_id: i64,
    pub source_id: i64,
    /// Path relative to the source root.
    pub rel_path: String,
    /// Absolute local path for `file://` sources.
    pub local_path: Option<String>,
    pub size_bytes: i64,
    pub duration_ms: Option<i64>,
    /// `4K`, `1080p`, `720p`, `SD` from the probed stream, else as written
    /// in the name.
    pub resolution: Option<String>,
    /// HDR format of the probed stream (`Dolby Vision`, `HDR10+`, `HDR10`,
    /// `HLG`; `None` for SDR); before the probe, as written in the name.
    pub hdr: Option<String>,
    /// Edition as written in the name (`Director's Cut`, `Extended`).
    pub edition: Option<String>,
    /// Release source as written (`BluRay`, `WEB-DL`).
    pub source: Option<String>,
    /// The version the item plays.
    pub is_default: bool,
    /// Where this very file is, the best way first: the first one is what
    /// the fields above name, and the player takes the next by itself when
    /// it does not answer (LIB-034).
    pub ways: Vec<Way>,
}

impl Version {
    /// Whether `file_id` is this version, by any of its ways.
    #[must_use]
    pub fn has_file(&self, file_id: i64) -> bool {
        self.ways.iter().any(|w| w.file_id == file_id)
    }

    /// Why the player cannot play this version (LIB-017: a disc image).
    #[must_use]
    pub fn unplayable(&self) -> Option<crate::Unplayable> {
        crate::Unplayable::of_path(&self.rel_path)
    }

    /// Short label: resolution, HDR and edition (`4K · HDR10 · Director's
    /// Cut`), else the release source, else the file name.
    #[must_use]
    pub fn label(&self) -> String {
        let mut parts: Vec<&str> = [&self.resolution, &self.hdr, &self.edition]
            .into_iter()
            .filter_map(|v| v.as_deref())
            .collect();
        if parts.is_empty()
            && let Some(s) = self.source.as_deref()
        {
            parts.push(s);
        }
        if parts.is_empty() {
            return self
                .rel_path
                .rsplit('/')
                .next()
                .unwrap_or(&self.rel_path)
                .to_owned();
        }
        parts.join(" · ")
    }

    /// Height class for ordering: probed height, else from the label.
    fn rank(&self) -> u32 {
        match self.resolution.as_deref() {
            Some("4K") => 4,
            Some("1080p") => 3,
            Some("720p") => 2,
            Some("SD") => 1,
            _ => 0,
        }
    }
}

/// HDR label: the best format the probed stream carries, `None` for SDR;
/// for a file not probed yet, what its name says (BUG-333).
fn hdr(probed: bool, formats: Option<String>, written: Option<String>) -> Option<String> {
    if !probed {
        return written.map(|w| match w.to_ascii_lowercase().as_str() {
            "dv" | "dovi" => "Dolby Vision".to_owned(),
            _ => w,
        });
    }
    let formats: Vec<String> = formats
        .and_then(|j| serde_json::from_str(&j).ok())
        .unwrap_or_default();
    [
        ("dolby_vision", "Dolby Vision"),
        ("hdr10_plus", "HDR10+"),
        ("hdr10", "HDR10"),
        ("hlg", "HLG"),
    ]
    .into_iter()
    .find(|(id, _)| formats.iter().any(|f| f == id))
    .map(|(_, label)| label.to_owned())
}

/// Resolution label from the probed size, else from the name.
fn resolution(width: Option<i64>, height: Option<i64>, written: Option<String>) -> Option<String> {
    let (w, h) = (width.unwrap_or(0), height.unwrap_or(0));
    let probed = if w >= 3200 || h >= 1800 {
        Some("4K")
    } else if w >= 1600 || h >= 900 {
        Some("1080p")
    } else if w >= 1200 || h >= 700 {
        Some("720p")
    } else if w > 0 || h > 0 {
        Some("SD")
    } else {
        None
    };
    if let Some(p) = probed {
        return Some(p.to_owned());
    }
    let written = written?.trim().to_owned();
    Some(match written.to_ascii_lowercase().as_str() {
        "2160p" | "4k" | "uhd" | "4k uhd" => "4K".to_owned(),
        "1080p" | "1080i" => "1080p".to_owned(),
        "720p" => "720p".to_owned(),
        "480p" | "576p" | "sd" => "SD".to_owned(),
        _ if written.is_empty() => return None,
        _ => written,
    })
}

/// Present files of a work's live matches that are not extras, with what
/// the probe and the parser say about them.
const VERSIONS_SQL: &str = concat!(
    "
SELECT f.id, f.source_id, s.uri, f.path, f.size_bytes, ",
    crate::items::play_duration!(),
    ",
       json_extract(f.video_json, '$.width'), json_extract(f.video_json, '$.height'),
       json_extract(pr.hypotheses_json, '$[0].parsed.resolution'),
       json_extract(pr.hypotheses_json, '$[0].parsed.hdr'),
       f.video_json IS NOT NULL, json_extract(f.video_json, '$.hdr'),
       json_extract(pr.hypotheses_json, '$[0].parsed.edition'),
       json_extract(pr.hypotheses_json, '$[0].parsed.source'),
       ",
    crate::ways::version_key!(),
    ", ",
    crate::ways::way_key!(),
    ", ",
    crate::ways::way_rank!(),
    ", s.kind, s.name, {order}
FROM matches m
JOIN files f ON f.id = m.file_id AND f.missing_since_ms IS NULL
JOIN sources s ON s.id = f.source_id
LEFT JOIN parse_results pr ON pr.file_id = f.id
WHERE m.state <> 'rejected'
  AND NOT EXISTS (SELECT 1 FROM file_group_members gm
                  WHERE gm.file_id = f.id AND gm.role IN ('extra', 'sample'))
  AND ",
    pa_library::file_visible!("f"),
    "
  AND ",
    pa_library::work_allowed!("m.work_id")
);

fn text(r: &Row<'_>, i: usize) -> pa_library::rusqlite::Result<Option<String>> {
    Ok(r.get::<_, Option<String>>(i)?
        .map(|s| s.trim().to_owned())
        .filter(|s| !s.is_empty()))
}

/// A file of a version as [`VERSIONS_SQL`] reads it.
struct VersionRow {
    key: String,
    way: String,
    rank: i64,
    /// [`crate::ways::play_order!`].
    order: i64,
    version: Version,
}

/// `None` for the later parts of a split file.
fn version_row(r: &Row<'_>) -> pa_library::rusqlite::Result<Option<VersionRow>> {
    let (Some(key), Some(way)) = (r.get(14)?, r.get(15)?) else {
        return Ok(None);
    };
    let uri: String = r.get(2)?;
    let rel = items::relative(&r.get::<_, String>(3)?);
    let at = Way {
        file_id: r.get(0)?,
        source_id: r.get(1)?,
        source_kind: r.get(17)?,
        source_name: r.get(18)?,
        local_path: items::local_path(&uri, &rel),
        rel_path: rel,
    };
    Ok(Some(VersionRow {
        key,
        way,
        rank: r.get(16)?,
        order: r.get(19)?,
        version: Version {
            file_id: at.file_id,
            source_id: at.source_id,
            local_path: at.local_path.clone(),
            rel_path: at.rel_path.clone(),
            size_bytes: r.get(4)?,
            duration_ms: r.get(5)?,
            resolution: resolution(r.get(6)?, r.get(7)?, text(r, 8)?),
            hdr: hdr(r.get(10)?, r.get(11)?, text(r, 9)?),
            edition: text(r, 12)?,
            source: text(r, 13)?,
            is_default: false,
            ways: vec![at],
        },
    }))
}

/// Versions of a movie (`Movie`) or an episode, best resolution first; the
/// same file in several places is one of them (LIB-034).
pub(crate) fn versions(conn: &Connection, item: ItemRef) -> Result<Vec<Version>, Error> {
    let (filter, order, id) = match item {
        ItemRef::Movie(w) => ("AND m.work_id = ?1", items::movie_play_order!(), w),
        ItemRef::Episode(e) => (
            "AND m.id IN (SELECT me.match_id FROM match_episodes me WHERE me.episode_id = ?1)",
            items::episode_play_order!(),
            e,
        ),
        other => {
            return Err(Error::Invalid(format!(
                "versions of a movie or episode, not {other}"
            )));
        }
    };
    let sql = VERSIONS_SQL.replacen("{order}", order, 1);
    let mut stmt = conn.prepare_cached(&format!("{sql} {filter} ORDER BY f.id"))?;
    let mut rows = Vec::new();
    let mut seen = std::collections::HashSet::new();
    for row in stmt.query_map([id], version_row)? {
        // Later parts of a split file and further files of a disc.
        if let Some(row) = row?
            && seen.insert(row.way.clone())
        {
            rows.push(row);
        }
    }
    // The item plays the lowest row, as the lists choose it in SQL.
    let chosen = rows.iter().min_by_key(|r| r.order).map(|r| r.key.clone());
    // The best way of a version first; it stands for the version.
    rows.sort_by_key(|r| (r.rank, r.version.file_id));
    let mut out: Vec<(String, Version)> = Vec::new();
    for row in rows {
        let Some((_, v)) = out.iter_mut().find(|(k, _)| *k == row.key) else {
            let mut v = row.version;
            v.is_default = Some(&row.key) == chosen.as_ref();
            out.push((row.key, v));
            continue;
        };
        // The same bytes: what is known of one is known of all.
        let other = row.version;
        v.duration_ms = v.duration_ms.or(other.duration_ms);
        v.resolution = v.resolution.take().or(other.resolution);
        v.hdr = v.hdr.take().or(other.hdr);
        v.edition = v.edition.take().or(other.edition);
        v.source = v.source.take().or(other.source);
        v.ways.extend(other.ways);
    }
    let mut out: Vec<Version> = out.into_iter().map(|(_, v)| v).collect();
    let oldest = |v: &Version| v.ways.iter().map(|w| w.file_id).min();
    out.sort_by(|a, b| b.rank().cmp(&a.rank()).then(oldest(a).cmp(&oldest(b))));
    Ok(out)
}

/// A collection as the app lists it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CollectionInfo {
    pub id: i64,
    pub name: String,
    pub kind: CollectionKind,
    /// `tmdb:collection:<id>` for a TMDB collection.
    pub external_ref: Option<String>,
    /// Entries, including those whose files are missing now.
    pub item_count: i64,
}

impl From<lists::Collection> for CollectionInfo {
    fn from(c: lists::Collection) -> Self {
        Self {
            id: c.id,
            name: c.name,
            kind: c.kind,
            external_ref: c.external_ref,
            item_count: c.item_count,
        }
    }
}

/// A video playlist.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PlaylistInfo {
    pub id: i64,
    pub name: String,
    /// Entries, including those whose files are missing now.
    pub item_count: i64,
    pub updated_at_ms: i64,
    /// The music server it mirrors (MUS-012), by source name; such a
    /// playlist is read-only here.
    pub server: Option<String>,
}

impl From<lists::Playlist> for PlaylistInfo {
    fn from(p: lists::Playlist) -> Self {
        Self {
            id: p.id,
            name: p.name,
            item_count: p.item_count,
            updated_at_ms: p.updated_at_ms,
            server: None,
        }
    }
}

/// What lists store for `item`: the work of a movie or show, the media key
/// of an episode or track.
pub(crate) fn entry_of(conn: &Connection, item: ItemRef) -> Result<Option<Entry>, Error> {
    Ok(match item {
        ItemRef::Movie(w) | ItemRef::Show(w) => Some(Entry::Work(w)),
        ItemRef::Episode(_) | ItemRef::Track(_) => {
            key_of(conn, item)?.map(|(k, _)| Entry::Media(k.to_string()))
        }
    })
}

pub(crate) fn require_entry(conn: &Connection, item: ItemRef) -> Result<Entry, Error> {
    entry_of(conn, item)?
        .ok_or_else(|| Error::Invalid(format!("{item} has no stable key yet (not hashed)")))
}

/// The item a media key belongs to.
fn item_of_media(conn: &Connection, key: &str) -> Result<Option<ItemRef>, Error> {
    match key.parse::<MediaKey>() {
        Ok(k) => item_of_key(conn, &k),
        Err(_) => Ok(None),
    }
}

/// The present item of a list entry, `None` if it is gone or its files are
/// missing.
pub(crate) fn item_of_entry(conn: &Connection, entry: &Entry) -> Result<Option<Item>, Error> {
    let id = match entry {
        Entry::Work(w) => {
            let kind: Option<String> = conn
                .prepare_cached("SELECT kind FROM works WHERE id = ?1")?
                .query_row([w], |r| r.get(0))
                .optional()?;
            match kind.as_deref() {
                Some("movie") => ItemRef::Movie(*w),
                Some(_) => ItemRef::Show(*w),
                None => return Ok(None),
            }
        }
        Entry::Media(k) => match item_of_media(conn, k)? {
            Some(id) => id,
            None => return Ok(None),
        },
    };
    items::item(conn, id)
}

/// Present items of `entries`, in order, each once.
pub(crate) fn items_of(conn: &Connection, entries: &[Entry]) -> Result<Vec<Item>, Error> {
    let mut seen = std::collections::HashSet::new();
    let mut out = Vec::new();
    for e in entries {
        if let Some(item) = item_of_entry(conn, e)?
            && seen.insert(item.id)
        {
            out.push(item);
        }
    }
    Ok(out)
}

/// The items a video playlist gets for `item`, each with the key it is
/// added under: a movie or an episode, or every episode of a show in order.
fn playlist_keys(conn: &Connection, item: ItemRef) -> Result<Vec<(ItemRef, String)>, Error> {
    let targets = match item {
        ItemRef::Movie(_) | ItemRef::Episode(_) => vec![item],
        ItemRef::Show(w) => items::episodes(conn, w)?
            .into_iter()
            .map(|e| e.id)
            .collect(),
        ItemRef::Track(_) => {
            return Err(Error::Invalid(format!(
                "{item}: video playlists hold movies and episodes"
            )));
        }
    };
    let mut keys = Vec::new();
    for t in targets {
        if let Some((key, _)) = key_of(conn, t)? {
            keys.push((t, key.to_string()));
        }
    }
    if keys.is_empty() {
        return Err(Error::Invalid(format!(
            "{item} has no stable key yet (not hashed)"
        )));
    }
    Ok(keys)
}

/// The item here a stored entry of a playlist is about, the one shown for
/// it: by its key, else by the other one. Another device may have added it
/// under a key that is not the first one here (SYNC-029).
fn stored_item(conn: &Connection, stored: &lists::PlaylistItem) -> Result<Option<ItemRef>, Error> {
    if let Some(item) = item_of_media(conn, &stored.media_key)? {
        return Ok(Some(item));
    }
    stored
        .also
        .as_deref()
        .map_or(Ok(None), |also| item_of_media(conn, also))
}

/// The entries of playlist `id` with the item here each is about.
fn stored_items(
    conn: &Connection,
    id: i64,
) -> Result<Vec<(lists::PlaylistItem, Option<ItemRef>)>, Error> {
    lists::playlist_items(conn, id)?
        .into_iter()
        .map(|s| {
            let item = stored_item(conn, &s)?;
            Ok((s, item))
        })
        .collect()
}

/// Present items of playlist `id` in order, each once; one this device knows
/// only by its other key, too.
pub(crate) fn present_items(conn: &Connection, id: i64) -> Result<Vec<Item>, Error> {
    let mut seen = std::collections::HashSet::new();
    let mut out = Vec::new();
    for (_, item) in stored_items(conn, id)? {
        if let Some(i) = item
            && seen.insert(i)
            && let Some(item) = items::item(conn, i)?
        {
            out.push(item);
        }
    }
    Ok(out)
}

/// Puts the entries of playlist `id` in the order of `wanted`: others this
/// device shows follow, the ones it does not have keep their places.
pub(crate) fn reorder(conn: &mut Connection, id: i64, wanted: &[ItemRef]) -> Result<(), Error> {
    let mut stored = stored_items(conn, id)?;
    for (_, item) in &mut stored {
        // Known, but its files are gone: not on the screen either.
        if let Some(i) = *item
            && items::item(conn, i)?.is_none()
        {
            *item = None;
        }
    }
    let mut shown: Vec<(usize, i64)> = stored
        .iter()
        .filter_map(|(s, i)| {
            let item = (*i)?;
            let place = wanted.iter().position(|x| *x == item);
            Some((place.unwrap_or(wanted.len()), s.id))
        })
        .collect();
    shown.sort_by_key(|(place, _)| *place);
    let mut shown = shown.into_iter().map(|(_, id)| id);
    let order: Vec<i64> = stored
        .iter()
        .filter_map(|(s, i)| {
            if i.is_some() {
                shown.next()
            } else {
                Some(s.id)
            }
        })
        .collect();
    lists::reorder_playlist(conn, id, &order, now_ms())?;
    Ok(())
}

fn require_playlist(conn: &Connection, id: i64) -> Result<lists::Playlist, Error> {
    match lists::playlist(conn, id)? {
        Some(p) if p.profile_id == profile(conn)? && p.kind == PlaylistKind::Video => Ok(p),
        _ => Err(Error::NotFound(format!("playlist {id}"))),
    }
}

fn require_collection(conn: &Connection, id: i64) -> Result<lists::Collection, Error> {
    let me = profile(conn)?;
    match lists::collection(conn, id)? {
        Some(c) if c.profile_id.is_none_or(|p| p == me) => Ok(c),
        _ => Err(Error::NotFound(format!("collection {id}"))),
    }
}

impl Catalog {
    // -- versions ------------------------------------------------------------

    /// Versions of a movie or episode item, best resolution first; the one
    /// the item plays has `is_default`.
    pub fn versions(&self, item: ItemRef) -> Result<Vec<Version>, Error> {
        let conn = self.lock();
        crate::profiles::require_visible(&conn, item)?;
        versions(&conn, item)
    }

    /// Makes `file_id` (a file of a [`Version`] of the movie) its default
    /// version, or goes back to the first file (`None`).
    pub fn set_default_version(&self, item: ItemRef, file_id: Option<i64>) -> Result<(), Error> {
        let ItemRef::Movie(work) = item else {
            return Err(Error::Invalid(format!(
                "default versions are per movie, not {item}"
            )));
        };
        let conn = self.lock();
        if let Some(f) = file_id
            && !versions(&conn, item)?.iter().any(|v| v.has_file(f))
        {
            return Err(Error::NotFound(format!("version {f} of {item}")));
        }
        lists::set_default_version(&conn, profile(&conn)?, work, file_id, now_ms())?;
        Ok(())
    }

    // -- favorites -----------------------------------------------------------

    /// Favorite items, most recently added first; `pinned_only`: those shown
    /// on Home. Favorites whose files are missing are left out.
    pub fn favorites(&self, pinned_only: bool) -> Result<Vec<Item>, Error> {
        let conn = self.lock();
        let entries: Vec<Entry> = lists::favorites(&conn, profile(&conn)?, pinned_only)?
            .into_iter()
            .map(|f| f.entry)
            .collect();
        items_of(&conn, &entries)
    }

    /// `true` if `item` is a favorite.
    pub fn is_favorite(&self, item: ItemRef) -> Result<bool, Error> {
        let conn = self.lock();
        match entry_of(&conn, item)? {
            Some(e) => Ok(lists::is_favorite(&conn, profile(&conn)?, &e)?),
            None => Ok(false),
        }
    }

    /// Adds `item` to the favorites (`on`) or removes it. Returns whether
    /// anything changed. The change goes to the sync outbox (BUG-656); if
    /// that fails, it goes out with the next one or at sync start.
    pub fn set_favorite(&self, item: ItemRef, on: bool) -> Result<bool, Error> {
        let changed = self.write_favorite(item, on)?;
        if changed && let Err(e) = self.sync_labels() {
            tracing::warn!("favorite sync: {e}");
        }
        Ok(changed)
    }

    /// [`Catalog::set_favorite`] without the sync: for many items at once,
    /// with one [`Catalog::sync_labels`] after them.
    pub(crate) fn write_favorite(&self, item: ItemRef, on: bool) -> Result<bool, Error> {
        let conn = self.lock();
        if on {
            crate::profiles::require_visible(&conn, item)?;
        }
        let entry = require_entry(&conn, item)?;
        Ok(if on {
            lists::add_favorite(&conn, profile(&conn)?, &entry, now_ms())?
        } else {
            lists::remove_favorite(&conn, profile(&conn)?, &entry)?
        })
    }

    /// Shows a favorite in the Favorites row of Home or hides it there;
    /// `false` if `item` is not a favorite.
    pub fn set_favorite_pinned(&self, item: ItemRef, pinned: bool) -> Result<bool, Error> {
        let conn = self.lock();
        let entry = require_entry(&conn, item)?;
        Ok(lists::set_favorite_pinned(
            &conn,
            profile(&conn)?,
            &entry,
            pinned,
        )?)
    }

    // -- collections ---------------------------------------------------------

    /// The user's collections and the TMDB ones, by name.
    /// A restricted profile (LIB-012) sees only collections with an item
    /// it may see: a TMDB collection's name alone tells what is in it.
    pub fn collections(&self) -> Result<Vec<CollectionInfo>, Error> {
        let conn = self.lock();
        let me = profile(&conn)?;
        let restricted = pa_library::profiles::get(&conn, me)?.is_some_and(|p| p.is_restricted());
        let mut out = Vec::new();
        for c in lists::collections(&conn, me)? {
            if c.kind == CollectionKind::Smart {
                continue;
            }
            if restricted && items_of(&conn, &lists::collection_entries(&conn, c.id)?)?.is_empty() {
                continue;
            }
            out.push(c.into());
        }
        Ok(out)
    }

    /// Collections that hold `item` (a movie or show: its work).
    pub fn item_collections(&self, item: ItemRef) -> Result<Vec<CollectionInfo>, Error> {
        let conn = self.lock();
        crate::profiles::require_visible(&conn, item)?;
        let Some(entry) = entry_of(&conn, item)? else {
            return Ok(Vec::new());
        };
        Ok(lists::collections_of(&conn, profile(&conn)?, &entry)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    /// Present items of a collection in order.
    pub fn collection_items(&self, id: i64) -> Result<Vec<Item>, Error> {
        let conn = self.lock();
        require_collection(&conn, id)?;
        let entries = lists::collection_entries(&conn, id)?;
        items_of(&conn, &entries)
    }

    /// Creates an empty collection of the user.
    pub fn create_collection(&self, name: &str) -> Result<CollectionInfo, Error> {
        let conn = self.lock();
        Ok(lists::create_collection(&conn, Some(profile(&conn)?), name, now_ms())?.into())
    }

    pub fn rename_collection(&self, id: i64, name: &str) -> Result<(), Error> {
        let conn = self.lock();
        require_collection(&conn, id)?;
        lists::rename_collection(&conn, id, name, now_ms())?;
        Ok(())
    }

    pub fn delete_collection(&self, id: i64) -> Result<(), Error> {
        let conn = self.lock();
        require_collection(&conn, id)?;
        lists::delete_collection(&conn, id)?;
        Ok(())
    }

    /// Appends `item` to a collection; `false` if it is already there.
    pub fn add_to_collection(&self, id: i64, item: ItemRef) -> Result<bool, Error> {
        let conn = self.lock();
        require_collection(&conn, id)?;
        crate::profiles::require_visible(&conn, item)?;
        let entry = require_entry(&conn, item)?;
        Ok(lists::add_to_collection(&conn, id, &entry, now_ms())?)
    }

    /// Removes `item` from a collection; `false` if it was not there.
    pub fn remove_from_collection(&self, id: i64, item: ItemRef) -> Result<bool, Error> {
        let conn = self.lock();
        require_collection(&conn, id)?;
        let entry = require_entry(&conn, item)?;
        Ok(lists::remove_from_collection(&conn, id, &entry, now_ms())?)
    }

    // -- playlists -----------------------------------------------------------

    /// Tells the other devices about a changed playlist (SYNC-029); if that
    /// fails, it goes out with the next change or at sync start.
    pub(crate) fn playlists_changed(&self) {
        if let Err(e) = self.sync_labels() {
            tracing::warn!("playlist sync: {e}");
        }
    }

    /// Video playlists, most recently changed first; those mirrored from
    /// a Plex server (NET-013) name it in [`PlaylistInfo::server`] and are
    /// read-only.
    pub fn playlists(&self) -> Result<Vec<PlaylistInfo>, Error> {
        let conn = self.lock();
        let servers = crate::server_playlists::servers(&conn)?;
        Ok(
            lists::playlists(&conn, profile(&conn)?, Some(PlaylistKind::Video))?
                .into_iter()
                .map(|p| {
                    let server = servers.get(&p.id).cloned();
                    PlaylistInfo { server, ..p.into() }
                })
                .collect(),
        )
    }

    /// Creates an empty video playlist.
    pub fn create_playlist(&self, name: &str) -> Result<PlaylistInfo, Error> {
        let made = {
            let conn = self.lock();
            lists::create_playlist(&conn, profile(&conn)?, name, PlaylistKind::Video, now_ms())?
        };
        self.playlists_changed();
        Ok(made.into())
    }

    pub fn rename_playlist(&self, id: i64, name: &str) -> Result<(), Error> {
        {
            let conn = self.lock();
            require_playlist(&conn, id)?;
            crate::server_playlists::require_own(&conn, id)?;
            lists::rename_playlist(&conn, id, name, now_ms())?;
        }
        self.playlists_changed();
        Ok(())
    }

    pub fn delete_playlist(&self, id: i64) -> Result<(), Error> {
        {
            let conn = self.lock();
            require_playlist(&conn, id)?;
            crate::server_playlists::require_own(&conn, id)?;
            self.take_playlist(&conn, id)?;
        }
        self.playlists_changed();
        Ok(())
    }

    /// Deletes a playlist and keeps it for [`Catalog::restore_playlist`].
    pub(crate) fn take_playlist(&self, conn: &Connection, id: i64) -> Result<(), Error> {
        /// «Undo» stands for a few seconds: the last ones are enough.
        const KEPT: usize = 8;
        if let Some(gone) = lists::take_playlist(conn, id)? {
            let mut kept = self
                .deleted_playlists
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            if kept.len() == KEPT {
                kept.remove(0);
            }
            kept.push(gone);
        }
        Ok(())
    }

    /// Brings back a playlist of videos or music deleted in this run, whole:
    /// with the items this device does not have, and as the same one for
    /// the other devices. Returns its id, `None` if it is not kept any more.
    pub fn restore_playlist(&self, id: i64) -> Result<Option<i64>, Error> {
        let back = {
            let mut conn = self.lock();
            let me = profile(&conn)?;
            let mut kept = self
                .deleted_playlists
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            let Some(at) = kept
                .iter()
                .rposition(|g| g.playlist.id == id && g.playlist.profile_id == me)
            else {
                return Ok(None);
            };
            let tx = conn.transaction()?;
            let back = lists::put_back_playlist(&tx, &kept[at])?;
            tx.commit()?;
            kept.remove(at);
            back
        };
        self.playlists_changed();
        Ok(Some(back))
    }

    /// Present items of a playlist in order.
    pub fn playlist_items(&self, id: i64) -> Result<Vec<Item>, Error> {
        let conn = self.lock();
        require_playlist(&conn, id)?;
        present_items(&conn, id)
    }

    /// Appends a movie, an episode or (every episode of) a show to a
    /// playlist; items already there are skipped. Returns how many were
    /// added.
    pub fn add_to_playlist(&self, id: i64, item: ItemRef) -> Result<usize, Error> {
        let conn = self.lock();
        require_playlist(&conn, id)?;
        crate::server_playlists::require_own(&conn, id)?;
        crate::profiles::require_visible(&conn, item)?;
        let now = now_ms();
        let mut added = 0;
        let stored = stored_items(&conn, id)?;
        for (target, key) in playlist_keys(&conn, item)? {
            if stored.iter().any(|(_, i)| *i == Some(target)) {
                continue;
            }
            if lists::add_to_playlist(&conn, id, &key, now)? {
                added += 1;
            }
        }
        drop(conn);
        self.playlists_changed();
        Ok(added)
    }

    /// Removes a movie or episode (or every episode of a show) from a
    /// playlist; returns how many entries went.
    pub fn remove_from_playlist(&self, id: i64, item: ItemRef) -> Result<usize, Error> {
        let conn = self.lock();
        require_playlist(&conn, id)?;
        crate::server_playlists::require_own(&conn, id)?;
        let now = now_ms();
        let mut removed = 0;
        let stored = stored_items(&conn, id)?;
        for (target, key) in playlist_keys(&conn, item)? {
            let mut gone = false;
            for (s, _) in stored
                .iter()
                .filter(|(s, i)| i.map_or(s.media_key == key, |i| i == target))
            {
                gone |= lists::remove_from_playlist(&conn, id, &s.media_key, now)?;
            }
            removed += usize::from(gone);
        }
        drop(conn);
        self.playlists_changed();
        Ok(removed)
    }

    /// Puts the items of a playlist in the order of `items`; others keep
    /// their order after them, and the ones this device does not have
    /// their places.
    pub fn reorder_playlist(&self, id: i64, items: &[ItemRef]) -> Result<(), Error> {
        let mut conn = self.lock();
        require_playlist(&conn, id)?;
        crate::server_playlists::require_own(&conn, id)?;
        reorder(&mut conn, id, items)?;
        drop(conn);
        self.playlists_changed();
        Ok(())
    }
}

/// Links a movie to its TMDB collection (or removes a link it lost); run
/// by the metadata write in the same transaction.
pub(crate) fn link_tmdb_collection(
    conn: &Connection,
    work: i64,
    collection: Option<(u64, &str)>,
    now_ms: i64,
) -> Result<(), Error> {
    const PREFIX: &str = "tmdb:collection:";
    match collection {
        Some((id, name)) if !name.trim().is_empty() => {
            let r = format!("{PREFIX}{id}");
            lists::unlink_external_collections(conn, PREFIX, work, Some(&r))?;
            lists::link_external_collection(conn, &r, name, work, now_ms)?;
        }
        Some(_) => {}
        None => lists::unlink_external_collections(conn, PREFIX, work, None)?,
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn v(resolution: Option<&str>, edition: Option<&str>, source: Option<&str>) -> Version {
        Version {
            file_id: 1,
            source_id: 1,
            rel_path: "Movies/Dune.mkv".into(),
            local_path: None,
            size_bytes: 0,
            duration_ms: None,
            resolution: resolution.map(Into::into),
            hdr: None,
            edition: edition.map(Into::into),
            source: source.map(Into::into),
            is_default: false,
            ways: Vec::new(),
        }
    }

    #[test]
    fn labels_name_resolution_edition_or_the_file() {
        assert_eq!(
            v(Some("4K"), Some("Director's Cut"), Some("BluRay")).label(),
            "4K · Director's Cut"
        );
        assert_eq!(v(None, None, Some("WEB-DL")).label(), "WEB-DL");
        assert_eq!(v(None, None, None).label(), "Dune.mkv");
    }

    #[test]
    fn hdr_prefers_the_probe() {
        let formats = |j: &str| hdr(true, Some(j.into()), None);
        assert_eq!(formats(r#"["hdr10"]"#).as_deref(), Some("HDR10"));
        assert_eq!(
            formats(r#"["hdr10","dolby_vision"]"#).as_deref(),
            Some("Dolby Vision")
        );
        assert_eq!(formats("[]"), None);
        // The name does not outvote the video.
        assert_eq!(hdr(true, None, Some("HDR10".into())), None);
        assert_eq!(
            hdr(false, None, Some("HDR10".into())).as_deref(),
            Some("HDR10")
        );
        assert_eq!(
            hdr(false, None, Some("DV".into())).as_deref(),
            Some("Dolby Vision")
        );
    }

    #[test]
    fn resolution_prefers_the_probe() {
        assert_eq!(
            resolution(Some(3840), Some(1600), None).as_deref(),
            Some("4K")
        );
        assert_eq!(
            resolution(Some(1920), Some(800), None).as_deref(),
            Some("1080p")
        );
        assert_eq!(
            resolution(Some(1280), Some(720), Some("2160p".into())).as_deref(),
            Some("720p")
        );
        assert_eq!(
            resolution(None, None, Some("2160p".into())).as_deref(),
            Some("4K")
        );
        assert_eq!(
            resolution(None, None, Some("1080p".into())).as_deref(),
            Some("1080p")
        );
        assert_eq!(resolution(None, None, None), None);
    }
}
