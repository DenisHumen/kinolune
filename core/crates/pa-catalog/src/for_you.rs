// SPDX-License-Identifier: MPL-2.0
//! «Для вас сейчас» (DSN-018, docs/design/recommendations.md): the plays of
//! the active profile on this device, and the row made from them.
//!
//! - **Off until the app says so** ([`Catalog::set_recommendations`]), and
//!   off again when the profile changes: the server and the tools open the
//!   same library and must never start a journal.
//! - **Recording** has calls of its own ([`Catalog::watch_begin`],
//!   [`Catalog::watch_report`], [`Catalog::watch_end`]):
//!   [`Catalog::save_progress`] also hears of «mark as watched» and of other
//!   devices. Only movies and episodes of the main library are recorded;
//!   personal media never is, and is forgotten when it becomes personal.
//! - **The row** ([`Catalog::for_you`]) is read through a connection of its
//!   own, so nothing on Home waits for it, and only from what the profile
//!   may see.
//!
//! The journal is a file of its own ([`TasteStore`]), not the library
//! database. Errors and logs name no titles.

use std::collections::{HashMap, HashSet};

use pa_library::progress::{self, ContinueQuery, Thresholds};
use pa_library::rusqlite::{Connection, OpenFlags, OptionalExtension, Row, params};
use pa_library::taste::{
    self, Candidate, Evidence, Facts, Feedback, Now, Play, Reason, Region, Seed, TasteRecommender,
    TasteStore, Verdict, feature, viewings,
};
use pa_model::MediaKind;

use crate::index::{MOVIE_WATCH_SQL, SHOW_WATCH_SQL};
use crate::items::{self, Item, ItemKind, ItemRef};
use crate::progress::{item_of_key, key_of, profile};
use crate::{Catalog, Error};

const DAY_MS: i64 = 24 * 60 * 60 * 1000;
/// The file is written this often while something plays.
const SAVE_EVERY_MS: i64 = 15_000;
/// How long after the last report a player that crashed may still tell
/// where it was.
const RECOVER_MS: i64 = 2 * DAY_MS;
/// Hidden from «Продолжить» stays out of the row for so long.
const HIDDEN_MS: i64 = 30 * DAY_MS;
/// What Home shows in «Продолжить» and «Далее».
const CONTINUE_LIMIT: usize = 50;
/// Fewer cards are no row.
const MIN_CARDS: usize = 4;
/// Enough to speak of a taste: viewings on different days here…
const MIN_VIEWINGS: usize = 5;
const MIN_DAYS: usize = 3;
/// …or titles watched before.
const MIN_WATCHED: usize = 10;
/// Actors of a title that count.
const ACTORS: i64 = 5;

/// A moment as the app knows it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Moment {
    /// Unix ms.
    pub at_ms: i64,
    /// Minutes the clock on the wall is ahead of UTC at that time.
    pub utc_offset_min: i32,
    /// Language of the app (`ru`, `uk-UA`): its holidays.
    pub language: String,
}

impl Moment {
    fn now(&self, profile: &str) -> Now {
        let region = Region::from_language(&self.language);
        Now::new(self.at_ms, self.offset(), region, profile)
    }

    fn offset(&self) -> i32 {
        self.utc_offset_min.clamp(-1440, 1440)
    }
}

/// A reason with the name it needs.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Why {
    pub reason: Reason,
    /// The person of [`Reason::Person`], the title of
    /// [`Reason::BecauseOf`].
    pub name: Option<String>,
}

/// A card of the row.
#[derive(Debug, Clone, PartialEq)]
pub struct ForYouItem {
    pub item: Item,
    pub why: Option<Why>,
}

/// The row; without items there is none.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct ForYou {
    /// Holds for at least half of the cards.
    pub why: Option<Why>,
    pub items: Vec<ForYouItem>,
}

/// What the settings say about the journal of the active profile.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct RecommendationsState {
    pub viewings: u32,
    /// Start of the first of them.
    pub since_ms: Option<i64>,
    /// Titles marked «Не интересно».
    pub hidden: u32,
}

/// Recording, in memory. Locked after `conn`, never before.
#[derive(Default)]
pub(crate) struct TasteState {
    /// `sync_id` of the profile the app switched recommendations on for.
    on: Option<String>,
    store: Option<TasteStore>,
    /// What plays now, by id.
    live: HashMap<i64, Live>,
}

impl std::fmt::Debug for TasteState {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        // Never what was watched.
        f.debug_struct("TasteState")
            .field("on", &self.on.is_some())
            .finish_non_exhaustive()
    }
}

struct Live {
    play: Play,
    saved_at_ms: i64,
    dirty: bool,
}

/// The active profile: number and `sync_id`.
fn who(conn: &Connection) -> Result<(i64, String), Error> {
    let id = profile(conn)?;
    let sync_id = conn
        .prepare_cached("SELECT sync_id FROM profiles WHERE id = ?1")?
        .query_row([id], |r| r.get(0))?;
    Ok((id, sync_id))
}

/// A title of the library with what the row has to know.
struct Title {
    work: i64,
    item: ItemRef,
    title: String,
    card: Candidate,
    /// Watched to the end or begun, and when last.
    watched: bool,
    last_ms: Option<i64>,
}

/// Movies and shows the active profile may see (one of them with `only`),
/// with features but without people ([`add_people`]) and without what it
/// watched.
fn titles(conn: &Connection, only: Option<i64>) -> Result<Vec<Title>, Error> {
    // A number, not a parameter: SQLite plans the two cases differently.
    let one = |column: &str| only.map_or(String::new(), |w| format!(" AND {column} = {w}"));
    let mut out: Vec<Title> = Vec::new();
    let mut at: HashMap<i64, usize> = HashMap::new();
    let mut keys: Vec<Keys> = Vec::new();
    // Few files have a role; asking for each of them costs more.
    let mut parts: HashSet<i64> = HashSet::new();
    let mut extras: HashSet<i64> = HashSet::new();
    let mut stmt = conn.prepare_cached(
        "SELECT file_id, role FROM file_group_members
         WHERE role IN ('part', 'extra', 'sample', 'ignore')",
    )?;
    let mut rows = stmt.query([])?;
    while let Some(r) = rows.next()? {
        let role = if r.get_ref(1)?.as_str() == Ok("part") {
            &mut parts
        } else {
            &mut extras
        };
        role.insert(r.get(0)?);
    }
    drop(rows);
    let mut stmt = conn.prepare_cached(&format!(
        "SELECT m.work_id, w.kind, w.title, w.year, w.runtime_ms, f.fingerprint, f.duration_ms, f.id
         FROM matches m
         JOIN files f ON f.id = m.file_id AND f.missing_since_ms IS NULL
         JOIN works w ON w.id = m.work_id
         WHERE m.state <> 'rejected'{one}
           AND {visible} AND {allowed}
         ORDER BY m.work_id, f.id",
        one = one("m.work_id"),
        visible = pa_library::file_visible!("f"),
        allowed = pa_library::work_allowed!("w.id"),
    ))?;
    let mut rows = stmt.query([])?;
    while let Some(r) = rows.next()? {
        let (work, file): (i64, i64) = (r.get(0)?, r.get(7)?);
        if extras.contains(&file) {
            continue;
        }
        if out.last().is_none_or(|t| t.work != work) {
            let kind: String = r.get(1)?;
            let (title, year): (String, Option<i64>) = (r.get(2)?, r.get(3)?);
            at.insert(work, out.len());
            keys.push(Keys {
                file: r.get::<_, Option<String>>(5)?,
                runtime: r.get(4)?,
                ..Keys::default()
            });
            let mut card = Candidate::default();
            card.features.push(feature(
                "kind",
                if kind == "show" { "series" } else { &kind },
            ));
            if let Some(y) = year {
                card.features
                    .push(feature("decade", &(y.div_euclid(10) * 10).to_string()));
            }
            card.work_key = title_key(&kind, &title, year);
            out.push(Title {
                work,
                item: if kind == "movie" {
                    ItemRef::Movie(work)
                } else {
                    ItemRef::Show(work)
                },
                title,
                card,
                watched: false,
                last_ms: None,
            });
        }
        if let (Some(k), Some(ms)) = (keys.last_mut(), r.get::<_, Option<i64>>(6)?) {
            k.length += ms;
            // The parts of a split film are one film together.
            if k.files == 0 || !parts.contains(&file) {
                k.files += 1;
            }
        }
    }
    drop(rows);

    let mut stmt = conn.prepare_cached(&format!(
        "SELECT work_id, provider, ext_kind, ext_id FROM external_ids WHERE 1{}",
        one("work_id")
    ))?;
    let mut rows = stmt.query([])?;
    while let Some(r) = rows.next()? {
        let Some(&i) = at.get(&r.get(0)?) else {
            continue;
        };
        let provider = r.get_ref(1)?.as_str().unwrap_or_default();
        let rank = provider_rank(provider);
        if keys[i].id.as_ref().is_none_or(|(old, _)| rank < *old) {
            let key = id_key(provider, &r.get::<_, String>(2)?, &r.get::<_, String>(3)?);
            keys[i].id = Some((rank, key));
        }
    }
    drop(rows);
    for (t, k) in out.iter_mut().zip(&keys) {
        if let Some((_, id)) = &k.id {
            t.card.work_key.clone_from(id);
        } else if let (ItemRef::Movie(_), Some(f)) = (t.item, &k.file) {
            t.card.work_key = format!("file:{f}");
        }
        let length = if k.files > 0 {
            Some(k.length / k.files)
        } else {
            k.runtime
        };
        if let Some(ms) = length.filter(|ms| *ms > 0) {
            let name = match ms / 60_000 {
                0..40 => "short",
                40..=100 => "medium",
                _ => "long",
            };
            t.card.features.push(feature("length", name));
        }
    }

    let mut stmt = conn.prepare_cached(&format!(
        "SELECT work_id, name FROM work_genres WHERE 1{}",
        one("work_id")
    ))?;
    let mut rows = stmt.query([])?;
    // The same few words over and over.
    let mut known: HashMap<String, Vec<String>> = HashMap::new();
    while let Some(r) = rows.next()? {
        let Some(&i) = at.get(&r.get(0)?) else {
            continue;
        };
        let name = r.get_ref(1)?.as_str().unwrap_or_default();
        if !known.contains_key(name) {
            let features = taste::genres::in_english(name)
                .iter()
                .map(|g| feature("genre", g))
                .collect();
            known.insert(name.to_owned(), features);
        }
        for f in &known[name] {
            if !out[i].card.features.contains(f) {
                out[i].card.features.push(f.clone());
            }
        }
    }
    drop(rows);

    let mut stmt = conn.prepare_cached(&format!(
        "SELECT work_id, provider, value, votes FROM work_ratings WHERE 1{}
         ORDER BY work_id, provider = 'tmdb' DESC, provider",
        one("work_id")
    ))?;
    let mut rows = stmt.query([])?;
    while let Some(r) = rows.next()? {
        let Some(&i) = at.get(&r.get(0)?) else {
            continue;
        };
        let card = &mut out[i].card;
        if card.rating.is_none() {
            card.rating = r.get(2)?;
        }
        // Votes of different sites cannot be compared.
        if r.get_ref(1)?.as_str() == Ok("tmdb") {
            card.votes = r.get(3)?;
        }
    }
    drop(rows);

    let mut stmt = conn.prepare_cached(&format!(
        "SELECT work_id, franchise FROM work_franchise WHERE 1{}",
        one("work_id")
    ))?;
    let mut rows = stmt.query([])?;
    while let Some(r) = rows.next()? {
        if let Some(&i) = at.get(&r.get(0)?) {
            out[i].card.franchise = r.get(1)?;
        }
    }
    Ok(out)
}

/// Which people of the library to read.
enum People {
    /// Everybody of these works.
    Of(Vec<i64>),
    /// These people (`person_ref`) in any work. Tens of thousands of works
    /// have half a million credits; only who was watched says anything.
    Named(Vec<String>),
}

/// Adds directors and the first actors to the features of `titles`: those
/// of one provider per title, two would count one person twice.
fn add_people(
    conn: &Connection,
    which: &People,
    titles: &mut [Title],
    at: &HashMap<i64, usize>,
) -> Result<(), Error> {
    let (list, column) = match which {
        People::Of(works) => (serde_json::to_string(works), "work_id"),
        People::Named(people) => (serde_json::to_string(people), "person_ref"),
    };
    let list = list.map_err(|e| Error::Invalid(e.to_string()))?;
    let mut stmt = conn.prepare_cached(&format!(
        "SELECT work_id, provider, role, person_ref FROM work_credits
         WHERE {column} IN (SELECT value FROM json_each(?1)) AND person_ref IS NOT NULL
           AND ((role = 'cast' AND position < {ACTORS}) OR (role = 'crew' AND job = 'Director'))"
    ))?;
    let mut rows = stmt.query([list])?;
    let mut people: HashMap<usize, (String, Vec<String>)> = HashMap::new();
    while let Some(r) = rows.next()? {
        let Some(&i) = at.get(&r.get(0)?) else {
            continue;
        };
        let provider = r.get_ref(1)?.as_str().unwrap_or_default();
        let role = match r.get_ref(2)?.as_str() {
            Ok("cast") => "actor",
            _ => "director",
        };
        let of = people.entry(i).or_default();
        if of.0 != provider {
            if !of.0.is_empty() && provider_rank(&of.0) <= provider_rank(provider) {
                continue;
            }
            *of = (provider.to_owned(), Vec::new());
        }
        let person = r.get_ref(3)?.as_str().unwrap_or_default();
        of.1.push(format!("{role}:{provider}:{person}"));
    }
    for (i, (_, of)) in people {
        let features = &mut titles[i].card.features;
        for f in of {
            if !features.contains(&f) {
                features.push(f);
            }
        }
    }
    Ok(())
}

/// What becomes the key and the length of a title.
#[derive(Default)]
struct Keys {
    /// The best provider id and how good it is.
    id: Option<(usize, String)>,
    file: Option<String>,
    runtime: Option<i64>,
    length: i64,
    files: i64,
}

/// TMDB first: every provider run asks it, so its ids stay.
fn provider_rank(provider: &str) -> usize {
    const ORDER: [&str; 6] = ["tmdb", "anidb", "anilist", "mal", "shikimori", "tvdb"];
    ORDER
        .iter()
        .position(|p| *p == provider)
        .unwrap_or(ORDER.len())
}

fn id_key(provider: &str, kind: &str, id: &str) -> String {
    format!("{provider}:{kind}:{id}")
}

/// The key of a show no provider knows.
fn title_key(kind: &str, title: &str, year: Option<i64>) -> String {
    format!("title:{kind}:{}:{title}", year.unwrap_or(0))
}

/// The work a key of the journal means now: a title recognised since then
/// is still found by its file.
fn work_of(conn: &Connection, work_key: &str, media_key: &str) -> Result<Option<i64>, Error> {
    let first = |r: &Row<'_>| r.get::<_, i64>(0);
    let of_file = |fingerprint: &str| {
        conn.prepare_cached(
            "SELECT m.work_id FROM files f JOIN matches m ON m.file_id = f.id
             WHERE f.fingerprint = ?1 AND m.state <> 'rejected'
             ORDER BY f.missing_since_ms IS NOT NULL, f.id LIMIT 1",
        )?
        .query_row([fingerprint], first)
        .optional()
    };
    let mut parts = work_key.splitn(3, ':');
    let found = match (parts.next(), parts.next(), parts.next()) {
        (Some("file"), Some(fingerprint), _) => of_file(fingerprint)?,
        (Some("title"), Some(kind), Some(rest)) => {
            let (year, title) = rest.split_once(':').unwrap_or_default();
            conn.prepare_cached(
                "SELECT id FROM works WHERE title = ?1 AND kind = ?2 AND ifnull(year, 0) = ?3
                 ORDER BY id LIMIT 1",
            )?
            .query_row(params![title, kind, year.parse().unwrap_or(0_i64)], first)
            .optional()?
        }
        (Some(provider), Some(kind), Some(id)) => conn
            .prepare_cached(
                "SELECT work_id FROM external_ids
                 WHERE provider = ?1 AND ext_kind = ?2 AND ext_id = ?3",
            )?
            .query_row([provider, kind, id], first)
            .optional()?,
        _ => None,
    };
    match (found, media_key.strip_prefix("file:")) {
        (None, Some(fingerprint)) => Ok(of_file(fingerprint)?),
        _ => Ok(found),
    }
}

/// Works the profile sees in «Продолжить» and «Далее», or hid from there
/// lately.
fn busy(conn: &Connection, profile_id: i64, now_ms: i64) -> Result<HashSet<i64>, Error> {
    let query = ContinueQuery {
        kinds: vec![MediaKind::Movie, MediaKind::Episode, MediaKind::Video],
        up_next: true,
        limit: CONTINUE_LIMIT,
    };
    let work = |key: &pa_model::MediaKey| -> Result<Option<i64>, Error> {
        Ok(match item_of_key(conn, key)? {
            Some(ItemRef::Movie(w) | ItemRef::Show(w)) => Some(w),
            Some(ItemRef::Episode(e)) => conn
                .prepare_cached("SELECT work_id FROM episodes WHERE id = ?1")?
                .query_row([e], |r| r.get(0))
                .optional()?,
            _ => None,
        })
    };
    let mut out = HashSet::new();
    for e in progress::continue_watching(conn, &Thresholds::default(), profile_id, &query)? {
        match &e.episode {
            Some(ep) => out.extend([ep.work_id]),
            None => out.extend(work(&e.item.media_key)?),
        }
    }
    let hidden: Vec<String> = conn
        .prepare_cached(
            "SELECT media_key FROM progress WHERE profile_id = ?1 AND hidden_at_ms > ?2",
        )?
        .query_map(params![profile_id, now_ms - HIDDEN_MS], |r| r.get(0))?
        .collect::<Result<_, _>>()?;
    for key in hidden {
        if let Ok(key) = key.parse() {
            out.extend(work(&key)?);
        }
    }
    Ok(out)
}

/// What the profile watched, on any device, into `titles`; the works it
/// has begun.
fn note_watched(
    conn: &Connection,
    profile_id: i64,
    titles: &mut [Title],
    at: &HashMap<i64, usize>,
) -> Result<HashSet<i64>, Error> {
    let mut begun = HashSet::new();
    for (sql, movies) in [(MOVIE_WATCH_SQL, true), (SHOW_WATCH_SQL, false)] {
        let mut stmt = conn.prepare_cached(sql)?;
        let mut rows = stmt.query([profile_id])?;
        while let Some(r) = rows.next()? {
            let work: i64 = r.get(0)?;
            let Some(t) = at.get(&work).map(|i| &mut titles[*i]) else {
                continue;
            };
            if matches!(t.item, ItemRef::Movie(_)) != movies {
                continue;
            }
            match r.get::<_, i64>(1)? {
                2 => t.watched = true,
                1 => {
                    begun.insert(work);
                }
                _ => {}
            }
            t.last_ms = r.get(2)?;
        }
    }
    Ok(begun)
}

/// `reason` with the name to say, or nothing if there is no name.
fn named(
    conn: &Connection,
    reason: Reason,
    card: Option<&Title>,
    title_of: &dyn Fn(&str) -> Option<String>,
) -> Result<Option<Why>, Error> {
    let name = match &reason {
        Reason::Person { role, person, .. } => {
            let Some((provider, id)) = person.split_once(':') else {
                return Ok(None);
            };
            let name: Option<String> = conn
                .prepare_cached(
                    "SELECT name FROM work_credits
                     WHERE work_id = ?1 AND provider = ?2 AND person_ref = ?3
                       AND role = ?4 ORDER BY position LIMIT 1",
                )?
                .query_row(
                    params![
                        card.map(|c| c.work),
                        provider,
                        id,
                        match role {
                            taste::Role::Director => "crew",
                            taste::Role::Actor => "cast",
                        }
                    ],
                    |r| r.get(0),
                )
                .optional()?;
            if name.is_none() {
                return Ok(None);
            }
            name
        }
        Reason::BecauseOf { work_key } => {
            // Not in the library, or not for this profile: not named.
            let Some(title) = title_of(work_key) else {
                return Ok(None);
            };
            Some(title)
        }
        _ => None,
    };
    Ok(Some(Why { reason, name }))
}

/// `true` if `item` has a file that is not personal media.
fn in_main_library(conn: &Connection, item: ItemRef) -> Result<bool, Error> {
    let (of, id) = match item {
        ItemRef::Movie(w) | ItemRef::Show(w) => ("m.work_id = ?1", w),
        ItemRef::Episode(e) => (
            "EXISTS (SELECT 1 FROM match_episodes me WHERE me.match_id = m.id
                       AND me.episode_id = ?1)",
            e,
        ),
        ItemRef::Track(_) => return Ok(false),
    };
    Ok(conn.query_row(
        &format!(
            "SELECT EXISTS (SELECT 1 FROM matches m JOIN files f ON f.id = m.file_id
                             WHERE {of} AND m.state <> 'rejected' AND NOT {})",
            pa_library::file_personal!("f")
        ),
        [id],
        |r| r.get(0),
    )?)
}

/// [`in_main_library`] for a pair of keys of the journal.
fn keys_in_main_library(conn: &Connection, work: &str, media: &str) -> Result<bool, Error> {
    if let Ok(key) = media.parse()
        && let Some(item) = item_of_key(conn, &key)?
    {
        return in_main_library(conn, item);
    }
    match work_of(conn, work, media)? {
        // An episode that is no longer known, or a mark on the whole title.
        Some(w) => in_main_library(conn, ItemRef::Show(w)),
        None => Ok(false),
    }
}

impl Catalog {
    fn taste(&self) -> std::sync::MutexGuard<'_, TasteState> {
        self.taste.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// Runs `f` on the file, which is created if need be. A damaged file
    /// starts anew, once.
    fn with_store<T>(
        &self,
        conn: &Connection,
        state: &mut TasteState,
        f: impl Fn(&mut TasteStore) -> Result<T, pa_library::Error>,
    ) -> Result<T, Error> {
        let path = TasteStore::path_of(&self.path);
        let open = || -> Result<TasteStore, Error> {
            let mut store = TasteStore::open(&path)?;
            let known: HashSet<String> = conn
                .prepare_cached("SELECT sync_id FROM profiles")?
                .query_map([], |r| r.get(0))?
                .collect::<Result<_, _>>()?;
            store.tidy(&known, crate::now_ms())?;
            Ok(store)
        };
        if state.store.is_none() {
            state.store = Some(open()?);
        }
        let store = state.store.as_mut().expect("opened above");
        match f(store) {
            Err(e) if taste::store::is_damaged(&e) => {
                state.store = None;
                TasteStore::wipe(&path)?;
                Ok(f(state.store.insert(open()?))?)
            }
            other => Ok(other?),
        }
    }

    /// [`with_store`](Self::with_store), but no file is made: `None`
    /// without one.
    fn with_old_store<T>(
        &self,
        conn: &Connection,
        state: &mut TasteState,
        f: impl Fn(&mut TasteStore) -> Result<T, pa_library::Error>,
    ) -> Result<Option<T>, Error> {
        if state.store.is_none() && !TasteStore::path_of(&self.path).exists() {
            return Ok(None);
        }
        self.with_store(conn, state, f).map(Some)
    }

    /// «Учитывать мои просмотры» of the active profile. Until the app says
    /// `true` nothing is written and there is no row; a change of the
    /// profile puts it back to `false`. What is recorded stays.
    pub fn set_recommendations(&self, on: bool) -> Result<(), Error> {
        let conn = self.lock();
        let (_, me) = who(&conn)?;
        let mut state = self.taste();
        if !on || state.on.as_ref() != Some(&me) {
            state.live.clear();
        }
        state.on = on.then_some(me);
        Ok(())
    }

    /// Another profile is active, or this one is gone.
    pub(crate) fn taste_off(&self) {
        let mut state = self.taste();
        state.on = None;
        state.live.clear();
    }

    /// Forgets the profiles that are no more.
    pub(crate) fn taste_drop_strangers(&self, conn: &Connection) {
        let mut state = self.taste();
        // Opening tidies.
        state.store = None;
        if let Err(e) = self.with_old_store(conn, &mut state, |_| Ok(())) {
            tracing::warn!(target: "pa_catalog::for_you", code = e.code(), "a deleted profile is still in the taste file");
        }
    }

    /// `item` starts to play at `position_ms`. Returns the number for
    /// [`watch_report`](Self::watch_report), or `None` when it is not
    /// recorded: switched off, not a movie or an episode of the main
    /// library, a file without a key yet. Playing a title takes back its
    /// «Не интересно».
    pub fn watch_begin(
        &self,
        item: ItemRef,
        position_ms: i64,
        moment: &Moment,
    ) -> Result<Option<i64>, Error> {
        let conn = self.lock();
        let (_, me) = who(&conn)?;
        if self.taste().on.as_ref() != Some(&me) {
            return Ok(None);
        }
        let work = match item {
            ItemRef::Movie(w) => w,
            ItemRef::Episode(e) => {
                let work: Option<i64> = conn
                    .query_row("SELECT work_id FROM episodes WHERE id = ?1", [e], |r| {
                        r.get(0)
                    })
                    .optional()?;
                let Some(work) = work else { return Ok(None) };
                work
            }
            ItemRef::Show(_) | ItemRef::Track(_) => return Ok(None),
        };
        // Not visible: personal, or not for this profile.
        let Some(played) = items::item(&conn, item)? else {
            return Ok(None);
        };
        let Some((key, _)) = key_of(&conn, item)? else {
            return Ok(None);
        };
        let title = Self::title_of(&conn, work)?;
        let position_ms = position_ms.max(0);
        let mut play = Play {
            id: 0,
            profile: me.clone(),
            media_key: key.to_string(),
            work_key: title.card.work_key,
            series: matches!(title.item, ItemRef::Show(_)),
            started_at_ms: moment.at_ms,
            utc_offset_min: moment.offset(),
            reported_at_ms: moment.at_ms,
            start_position_ms: position_ms,
            position_ms,
            furthest_ms: position_ms,
            watched_ms: 0,
            duration_ms: played.duration_ms.filter(|d| *d > 0),
            features: title.card.features,
        };
        let mut state = self.taste();
        let (id, feedback) = self.with_store(&conn, &mut state, |s| {
            Ok((s.begin(&play)?, s.feedback(&me)?))
        })?;
        let back = Self::marks_of(&conn, work, &feedback)?;
        if !back.is_empty() {
            self.with_store(&conn, &mut state, |s| s.undislike(&me, Some(&back)))?;
        }
        play.id = id;
        state.live.insert(
            id,
            Live {
                play,
                saved_at_ms: moment.at_ms,
                dirty: false,
            },
        );
        Ok(Some(id))
    }

    /// Keys of the marks among `feedback` that are about `work`.
    fn marks_of(conn: &Connection, work: i64, feedback: &[Feedback]) -> Result<Vec<String>, Error> {
        let mut out = Vec::new();
        for f in feedback {
            if work_of(conn, &f.work_key, "")? == Some(work) {
                out.push(f.work_key.clone());
            }
        }
        Ok(out)
    }

    /// Where play `id` is at `at_ms`. May come as often as the player
    /// likes: the file is written every fifteen seconds and when the
    /// position stops. `false`: it is not recorded (any more).
    pub fn watch_report(
        &self,
        id: i64,
        position_ms: i64,
        duration_ms: i64,
        at_ms: i64,
    ) -> Result<bool, Error> {
        // Without `conn`: a scan or a query must not hold up the player.
        let mut state = self.taste();
        let TasteState { store, live, .. } = &mut *state;
        let (Some(store), Some(l)) = (store.as_ref(), live.get_mut(&id)) else {
            return Ok(false);
        };
        let stopped = l.play.position_ms == position_ms.max(0);
        l.play.report(position_ms, Some(duration_ms), at_ms);
        l.dirty |= !stopped;
        if (at_ms - l.saved_at_ms).abs() < SAVE_EVERY_MS && !(stopped && l.dirty) {
            return Ok(true);
        }
        let there = store.save(&l.play)?;
        l.saved_at_ms = at_ms;
        l.dirty = false;
        if !there {
            live.remove(&id);
        }
        Ok(there)
    }

    /// The player closed play `id`. So little that it was an accident is
    /// forgotten.
    pub fn watch_end(
        &self,
        id: i64,
        position_ms: i64,
        duration_ms: i64,
        at_ms: i64,
    ) -> Result<(), Error> {
        let mut state = self.taste();
        let Some(mut l) = state.live.remove(&id) else {
            return Ok(());
        };
        l.play.report(position_ms, Some(duration_ms), at_ms);
        if let Some(store) = &state.store {
            finish(store, &l.play)?;
        }
        Ok(())
    }

    /// A player outside the app (Media3) tells after a crash of the app how
    /// far `item` came. `false`: nothing of it was being recorded.
    pub fn watch_recover(
        &self,
        item: ItemRef,
        position_ms: i64,
        duration_ms: i64,
        at_ms: i64,
    ) -> Result<bool, Error> {
        let conn = self.lock();
        let (_, me) = who(&conn)?;
        let mut state = self.taste();
        if state.on.as_ref() != Some(&me) {
            return Ok(false);
        }
        let Some((key, _)) = key_of(&conn, item)? else {
            return Ok(false);
        };
        let key = key.to_string();
        let last = self.with_old_store(&conn, &mut state, |s| s.last(&me, &key))?;
        let Some(mut play) = last.flatten() else {
            return Ok(false);
        };
        if at_ms - play.reported_at_ms > RECOVER_MS || state.live.contains_key(&play.id) {
            return Ok(false);
        }
        play.report(position_ms, Some(duration_ms), at_ms);
        self.with_store(&conn, &mut state, |s| finish(s, &play))?;
        Ok(true)
    }

    /// The row for `moment`: up to `limit` titles with reasons. Empty when
    /// switched off, and until there is something to go by. May take a
    /// while in a large library; nothing else waits for it.
    pub fn for_you(&self, moment: &Moment, limit: usize) -> Result<ForYou, Error> {
        let (profile_id, me, old) = {
            let conn = self.lock();
            let (id, me) = who(&conn)?;
            let mut state = self.taste();
            if state.on.as_ref() != Some(&me) || limit == 0 {
                return Ok(ForYou::default());
            }
            let old = self.with_old_store(&conn, &mut state, |s| {
                Ok((
                    s.plays(&me)?,
                    s.feedback(&me)?,
                    s.shown(&me)?,
                    s.cleared_at(&me)?,
                ))
            })?;
            (id, me, old.unwrap_or_default())
        };
        let (mut plays, feedback, shown, cleared_at) = old;
        let start = std::time::Instant::now();
        let now = moment.now(&me);

        // A connection of its own: the queries of Home go on meanwhile.
        let conn = Connection::open_with_flags(
            &self.path,
            OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX,
        )?;
        pa_library::configure(&conn)?;
        pa_library::profiles::activate(&conn, profile_id)?;
        let conn = &conn;

        let mut titles = titles(conn, None)?;
        let at: HashMap<i64, usize> = titles
            .iter()
            .enumerate()
            .map(|(i, t)| (t.work, i))
            .collect();
        let begun = note_watched(conn, profile_id, &mut titles, &at)?;
        let busy = busy(conn, profile_id, now.at_ms)?;

        // The keys and features of today: metadata may have come since.
        let mut works: HashMap<(String, String), Option<usize>> = HashMap::new();
        let mut here = |work: &str, media: &str| -> Result<Option<usize>, Error> {
            let key = (work.to_owned(), media.to_owned());
            if let Some(i) = works.get(&key) {
                return Ok(*i);
            }
            let i = work_of(conn, work, media)?.and_then(|w| at.get(&w).copied());
            works.insert(key, i);
            Ok(i)
        };
        let mut told: HashSet<usize> = (0..titles.len()).filter(|i| titles[*i].watched).collect();
        for p in &plays {
            told.extend(here(&p.work_key, &p.media_key)?);
        }
        for f in &feedback {
            told.extend(here(&f.work_key, "")?);
        }
        let told = told.iter().map(|i| titles[*i].work).collect();
        add_people(conn, &People::Of(told), &mut titles, &at)?;
        let people: HashSet<String> = titles
            .iter()
            .flat_map(|t| &t.card.features)
            .chain(plays.iter().flat_map(|p| &p.features))
            .filter(|f| f.starts_with("director:") || f.starts_with("actor:"))
            .filter_map(|f| Some(f.splitn(3, ':').nth(2)?.to_owned()))
            .collect();
        if !people.is_empty() {
            let named = People::Named(people.into_iter().collect());
            add_people(conn, &named, &mut titles, &at)?;
        }
        for p in &mut plays {
            if let Some(i) = here(&p.work_key, &p.media_key)? {
                p.work_key.clone_from(&titles[i].card.work_key);
                p.features.clone_from(&titles[i].card.features);
            }
        }
        let mut unwanted: HashSet<usize> = HashSet::new();
        let mut disliked = Vec::new();
        for f in feedback {
            let i = here(&f.work_key, "")?;
            unwanted.extend(i);
            if f.similar {
                let features = i.map_or(f.features, |i| titles[i].card.features.clone());
                disliked.push((f.at_ms, features));
            }
        }

        let viewings = viewings(&plays, now.at_ms);
        let days: HashSet<i64> = watched_days(&viewings);
        let recorded: HashSet<&str> = viewings.iter().map(|v| v.work_key.as_str()).collect();
        let before: Vec<&Title> = titles
            .iter()
            .filter(|t| t.watched && t.last_ms > cleared_at)
            .collect();
        let real = viewings.iter().filter(|v| v.verdict != Verdict::Dropped);
        if (real.count() < MIN_VIEWINGS || days.len() < MIN_DAYS) && before.len() < MIN_WATCHED {
            return Ok(ForYou::default());
        }
        let seeds = before
            .iter()
            .filter(|t| !recorded.contains(t.card.work_key.as_str()))
            .map(|t| Seed {
                at_ms: t.last_ms.unwrap_or(0),
                features: t.card.features.clone(),
            })
            .collect();
        let evidence = Evidence {
            viewings,
            seeds,
            disliked,
            shown,
        };

        // The cards move out: tens of thousands of them are not copied.
        let mut library: Vec<Candidate> = titles
            .iter_mut()
            .map(|t| std::mem::take(&mut t.card))
            .collect();
        let read = start.elapsed();
        let taste = TasteRecommender::new(&library, &evidence, &now);
        let mut offered = Vec::new();
        for (i, t) in titles.iter().enumerate() {
            if t.watched || busy.contains(&t.work) || unwanted.contains(&i) {
                continue;
            }
            library[i].started = begun.contains(&t.work);
            offered.push(i);
        }
        let row = taste.choose(&library, &offered, &now, limit);
        tracing::debug!(
            target: "pa_catalog::for_you",
            titles = titles.len(),
            read_ms = read.as_millis(),
            score_ms = (start.elapsed() - read).as_millis(),
            "row"
        );
        if row.len() < MIN_CARDS.min(limit) {
            return Ok(ForYou::default());
        }

        let watched_shows: HashSet<String> = titles
            .iter()
            .zip(&library)
            .filter(|(t, _)| t.watched && matches!(t.item, ItemRef::Show(_)))
            .map(|(_, c)| c.work_key.clone())
            .collect();
        let franchises: HashMap<String, i64> = library
            .iter()
            .filter_map(|c| Some((c.work_key.clone(), c.franchise?)))
            .collect();
        let facts = Facts::new(&evidence.viewings, &watched_shows, &franchises, &now);
        let title_of = |key: &str| {
            let i = library.iter().position(|c| c.work_key == key)?;
            Some(titles[i].title.clone())
        };
        let cards: Vec<&Candidate> = row.iter().map(|p| &library[p.index]).collect();
        let why = match facts.common(&cards, &taste) {
            Some(r) => named(conn, r, None, &title_of)?,
            None => None,
        };
        let mut items: HashMap<ItemRef, Item> = HashMap::new();
        for kind in [ItemKind::Movie, ItemKind::Show] {
            let ids: Vec<i64> = row
                .iter()
                .map(|p| &titles[p.index])
                .filter(|t| matches!(t.item, ItemRef::Movie(_)) == (kind == ItemKind::Movie))
                .map(|t| t.work)
                .collect();
            items.extend(
                items::works_by_ids(conn, kind, &ids)?
                    .into_iter()
                    .map(|i| (i.id, i)),
            );
        }
        let mut out = Vec::with_capacity(row.len());
        for p in &row {
            let title = &titles[p.index];
            let Some(item) = items.remove(&title.item) else {
                continue;
            };
            let why = match facts.why(&library[p.index], &taste) {
                Some(r) => named(conn, r, Some(title), &title_of)?,
                None => None,
            };
            out.push(ForYouItem { item, why });
        }
        Ok(ForYou { why, items: out })
    }

    /// The movie or show `work` with all its features, if the active
    /// profile may see it.
    fn title_of(conn: &Connection, work: i64) -> Result<Title, Error> {
        let mut found = titles(conn, Some(work))?;
        add_people(
            conn,
            &People::Of(vec![work]),
            &mut found,
            &HashMap::from([(work, 0)]),
        )?;
        found
            .pop()
            .ok_or_else(|| Error::NotFound(format!("work {work}")))
    }

    /// [`title_of`](Self::title_of) of a card.
    fn title_of_card(conn: &Connection, item: ItemRef) -> Result<Title, Error> {
        match item {
            ItemRef::Movie(w) | ItemRef::Show(w) => Self::title_of(conn, w),
            _ => Err(Error::Invalid(format!("not a title: {item}"))),
        }
    }

    /// These cards were on the screen at `moment`: a title shown for days
    /// and never picked steps back.
    pub fn for_you_shown(&self, items: &[ItemRef], moment: &Moment) -> Result<(), Error> {
        let conn = self.lock();
        let (_, me) = who(&conn)?;
        if self.taste().on.as_ref() != Some(&me) || items.is_empty() {
            return Ok(());
        }
        let mut keys = Vec::with_capacity(items.len());
        for item in items {
            // Gone meanwhile: nothing to count.
            if let Ok(t) = Self::title_of_card(&conn, *item) {
                keys.push(t.card.work_key);
            }
        }
        let day = moment.now(&me).day;
        self.with_store(&conn, &mut self.taste(), |s| s.note_shown(&me, &keys, day))
    }

    /// «Не интересно» of a movie or a show; with `similar` «Меньше
    /// похожего». `false` when recommendations are off.
    pub fn not_interested(&self, item: ItemRef, similar: bool, at_ms: i64) -> Result<bool, Error> {
        let conn = self.lock();
        let (_, me) = who(&conn)?;
        if self.taste().on.as_ref() != Some(&me) {
            return Ok(false);
        }
        let title = Self::title_of_card(&conn, item)?;
        let mark = Feedback {
            work_key: title.card.work_key,
            similar,
            at_ms,
            features: title.card.features,
        };
        self.with_store(&conn, &mut self.taste(), |s| s.dislike(&me, &mark))?;
        Ok(true)
    }

    /// «Отменить» of [`not_interested`](Self::not_interested): as if it had
    /// never been. `false` if there was no mark.
    pub fn interested_again(&self, item: ItemRef) -> Result<bool, Error> {
        let conn = self.lock();
        let (_, me) = who(&conn)?;
        let work = Self::title_of_card(&conn, item)?.work;
        let mut state = self.taste();
        let Some(feedback) = self.with_old_store(&conn, &mut state, |s| s.feedback(&me))? else {
            return Ok(false);
        };
        let back = Self::marks_of(&conn, work, &feedback)?;
        Ok(self.with_store(&conn, &mut state, |s| s.undislike(&me, Some(&back)))? > 0)
    }

    /// «Вернуть все»: how many titles came back. Needs the parent token
    /// while a supervised profile is active.
    pub fn interested_again_all(&self, parent_token: Option<&str>) -> Result<u32, Error> {
        self.authorize_parent(parent_token)?;
        let conn = self.lock();
        let (_, me) = who(&conn)?;
        let n = self.with_old_store(&conn, &mut self.taste(), |s| s.undislike(&me, None))?;
        Ok(u32::try_from(n.unwrap_or(0)).unwrap_or(u32::MAX))
    }

    /// What is remembered of the active profile, switched on or not.
    pub fn recommendations_state(&self, now_ms: i64) -> Result<RecommendationsState, Error> {
        let conn = self.lock();
        let (_, me) = who(&conn)?;
        let old = self.with_old_store(&conn, &mut self.taste(), |s| {
            Ok((s.plays(&me)?, s.feedback(&me)?.len()))
        })?;
        let Some((plays, hidden)) = old else {
            return Ok(RecommendationsState::default());
        };
        let viewings = viewings(&plays, now_ms);
        let count = |n: usize| u32::try_from(n).unwrap_or(u32::MAX);
        Ok(RecommendationsState {
            viewings: count(viewings.len()),
            since_ms: viewings.first().map(|v| v.started_at_ms),
            hidden: count(hidden),
        })
    }

    /// «Очистить историю подборок» of the active profile: the journal, the
    /// marks and what was shown go for good; «watched» and the positions
    /// stay, but no longer make a taste. Needs the parent token while a
    /// supervised profile is active.
    pub fn clear_recommendations(
        &self,
        at_ms: i64,
        parent_token: Option<&str>,
    ) -> Result<(), Error> {
        self.authorize_parent(parent_token)?;
        let conn = self.lock();
        let (_, me) = who(&conn)?;
        let mut state = self.taste();
        state.live.retain(|_, l| l.play.profile != me);
        self.with_store(&conn, &mut state, |s| s.clear(&me, at_ms))
    }

    /// Runs `f`, which moves files into a personal library, and forgets
    /// what the journal of any profile says about them.
    pub(crate) fn taste_forgets_personal<T>(
        &self,
        conn: &mut Connection,
        f: impl FnOnce(&mut Connection) -> Result<T, Error>,
    ) -> Result<T, Error> {
        let keys = self
            .with_old_store(conn, &mut self.taste(), |s| s.keys())?
            .unwrap_or_default();
        let main = |conn: &Connection| -> Result<HashSet<(String, String)>, Error> {
            let mut out = HashSet::new();
            for (work, media) in &keys {
                if keys_in_main_library(conn, work, media)? {
                    out.insert((work.clone(), media.clone()));
                }
            }
            Ok(out)
        };
        let before = main(conn)?;
        let done = f(conn)?;
        let gone: Vec<_> = before.difference(&main(conn)?).cloned().collect();
        if !gone.is_empty() {
            let mut state = self.taste();
            state.live.retain(|_, l| {
                !gone
                    .iter()
                    .any(|(work, media)| *work == l.play.work_key && *media == l.play.media_key)
            });
            self.with_store(conn, &mut state, |s| s.forget(&gone))?;
        }
        Ok(done)
    }
}

/// The last word about a play.
fn finish(store: &TasteStore, play: &Play) -> Result<(), pa_library::Error> {
    if taste::viewings::is_accident(play.watched_ms, play.duration_ms) {
        store.delete(play.id)
    } else {
        store.save(play).map(|_| ())
    }
}

/// Different days with a real viewing.
fn watched_days(viewings: &[taste::Viewing]) -> HashSet<i64> {
    viewings
        .iter()
        .filter(|v| v.verdict != Verdict::Dropped)
        .map(|v| v.day)
        .collect()
}
