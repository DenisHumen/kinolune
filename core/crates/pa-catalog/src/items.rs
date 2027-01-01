// SPDX-License-Identifier: MPL-2.0
//! Item views: movies, shows, episodes and tracks shaped like the release-0.1
//! `Library` of the app, and the FTS5 search over them.
//!
//! Only items with a file that is present (`missing_since_ms IS NULL`) are
//! listed; a work whose files went missing disappears until they come back.
//!
//! Every item query applies the filters of the active profile (LIB-012,
//! `pa_library::profiles`): files outside its white list and works its
//! rating limit hides are not items for it, and with "hide artwork" items
//! carry no poster, backdrop or still. Lists, search, "Continue watching",
//! favorites and collections all resolve their rows through these queries.

use std::collections::HashSet;
use std::fmt;
use std::str::FromStr;

use pa_library::rusqlite::{Connection, OptionalExtension, Row, ToSql, params, params_from_iter};
use pa_library::search::{MAX_LIMIT, SearchHit, SearchKind, SearchOptions};

use crate::query::sort_key;
use crate::ways::{added_at, track_elsewhere, way_rank};
use crate::{Catalog, Error, uri};

/// Kind of an item.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ItemKind {
    Movie,
    /// A show or an anime series (a group of episodes).
    Show,
    Episode,
    Track,
}

/// Parsed item id: which catalog row an item is.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum ItemRef {
    /// `m<works.id>`.
    Movie(i64),
    /// `s<works.id>`.
    Show(i64),
    /// `e<episodes.id>`.
    Episode(i64),
    /// `t<music_tracks.id>`.
    Track(i64),
}

impl fmt::Display for ItemRef {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Movie(id) => write!(f, "m{id}"),
            Self::Show(id) => write!(f, "s{id}"),
            Self::Episode(id) => write!(f, "e{id}"),
            Self::Track(id) => write!(f, "t{id}"),
        }
    }
}

impl FromStr for ItemRef {
    type Err = Error;

    fn from_str(s: &str) -> Result<Self, Error> {
        let bad = || Error::Invalid(format!("item id {s:?}"));
        let (prefix, rest) = s.split_at_checked(1).ok_or_else(bad)?;
        let id: i64 = rest.parse().map_err(|_| bad())?;
        Ok(match prefix {
            "m" => Self::Movie(id),
            "s" => Self::Show(id),
            "e" => Self::Episode(id),
            "t" => Self::Track(id),
            _ => return Err(bad()),
        })
    }
}

/// One entry of the library, as the app shows it.
#[derive(Debug, Clone, PartialEq)]
pub struct Item {
    pub id: ItemRef,
    pub kind: ItemKind,
    pub title: String,
    pub original_title: Option<String>,
    pub year: Option<i64>,
    pub overview: Option<String>,
    /// Episodes: the show item.
    pub show_id: Option<ItemRef>,
    pub season: Option<i64>,
    pub episode: Option<i64>,
    /// Tracks.
    pub artist: Option<String>,
    pub album: Option<String>,
    pub track_number: Option<i64>,
    /// Source of the file (shows: of their first episode).
    pub source_id: i64,
    /// File path relative to the source root. Shows: the show folder (the
    /// folder of the first episode, above a `Season N` folder).
    pub rel_path: String,
    /// Absolute local path for `file://` sources, `None` for network ones
    /// (the app resolves their mount).
    pub local_path: Option<String>,
    pub duration_ms: Option<i64>,
    pub match_confidence: Option<f64>,
    pub tmdb_id: Option<i64>,
    pub added_at_ms: Option<i64>,
    /// Poster (episodes: the show's), an https or `file://` URL.
    pub poster_url: Option<String>,
    /// Backdrop (episodes: the episode still).
    pub backdrop_url: Option<String>,
    /// Local poster or cover stored next to the files: LIB-007
    /// `group_assets` art for movies and shows (episodes: the show's), the
    /// folder cover of a music album for tracks. A path relative to the
    /// source root like [`rel_path`](Self::rel_path); the app opens it
    /// directly for local sources and through the stream proxy for network
    /// ones (LIB-019).
    pub local_poster: Option<String>,
    /// Versions of a movie or episode (LIB-010): files of the same work
    /// that each play the whole thing (4K, 1080p, Director's Cut). Parts of
    /// a split file and the files of one disc are one version, and so is the
    /// same file in two places (LIB-034). 1 for shows and tracks.
    pub version_count: u32,
    /// Why the player cannot play the item's file, `None` if it can
    /// (LIB-017: disc images). A client shows [`Unplayable::message`]
    /// instead of opening the player.
    pub unplayable: Option<Unplayable>,
}

/// Why a file the library lists cannot be played (LIB-017).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
#[non_exhaustive]
pub enum Unplayable {
    /// A disc image (`.iso`) the player could not open (LIB-017). No
    /// longer reported since PLAY-017: images open through
    /// [`pa_vfs::iso`] and play like disc folders; kept so stored codes
    /// stay readable.
    DiscImage,
}

impl Unplayable {
    /// What blocks playback of the file at `path` (relative or absolute),
    /// as far as the path tells. Nothing since PLAY-017: disc images play
    /// ([`crate::disc`]); a protected disc is found when it is opened
    /// ([`DiscPlayback::protection`](crate::disc::DiscPlayback::protection)).
    #[must_use]
    pub fn of_path(_path: &str) -> Option<Self> {
        None
    }

    /// Stable code for clients (`disc_image`), to pick a translated text.
    #[must_use]
    pub fn code(self) -> &'static str {
        match self {
            Self::DiscImage => "disc_image",
        }
    }

    /// English text for logs and clients without a translation.
    #[must_use]
    pub fn message(self) -> &'static str {
        match self {
            Self::DiscImage => {
                "Disc images (.iso) cannot be played. Extract the disc to a folder \
                 (BDMV or VIDEO_TS) or remux the main title to MKV."
            }
        }
    }
}

impl fmt::Display for Unplayable {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.message())
    }
}

/// Best artwork of a kind for a work (`w.id`) or episode (`e.id`).
macro_rules! art {
    ($owner:literal, $id:literal, $kind:literal) => {
        concat!(
            "(SELECT a.url FROM artwork a WHERE a.",
            $owner,
            " = ",
            $id,
            " AND a.kind = '",
            $kind,
            "' ORDER BY a.priority, a.id LIMIT 1)"
        )
    };
}

/// Duration of what the file `f` plays (BUG-021): a movie split over
/// several files (`part1`/`part2`, `cd1`/`cd2`, the VOBs of a DVD title
/// set, the clips of a Blu-ray playlist) plays all its parts as one
/// timeline (LIB-020, [`crate::play`]), so its runtime is the sum of the
/// present parts of the same group `play_parts` picks; any other file keeps
/// its own probed duration. Versions (LIB-010) are separate files, not
/// parts, and are never added up.
macro_rules! play_duration {
    () => {
        "ifnull((SELECT sum(pd.duration_ms) FROM file_group_members pg
          JOIN files pd ON pd.id = pg.file_id AND pd.missing_since_ms IS NULL
         WHERE pg.role = 'part'
           AND pg.group_id = (SELECT pm.group_id FROM file_group_members pm
                               WHERE pm.file_id = f.id AND pm.role = 'part'
                               ORDER BY pm.group_id LIMIT 1)), f.duration_ms)"
    };
}
pub(crate) use play_duration;

/// Files a duration the player reports may fill until probing (LIB-006):
/// not a part of a split movie (BUG-021). The player reports the whole
/// timeline of all parts, so writing it into one part would be added up
/// again by [`play_duration!`]; a part keeps waiting for its own probe.
macro_rules! not_a_part {
    () => {
        "NOT EXISTS (SELECT 1 FROM file_group_members np
                      WHERE np.file_id = files.id AND np.role = 'part')"
    };
}
pub(crate) use not_a_part;

/// Local poster of the movie file `f` (LIB-007 `group_assets`): art named
/// after the file (`<movie>-poster.jpg`, `<movie>.jpg`) first, then generic
/// names (`poster.jpg`, `folder.jpg`) of a single-movie folder or a disc.
macro_rules! movie_local_poster {
    () => {
        "(SELECT ga.path FROM file_group_members gm
   JOIN file_groups g ON g.id = gm.group_id
   JOIN group_assets ga ON ga.group_id = gm.group_id
  WHERE gm.file_id = f.id AND ga.role = 'art' AND ga.art_kind = 'poster'
    AND ga.season_number IS NULL
    AND (ga.target_path = f.path
         OR (ga.target_path IS NULL AND g.kind IN ('movie_folder', 'disc')))
  ORDER BY ga.target_path IS NULL, length(ga.path), ga.path LIMIT 1)"
    };
}

/// Local poster of a show folder: a generic poster (not season art) of the
/// group rooted at the folder. The folder of a show with `Season N`
/// subfolders is a group of its own, without videos (LIB-007).
const SHOW_LOCAL_POSTER_SQL: &str = "
SELECT ga.path FROM file_groups g
JOIN group_assets ga ON ga.group_id = g.id
WHERE g.source_id = ?1 AND g.root_path = ?2 AND ga.role = 'art' AND ga.art_kind = 'poster'
  AND ga.season_number IS NULL AND ga.target_path IS NULL
ORDER BY length(ga.path), ga.path LIMIT 1";

/// Fills [`Item::local_poster`] of shows and episodes from their show folder.
fn fill_show_posters(conn: &Connection, items: &mut [Item]) -> Result<(), Error> {
    let mut stmt = None;
    for item in items {
        let folder = match item.kind {
            ItemKind::Show => item.rel_path.clone(),
            ItemKind::Episode => show_folder(&item.rel_path),
            _ => continue,
        };
        if folder.is_empty() || item.local_poster.is_some() {
            continue;
        }
        let stmt = match &mut stmt {
            Some(s) => s,
            None => stmt.insert(conn.prepare_cached(SHOW_LOCAL_POSTER_SQL)?),
        };
        let path: Option<String> = stmt
            .query_row(params![item.source_id, format!("/{folder}")], |r| r.get(0))
            .optional()?;
        item.local_poster = local_rel(path);
    }
    Ok(())
}

fn is_season_folder(name: &str) -> bool {
    let n = name.to_lowercase();
    n.starts_with("season")
        || n.starts_with("сезон")
        || n == "specials"
        || (n.len() <= 4
            && n.starts_with('s')
            && n.len() > 1
            && n[1..].chars().all(|c| c.is_ascii_digit()))
        || n.ends_with(" сезон")
}

/// Folder of a show from the path of one of its episodes.
fn show_folder(rel: &str) -> String {
    let mut parts: Vec<&str> = rel.split('/').collect();
    parts.pop();
    if parts.last().is_some_and(|p| is_season_folder(p)) {
        parts.pop();
    }
    parts.join("/")
}

/// Absolute local path of `rel` in a source with `uri`.
pub(crate) fn local_path(uri: &str, rel: &str) -> Option<String> {
    let root = uri::file_uri_to_path(uri)?;
    // BUG-022: one name at a time, so Windows gets backslashes throughout.
    Some(
        pa_vfs::host::join_relative(&root, rel)
            .to_string_lossy()
            .into_owned(),
    )
}

/// `files.path` is a `VfsPath` (`/Movies/x.mkv`); items carry it without the
/// leading slash, relative to the root.
pub(crate) fn relative(path: &str) -> String {
    path.trim_start_matches('/').to_owned()
}

/// A description with plain line breaks (BUG-321). TMDB texts carry
/// `\r\n`, a lone `\r` or the Unicode separators, and the app's fonts draw
/// those as an empty box.
fn plain_breaks(text: Option<String>) -> Option<String> {
    const ODD: [char; 5] = ['\r', '\u{b}', '\u{85}', '\u{2028}', '\u{2029}'];
    text.map(|t| {
        if t.contains(ODD) {
            t.replace("\r\n", "\n").replace(ODD, "\n")
        } else {
            t
        }
    })
}

/// [`relative`] for an optional stored path.
fn local_rel(path: Option<String>) -> Option<String> {
    path.map(|p| relative(&p)).filter(|p| !p.is_empty())
}

/// [`play_order!`] of a film: the default version of the active profile
/// first.
macro_rules! movie_play_order {
    () => {
        crate::ways::play_order!(
            "(SELECT vp.file_id FROM version_prefs vp
               WHERE vp.profile_id = (SELECT ap.profile_id FROM temp.active_profile ap)
                 AND vp.work_id = m.work_id)"
        )
    };
}
pub(crate) use movie_play_order;

/// [`play_order!`] of an episode.
macro_rules! episode_play_order {
    () => {
        crate::ways::play_order!("NULL")
    };
}
pub(crate) use episode_play_order;

const MOVIE_SQL: &str = concat!(
    "
SELECT w.id, w.title, w.original_title, w.year, w.overview,
       (SELECT x.ext_id FROM external_ids x
         WHERE x.work_id = w.id AND x.provider = 'tmdb' AND x.ext_kind = 'movie'),
       f.source_id, s.uri, f.path, ",
    play_duration!(),
    ", m.confidence, ",
    added_at!("f"),
    " AS added,
       -- The row of the default version (LIB-010) of the active profile,
       -- else of the first file, by the best way to it (LIB-034): the other
       -- columns come from it.
       min(",
    movie_play_order!(),
    "), ",
    art!("work_id", "w.id", "poster"),
    ", ",
    art!("work_id", "w.id", "backdrop"),
    ", ",
    movie_local_poster!(),
    ", count(DISTINCT ",
    crate::ways::version_key!(),
    ")
FROM works w
JOIN matches m ON m.work_id = w.id AND m.state <> 'rejected'
JOIN files f ON f.id = m.file_id AND f.missing_since_ms IS NULL
JOIN sources s ON s.id = f.source_id
WHERE w.kind = 'movie'
  AND NOT EXISTS (SELECT 1 FROM file_group_members gm
                  WHERE gm.file_id = f.id AND gm.role IN ('extra', 'sample', 'ignore'))
  AND ",
    pa_library::file_visible!("f"),
    "
  AND ",
    pa_library::work_allowed!("w.id")
);

const SHOW_SQL: &str = concat!(
    "
SELECT w.id, w.title, w.original_title, w.year, w.overview,
       (SELECT x.ext_id FROM external_ids x
         WHERE x.work_id = w.id AND x.provider = 'tmdb' AND x.ext_kind = 'tv'),
       f.source_id, s.uri, f.path, NULL, m.confidence,
       (SELECT max(",
    added_at!("f2"),
    ") FROM matches m2 JOIN files f2 ON f2.id = m2.file_id
         WHERE m2.work_id = w.id AND m2.state <> 'rejected' AND f2.missing_since_ms IS NULL) AS added, ",
    art!("work_id", "w.id", "poster"),
    ", ",
    art!("work_id", "w.id", "backdrop"),
    ",
       -- The folder of the show at the best way (LIB-034).
       min(printf('%02d', ",
    way_rank!(),
    ") || f.path)
FROM works w
JOIN matches m ON m.work_id = w.id AND m.state <> 'rejected'
JOIN files f ON f.id = m.file_id AND f.missing_since_ms IS NULL
JOIN sources s ON s.id = f.source_id
WHERE w.kind IN ('show', 'anime')
  AND NOT EXISTS (SELECT 1 FROM file_group_members gm
                  WHERE gm.file_id = f.id AND gm.role IN ('extra', 'sample', 'ignore'))
  AND ",
    pa_library::file_visible!("f"),
    "
  AND ",
    pa_library::work_allowed!("w.id")
);

const EPISODE_SQL: &str = concat!(
    "
SELECT e.id, e.title, e.work_id, e.season_number, ifnull(e.episode_number, e.absolute_number),
       f.source_id, s.uri, f.path, ",
    play_duration!(),
    ", m.confidence, ",
    added_at!("f"),
    " AS added, min(",
    episode_play_order!(),
    "),
       e.overview, ",
    art!("work_id", "e.work_id", "poster"),
    ", ",
    art!("episode_id", "e.id", "still"),
    ", count(DISTINCT ",
    crate::ways::version_key!(),
    ")
FROM episodes e
JOIN match_episodes me ON me.episode_id = e.id
JOIN matches m ON m.id = me.match_id AND m.state <> 'rejected'
JOIN files f ON f.id = m.file_id AND f.missing_since_ms IS NULL
JOIN sources s ON s.id = f.source_id
WHERE ",
    pa_library::file_visible!("f"),
    "
  AND ",
    pa_library::work_allowed!("e.work_id")
);

/// The name under a song of the picture inside it (BUG-766):
/// `Album/01.flac/!cover`. [`crate::SourceOpener`] opens it like a file that
/// lies there, so a cover in a song goes the way of `cover.jpg`.
macro_rules! embedded_cover {
    () => {
        "!cover"
    };
}

const EMBEDDED_COVER: &str = embedded_cover!();

/// The song whose picture `rel` names, if it names one.
#[must_use]
pub fn embedded_cover_of(rel: &str) -> Option<&str> {
    rel.strip_suffix(EMBEDDED_COVER)?.strip_suffix('/')
}

const TRACK_SQL: &str = concat!(
    "
SELECT t.id, t.title, t.track_number, t.duration_ms, t.year, a.title,
       (SELECT ar.name FROM music_track_artists ta JOIN music_artists ar ON ar.id = ta.artist_id
         WHERE ta.track_id = t.id AND ta.role = 'artist' ORDER BY ta.position LIMIT 1) AS artist,
       f.source_id, s.uri, f.path, ",
    added_at!("f"),
    " AS added,
       CASE WHEN a.art_source_id = f.source_id THEN
         CASE a.art_kind WHEN 'folder' THEN a.art_path
                         WHEN 'embedded' THEN a.art_path || '/",
    embedded_cover!(),
    "' END END
FROM music_tracks t
JOIN files f ON f.id = t.file_id AND f.missing_since_ms IS NULL
JOIN sources s ON s.id = f.source_id
LEFT JOIN music_albums a ON a.id = t.album_id
WHERE ",
    pa_library::file_visible!("f")
);

/// Leaves out the tracks a list has by a better way already (LIB-034).
const TRACK_ONCE: &str = concat!("AND NOT ", track_elsewhere!());

/// Versions counted by SQL; at least 1 (an item has a file).
fn version_count(n: i64) -> u32 {
    u32::try_from(n).unwrap_or(u32::MAX).max(1)
}

fn tmdb_id(v: Option<String>) -> Option<i64> {
    v.and_then(|s| s.parse().ok())
}

fn movie_row(r: &Row<'_>) -> pa_library::rusqlite::Result<Item> {
    let uri: String = r.get(7)?;
    let rel = relative(&r.get::<_, String>(8)?);
    Ok(Item {
        id: ItemRef::Movie(r.get(0)?),
        kind: ItemKind::Movie,
        title: r.get(1)?,
        original_title: r.get(2)?,
        year: r.get(3)?,
        overview: plain_breaks(r.get(4)?),
        tmdb_id: tmdb_id(r.get(5)?),
        source_id: r.get(6)?,
        local_path: local_path(&uri, &rel),
        rel_path: rel,
        duration_ms: r.get(9)?,
        match_confidence: r.get(10)?,
        added_at_ms: r.get(11)?,
        poster_url: r.get(13)?,
        backdrop_url: r.get(14)?,
        local_poster: local_rel(r.get(15)?),
        version_count: version_count(r.get(16)?),
        unplayable: Unplayable::of_path(&r.get::<_, String>(8)?),
        show_id: None,
        season: None,
        episode: None,
        artist: None,
        album: None,
        track_number: None,
    })
}

fn show_row(r: &Row<'_>) -> pa_library::rusqlite::Result<Item> {
    let uri: String = r.get(7)?;
    let rel = show_folder(&relative(&r.get::<_, String>(8)?));
    Ok(Item {
        id: ItemRef::Show(r.get(0)?),
        kind: ItemKind::Show,
        title: r.get(1)?,
        original_title: r.get(2)?,
        year: r.get(3)?,
        overview: plain_breaks(r.get(4)?),
        tmdb_id: tmdb_id(r.get(5)?),
        source_id: r.get(6)?,
        local_path: local_path(&uri, &rel),
        rel_path: rel,
        duration_ms: None,
        match_confidence: r.get(10)?,
        added_at_ms: r.get(11)?,
        poster_url: r.get(12)?,
        backdrop_url: r.get(13)?,
        // Filled from the show folder by `fill_show_posters`.
        local_poster: None,
        version_count: 1,
        unplayable: None,
        show_id: None,
        season: None,
        episode: None,
        artist: None,
        album: None,
        track_number: None,
    })
}

fn episode_row(r: &Row<'_>) -> pa_library::rusqlite::Result<Item> {
    let uri: String = r.get(6)?;
    let rel = relative(&r.get::<_, String>(7)?);
    Ok(Item {
        id: ItemRef::Episode(r.get(0)?),
        kind: ItemKind::Episode,
        title: r.get::<_, Option<String>>(1)?.unwrap_or_default(),
        show_id: Some(ItemRef::Show(r.get(2)?)),
        season: r.get(3)?,
        episode: r.get(4)?,
        source_id: r.get(5)?,
        local_path: local_path(&uri, &rel),
        rel_path: rel,
        duration_ms: r.get(8)?,
        match_confidence: r.get(9)?,
        added_at_ms: r.get(10)?,
        overview: plain_breaks(r.get(12)?),
        poster_url: r.get(13)?,
        backdrop_url: r.get(14)?,
        local_poster: None,
        version_count: version_count(r.get(15)?),
        unplayable: Unplayable::of_path(&r.get::<_, String>(7)?),
        original_title: None,
        year: None,
        tmdb_id: None,
        artist: None,
        album: None,
        track_number: None,
    })
}

fn track_row(r: &Row<'_>) -> pa_library::rusqlite::Result<Item> {
    let uri: String = r.get(8)?;
    let rel = relative(&r.get::<_, String>(9)?);
    Ok(Item {
        id: ItemRef::Track(r.get(0)?),
        kind: ItemKind::Track,
        title: r.get(1)?,
        track_number: r.get(2)?,
        duration_ms: r.get(3)?,
        year: r.get(4)?,
        album: r.get(5)?,
        artist: r.get(6)?,
        source_id: r.get(7)?,
        local_path: local_path(&uri, &rel),
        rel_path: rel,
        added_at_ms: r.get(10)?,
        match_confidence: Some(1.0),
        original_title: None,
        overview: None,
        show_id: None,
        season: None,
        episode: None,
        tmdb_id: None,
        poster_url: None,
        backdrop_url: None,
        local_poster: local_rel(r.get(11)?),
        version_count: 1,
        unplayable: None,
    })
}

/// Drops the artwork of an item for a profile that hides it (LIB-012).
pub(crate) fn hide_artwork(item: &mut Item) {
    item.poster_url = None;
    item.backdrop_url = None;
    item.local_poster = None;
}

type RowFn = fn(&Row<'_>) -> pa_library::rusqlite::Result<Item>;

fn query(
    conn: &Connection,
    base: &str,
    filter: &str,
    tail: &str,
    args: &[&dyn ToSql],
    row: RowFn,
) -> Result<Vec<Item>, Error> {
    let sql = format!("{base} {filter} {tail}");
    let mut stmt = conn.prepare_cached(&sql)?;
    let rows = stmt.query_map(params_from_iter(args.iter()), row)?;
    let mut items: Vec<Item> = rows.collect::<Result<_, _>>()?;
    fill_show_posters(conn, &mut items)?;
    if pa_library::profiles::artwork_hidden(conn)? {
        for item in &mut items {
            hide_artwork(item);
        }
    }
    Ok(items)
}

/// Movies (`ItemKind::Movie`) or shows (`ItemKind::Show`) with these work
/// ids, in the order of `ids`; ids without a present file are left out.
pub(crate) fn works_by_ids(
    conn: &Connection,
    kind: ItemKind,
    ids: &[i64],
) -> Result<Vec<Item>, Error> {
    if ids.is_empty() {
        return Ok(Vec::new());
    }
    let json = serde_json::to_string(ids).map_err(|e| Error::Invalid(e.to_string()))?;
    let filter = "AND w.id IN (SELECT value FROM json_each(?1))";
    let found = match kind {
        ItemKind::Movie => query(
            conn,
            MOVIE_SQL,
            filter,
            "GROUP BY w.id",
            &[&json],
            movie_row,
        )?,
        ItemKind::Show => query(conn, SHOW_SQL, filter, "GROUP BY w.id", &[&json], show_row)?,
        other => return Err(Error::Invalid(format!("not a work kind: {other:?}"))),
    };
    let mut by_id: std::collections::HashMap<ItemRef, Item> =
        found.into_iter().map(|i| (i.id, i)).collect();
    Ok(ids
        .iter()
        .filter_map(|id| {
            by_id.remove(&match kind {
                ItemKind::Movie => ItemRef::Movie(*id),
                _ => ItemRef::Show(*id),
            })
        })
        .collect())
}

pub(crate) fn movies(conn: &Connection) -> Result<Vec<Item>, Error> {
    query(
        conn,
        MOVIE_SQL,
        "",
        "GROUP BY w.id ORDER BY w.title COLLATE NOCASE, w.year, w.id",
        &[],
        movie_row,
    )
}

pub(crate) fn shows(conn: &Connection) -> Result<Vec<Item>, Error> {
    query(
        conn,
        SHOW_SQL,
        "",
        "GROUP BY w.id ORDER BY w.title COLLATE NOCASE, w.id",
        &[],
        show_row,
    )
}

pub(crate) fn episodes(conn: &Connection, work_id: i64) -> Result<Vec<Item>, Error> {
    query(
        conn,
        EPISODE_SQL,
        "AND e.work_id = ?1",
        "GROUP BY e.id ORDER BY ifnull(e.season_number, 1), \
         ifnull(e.episode_number, e.absolute_number), e.air_date, f.path, e.id",
        &[&work_id],
        episode_row,
    )
}

pub(crate) fn tracks(conn: &Connection) -> Result<Vec<Item>, Error> {
    let mut tracks = query(
        conn,
        TRACK_SQL,
        TRACK_ONCE,
        "ORDER BY artist COLLATE NOCASE, a.title COLLATE NOCASE, t.disc_number, \
         t.track_number, t.title COLLATE NOCASE, t.id",
        &[],
        track_row,
    )?;
    // SQLite knows the case and the order of Latin letters alone (BUG-622).
    let key = |name: &Option<String>| name.as_deref().map(sort_key);
    tracks.sort_by_cached_key(|t| (key(&t.artist), key(&t.album)));
    Ok(tracks)
}

pub(crate) fn item(conn: &Connection, id: ItemRef) -> Result<Option<Item>, Error> {
    let found = match id {
        ItemRef::Movie(w) => query(
            conn,
            MOVIE_SQL,
            "AND w.id = ?1",
            "GROUP BY w.id",
            &[&w],
            movie_row,
        )?,
        ItemRef::Show(w) => query(
            conn,
            SHOW_SQL,
            "AND w.id = ?1",
            "GROUP BY w.id",
            &[&w],
            show_row,
        )?,
        ItemRef::Episode(e) => query(
            conn,
            EPISODE_SQL,
            "AND e.id = ?1",
            "GROUP BY e.id",
            &[&e],
            episode_row,
        )?,
        ItemRef::Track(t) => query(conn, TRACK_SQL, "AND t.id = ?1", "", &[&t], track_row)?,
    };
    Ok(found.into_iter().next())
}

impl Catalog {
    /// Movies with a present file, by title.
    pub fn movies(&self) -> Result<Vec<Item>, Error> {
        movies(&self.lock())
    }

    /// Shows and anime series with a present episode file, by title.
    pub fn shows(&self) -> Result<Vec<Item>, Error> {
        shows(&self.lock())
    }

    /// Episodes of a show item (`s<work>`), in season and episode order.
    pub fn episodes(&self, show: ItemRef) -> Result<Vec<Item>, Error> {
        match show {
            ItemRef::Show(w) => episodes(&self.lock(), w),
            other => Err(Error::Invalid(format!("not a show: {other}"))),
        }
    }

    /// Music tracks by artist, album, disc and track number.
    pub fn tracks(&self) -> Result<Vec<Item>, Error> {
        tracks(&self.lock())
    }

    /// Movies or shows, most recently added first.
    pub fn recently_added(&self, kind: ItemKind, limit: usize) -> Result<Vec<Item>, Error> {
        let conn = self.lock();
        let limit = i64::try_from(limit).unwrap_or(i64::MAX);
        match kind {
            ItemKind::Movie => query(
                &conn,
                MOVIE_SQL,
                "",
                "GROUP BY w.id ORDER BY added DESC, w.title LIMIT ?1",
                &[&limit],
                movie_row,
            ),
            ItemKind::Show => query(
                &conn,
                SHOW_SQL,
                "",
                "GROUP BY w.id ORDER BY added DESC, w.title LIMIT ?1",
                &[&limit],
                show_row,
            ),
            ItemKind::Episode => query(
                &conn,
                EPISODE_SQL,
                "",
                "GROUP BY e.id ORDER BY added DESC, e.id LIMIT ?1",
                &[&limit],
                episode_row,
            ),
            ItemKind::Track => query(
                &conn,
                TRACK_SQL,
                TRACK_ONCE,
                "ORDER BY added DESC, t.id LIMIT ?1",
                &[&limit],
                track_row,
            ),
        }
    }

    /// One item, `None` if it does not exist or has no present file. A track
    /// comes back as the lists show it, by the best way to its file, so its
    /// id may be another one (LIB-034): what kept the old id finds the song.
    pub fn item(&self, id: ItemRef) -> Result<Option<Item>, Error> {
        let conn = self.lock();
        let id = match id {
            ItemRef::Track(t) => ItemRef::Track(crate::ways::listed_track(&conn, t)?),
            other => other,
        };
        item(&conn, id)
    }

    /// FTS5 search (LIB-008) over movies, shows, episodes and tracks, best
    /// first. Artists, albums and collections are not items and are left
    /// out.
    pub fn search(&self, text: &str, limit: usize) -> Result<Vec<Item>, Error> {
        let conn = self.lock();
        let limit = limit.clamp(1, MAX_LIMIT);
        let mut opts = SearchOptions {
            limit,
            kinds: all_search_kinds(),
            ..SearchOptions::default()
        };
        let mut found = Found::default();
        loop {
            let hits = pa_library::search::search(&conn, text, &opts)?;
            found.take(&conn, &hits, limit)?;
            if found.items.len() >= limit || hits.len() < opts.limit || opts.limit == MAX_LIMIT {
                return Ok(found.items);
            }
            // Some hits were one song by two ways, or have no file.
            opts.limit = (opts.limit * 2).min(MAX_LIMIT);
        }
    }

    /// Search results grouped for the Search screen (UI-011): movies, shows
    /// (with anime), episodes and tracks, in this order, each best first and
    /// at most `per_group` long; empty groups are left out. One query ranks
    /// every kind with a cap per kind, so many matching movies do not crowd
    /// out the episodes.
    pub fn search_grouped(&self, text: &str, per_group: usize) -> Result<Vec<SearchGroup>, Error> {
        let per_group = per_group.clamp(1, MAX_LIMIT);
        // Hits whose file is missing are dropped: ask for a few more.
        let per_kind = (per_group + per_group / 2 + 1).min(MAX_LIMIT);
        let mut opts = SearchOptions {
            limit: MAX_LIMIT,
            kinds: all_search_kinds(),
            per_kind: Some(per_kind),
            ..SearchOptions::default()
        };
        let conn = self.lock();
        let mut groups = SEARCH_GROUPS.map(|(kind, kinds)| (kind, kinds, Found::default()));
        loop {
            let cap = opts.per_kind.unwrap_or(MAX_LIMIT);
            let all = pa_library::search::search(&conn, text, &opts)?;
            let mut short = false;
            for (_, kinds, found) in &mut groups {
                let hits: Vec<_> = all
                    .iter()
                    .filter(|h| kinds.contains(&h.kind))
                    .cloned()
                    .collect();
                found.take(&conn, &hits, per_group)?;
                // Songs by two ways took the places of others.
                short |= found.items.len() < per_group
                    && kinds
                        .iter()
                        .any(|k| hits.iter().filter(|h| h.kind == *k).count() >= cap);
            }
            if !short || cap == MAX_LIMIT || all.len() == MAX_LIMIT {
                break;
            }
            opts.per_kind = Some((cap * 2).min(MAX_LIMIT));
        }
        Ok(groups
            .into_iter()
            .filter(|(_, _, found)| !found.items.is_empty())
            .map(|(kind, _, found)| SearchGroup {
                kind,
                items: found.items,
            })
            .collect())
    }
}

/// One group of [`Catalog::search_grouped`].
#[derive(Debug, Clone, PartialEq)]
pub struct SearchGroup {
    pub kind: ItemKind,
    /// Best first.
    pub items: Vec<Item>,
}

/// Groups of [`Catalog::search_grouped`], in display order, and the search
/// kinds behind each.
const SEARCH_GROUPS: [(ItemKind, &[SearchKind]); 4] = [
    (ItemKind::Movie, &[SearchKind::Movie]),
    (ItemKind::Show, &[SearchKind::Show, SearchKind::Anime]),
    (ItemKind::Episode, &[SearchKind::Episode]),
    (ItemKind::Track, &[SearchKind::Track]),
];

/// Search kinds that are items.
fn all_search_kinds() -> Vec<SearchKind> {
    SEARCH_GROUPS
        .iter()
        .flat_map(|(_, kinds)| kinds.iter().copied())
        .collect()
}

/// Items of search hits, each once, best first.
#[derive(Default)]
struct Found {
    items: Vec<Item>,
    /// Hits looked at, by kind and id: the next, longer list has them too.
    seen: HashSet<(SearchKind, i64)>,
    listed: HashSet<ItemRef>,
}

impl Found {
    /// Adds the items of `hits` until there are `limit`.
    fn take(&mut self, conn: &Connection, hits: &[SearchHit], limit: usize) -> Result<(), Error> {
        for hit in hits {
            if self.items.len() >= limit {
                break;
            }
            if self.seen.insert((hit.kind, hit.id))
                && let Some(item) = hit_item(conn, hit)?
                && self.listed.insert(item.id)
            {
                self.items.push(item);
            }
        }
        Ok(())
    }
}

/// The item of a search hit; `None` without a present file.
fn hit_item(conn: &Connection, hit: &SearchHit) -> Result<Option<Item>, Error> {
    let id = match hit.kind {
        SearchKind::Movie => ItemRef::Movie(hit.id),
        SearchKind::Show | SearchKind::Anime => ItemRef::Show(hit.id),
        SearchKind::Episode => ItemRef::Episode(hit.id),
        // The same song by a worse way is another hit of its own (LIB-034).
        SearchKind::Track => ItemRef::Track(crate::ways::listed_track(conn, hit.id)?),
        _ => return Ok(None),
    };
    item(conn, id)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn local_path_joins_names_natively() {
        // BUG-022: the `files.path` names are pushed one by one.
        let got = local_path("file:///srv/My%20Media", "Movies/Dune (2021)/Dune.mkv").unwrap();
        if cfg!(windows) {
            assert_eq!(got, r"\srv\My Media\Movies\Dune (2021)\Dune.mkv");
        } else {
            assert_eq!(got, "/srv/My Media/Movies/Dune (2021)/Dune.mkv");
        }
        assert_eq!(local_path("smb://nas/share", "a.mkv"), None);
    }

    #[cfg(windows)]
    #[test]
    fn local_path_of_a_windows_root() {
        assert_eq!(
            local_path("file:///C:/Users/me/library", "Movies/Charge (2022)/a.mkv").as_deref(),
            Some(r"C:\Users\me\library\Movies\Charge (2022)\a.mkv")
        );
    }

    #[test]
    fn descriptions_get_plain_line_breaks() {
        let plain = |t: &str| plain_breaks(Some(t.into())).unwrap();
        assert_eq!(plain("one\r two\r\nthree"), "one\n two\nthree");
        assert_eq!(plain("a\u{2028}b\u{2029}c\u{85}d\u{b}e"), "a\nb\nc\nd\ne");
        assert_eq!(plain("as\nit is"), "as\nit is");
        assert_eq!(plain_breaks(None), None);
    }

    #[test]
    fn item_ids_round_trip() {
        for id in [
            ItemRef::Movie(1),
            ItemRef::Show(22),
            ItemRef::Episode(333),
            ItemRef::Track(4),
        ] {
            assert_eq!(id.to_string().parse::<ItemRef>().unwrap(), id);
        }
        assert!("x1".parse::<ItemRef>().is_err());
        assert!("m".parse::<ItemRef>().is_err());
        assert!("".parse::<ItemRef>().is_err());
    }

    #[test]
    fn show_folder_skips_season_folders() {
        assert_eq!(
            show_folder("Shows/Dark/Season 1/Dark.S01E01.mkv"),
            "Shows/Dark"
        );
        assert_eq!(show_folder("Dark/S02/x.mkv"), "Dark");
        assert_eq!(show_folder("Dark/x.mkv"), "Dark");
        assert_eq!(show_folder("x.mkv"), "");
    }
}
