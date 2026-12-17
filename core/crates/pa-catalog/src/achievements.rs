// SPDX-License-Identifier: MPL-2.0
//! Achievements of the active profile (SUB-020, ADR-0256): the history the
//! conditions of [`pa_achievements`] look at, what is unlocked, and how it
//! reaches the other devices of the family.
//!
//! - The player's reports past the end become plays
//!   ([`Catalog::save_progress`]); nothing else does.
//! - [`Catalog::check_achievements`] unlocks what is done now. The first look
//!   at a profile is quiet: what it watched for years is unlocked at once,
//!   without a hundred banners.
//! - An unlocked achievement stays, whatever happens to the library or the
//!   definitions. It travels as a setting of the profile, so it takes every
//!   way settings take: the home network, the shared folder, the cloud.
//!
//! Nothing goes to our backend from here.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::sync::Arc;
use std::sync::atomic::Ordering;

use pa_achievements::{Definition, Document, History, Kind, Level, Play, Season, Seen, Work};
use pa_library::rusqlite::{Connection, OptionalExtension, params};
use pa_model::MediaKey;
use pa_sync::ui_settings::ACHIEVEMENT_PREFIX;

use crate::progress::profile;
use crate::{Catalog, Error, ItemRef, now_ms};

/// An achievement as the app shows it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Achievement {
    pub id: String,
    /// In the asked language, or English.
    pub title: String,
    pub text: String,
    pub icon: String,
    pub level: Level,
    /// Say «???» until it is unlocked.
    pub hidden: bool,
    /// Steps of one ladder share it.
    pub ladder: Option<String>,
    /// Never more than `need`.
    pub have: u32,
    pub need: u32,
    pub unlocked_at_ms: Option<i64>,
}

/// The document in use.
#[derive(Debug, Clone, Default)]
pub(crate) struct Definitions(Option<Arc<Document>>);

impl Definitions {
    fn get(&self) -> &Document {
        self.0
            .as_deref()
            .unwrap_or_else(|| pa_achievements::builtin())
    }
}

/// A report this close to the end ends a play. The player says «watched»
/// when the credits begin.
const NEAR_END: f64 = 0.85;
/// Reports go on through the credits: still the same play.
const SAME_PLAY_MS: i64 = 30 * 60_000;

/// Notes that `key` was played to the end, once per play.
pub(crate) fn note_play(
    conn: &Connection,
    profile_id: i64,
    key: &MediaKey,
    position_ms: i64,
    duration_ms: i64,
    now_ms: i64,
    utc_offset_min: i32,
) -> Result<(), Error> {
    if duration_ms <= 0 || (position_ms as f64) < duration_ms as f64 * NEAR_END {
        return Ok(());
    }
    let key = key.to_string();
    let last: Option<i64> = conn.query_row(
        "SELECT max(ended_at_ms) FROM achievement_plays WHERE profile_id = ?1 AND media_key = ?2",
        params![profile_id, key],
        |r| r.get(0),
    )?;
    if last.is_some_and(|at| now_ms - at < SAME_PLAY_MS.max(duration_ms / 2)) {
        return Ok(());
    }
    conn.execute(
        "INSERT INTO achievement_plays (profile_id, media_key, ended_at_ms, utc_offset_min)
         VALUES (?1, ?2, ?3, ?4)",
        params![profile_id, key, now_ms, utc_offset_min],
    )?;
    Ok(())
}

/// Genres come in the language of the descriptions; the conditions name
/// them in English.
fn genre_in_english(name: &str) -> String {
    let name = name.to_lowercase();
    match name.as_str() {
        "ужасы" | "ужас" | "хоррор" | "жахи" | "горор" => "horror",
        "комедия" | "комедія" => "comedy",
        "фантастика"
        | "научная фантастика"
        | "нф и фэнтези"
        | "наукова фантастика"
        | "нф та фентезі"
        | "sci-fi & fantasy" => "science fiction",
        "документальный" | "документальное" | "документальний" => {
            "documentary"
        }
        _ => return name,
    }
    .to_owned()
}

/// A movie or an episode: index of the work, season and number.
type Item = (usize, Option<(u32, u32)>);

/// Where a key of `progress` leads.
#[derive(Default)]
struct Keys {
    /// `tmdb:movie:<id>`, `tmdb:tv:<id>`: index of the work.
    ids: HashMap<String, usize>,
    /// What a file holds.
    files: HashMap<String, Vec<Item>>,
}

impl Keys {
    /// The items of a key. A title whose files are gone still counts: it
    /// becomes a work without anything else known.
    fn resolve(&mut self, key: &str, works: &mut Vec<Work>) -> Vec<Item> {
        let mut known = |id: String, kind: Kind| {
            *self.ids.entry(id.clone()).or_insert_with(|| {
                works.push(Work {
                    kind,
                    ids: vec![id],
                    ..Work::default()
                });
                works.len() - 1
            })
        };
        if let Some(fingerprint) = key.strip_prefix("file:") {
            return self.files.get(fingerprint).cloned().unwrap_or_default();
        }
        if key.starts_with("tmdb:movie:") {
            return vec![(known(key.to_owned(), Kind::Movie), None)];
        }
        if let Some(rest) = key.strip_prefix("tmdb:episode:") {
            let mut parts = rest.split(':');
            if let (Some(show), Some(Ok(season)), Some(Ok(number))) = (
                parts.next(),
                parts.next().map(str::parse),
                parts.next().map(str::parse),
            ) {
                let work = known(format!("tmdb:tv:{show}"), Kind::Show);
                return vec![(work, Some((season, number)))];
            }
        }
        Vec::new()
    }
}

/// What the active profile watched, of what it may see.
fn history(conn: &Connection, profile_id: i64) -> Result<History, Error> {
    let mut works: Vec<Work> = Vec::new();
    let mut at: HashMap<i64, usize> = HashMap::new();
    let mut keys = Keys::default();
    let mut seasons: HashMap<usize, BTreeMap<u32, HashSet<u32>>> = HashMap::new();

    let visible = concat!(
        "m.state <> 'rejected' AND f.missing_since_ms IS NULL AND ",
        pa_library::file_visible!("f"),
        " AND ",
        pa_library::work_allowed!("w.id")
    );
    let mut stmt = conn.prepare_cached(&format!(
        "SELECT w.id, w.kind, w.year, w.runtime_ms, f.fingerprint,
                e.season_number, e.episode_number, e.episode_type = 'regular', f.duration_ms
         FROM matches m
         JOIN files f ON f.id = m.file_id
         JOIN works w ON w.id = m.work_id
         LEFT JOIN match_episodes me ON me.match_id = m.id
         LEFT JOIN episodes e ON e.id = me.episode_id
         WHERE {visible}"
    ))?;
    let mut rows = stmt.query([])?;
    while let Some(r) = rows.next()? {
        let work_id: i64 = r.get(0)?;
        let kind: String = r.get(1)?;
        let minutes = r
            .get::<_, Option<i64>>(3)?
            .or(r.get(8)?)
            .and_then(|ms| u32::try_from(ms / 60_000).ok())
            .filter(|m| *m > 0);
        let year = r.get(2)?;
        let i = *at.entry(work_id).or_insert_with(|| {
            works.push(Work {
                kind: if kind == "movie" {
                    Kind::Movie
                } else {
                    Kind::Show
                },
                year,
                anime: kind == "anime",
                ..Work::default()
            });
            works.len() - 1
        });
        works[i].minutes = works[i].minutes.max(minutes);
        let number = |v: Option<i64>| v.and_then(|n| u32::try_from(n).ok());
        let episode = number(r.get(5)?).zip(number(r.get(6)?));
        if kind != "movie" && episode.is_none() {
            continue;
        }
        if let Some((season, n)) = episode
            && r.get::<_, Option<bool>>(7)? == Some(true)
        {
            seasons
                .entry(i)
                .or_default()
                .entry(season)
                .or_default()
                .insert(n);
        }
        if let Some(fingerprint) = r.get::<_, Option<String>>(4)? {
            let items = keys.files.entry(fingerprint).or_default();
            if !items.contains(&(i, episode)) {
                items.push((i, episode));
            }
        }
    }
    drop(rows);

    let mut stmt =
        conn.prepare_cached("SELECT work_id, provider, ext_kind, ext_id FROM external_ids")?;
    let mut rows = stmt.query([])?;
    while let Some(r) = rows.next()? {
        let Some(&i) = at.get(&r.get(0)?) else {
            continue;
        };
        let provider: String = r.get(1)?;
        let (kind, id): (String, String) = (r.get(2)?, r.get(3)?);
        // Shows only anime bases know are anime, whatever TMDB calls them.
        works[i].anime |= matches!(provider.as_str(), "anilist" | "anidb" | "mal" | "shikimori");
        let id = if kind.is_empty() {
            format!("{provider}:{id}")
        } else {
            format!("{provider}:{kind}:{id}")
        };
        keys.ids.insert(id.clone(), i);
        works[i].ids.push(id);
    }
    drop(rows);

    let mut stmt = conn.prepare_cached("SELECT work_id, name FROM work_genres")?;
    let mut rows = stmt.query([])?;
    while let Some(r) = rows.next()? {
        if let Some(&i) = at.get(&r.get(0)?) {
            let name = genre_in_english(&r.get::<_, String>(1)?);
            if !works[i].genres.contains(&name) {
                works[i].genres.push(name);
            }
        }
    }
    drop(rows);

    // The season new episodes still come to.
    let mut running: HashMap<usize, Option<u32>> = HashMap::new();
    let mut stmt = conn
        .prepare_cached("SELECT work_id, next_season FROM work_airing WHERE status = 'airing'")?;
    let mut rows = stmt.query([])?;
    while let Some(r) = rows.next()? {
        if let Some(&i) = at.get(&r.get(0)?) {
            let next: Option<i64> = r.get(1)?;
            running.insert(i, next.and_then(|n| u32::try_from(n).ok()));
        }
    }
    drop(rows);
    for (i, of) in seasons {
        let last = of.keys().next_back().copied();
        works[i].seasons = of
            .into_iter()
            .map(|(number, episodes)| {
                let mut episodes: Vec<u32> = episodes.into_iter().collect();
                episodes.sort_unstable();
                Season {
                    number,
                    episodes,
                    running: running
                        .get(&i)
                        .is_some_and(|next| next.or(last) == Some(number)),
                }
            })
            .collect();
    }

    let mut seen = HashSet::new();
    let mut stmt = conn
        .prepare_cached("SELECT media_key FROM progress WHERE profile_id = ?1 AND watched = 1")?;
    let mut rows = stmt.query([profile_id])?;
    while let Some(r) = rows.next()? {
        for (work, episode) in keys.resolve(&r.get::<_, String>(0)?, &mut works) {
            seen.insert(Seen { work, episode });
        }
    }
    drop(rows);

    let mut plays = Vec::new();
    let mut stmt = conn.prepare_cached(
        "SELECT media_key, ended_at_ms, utc_offset_min FROM achievement_plays
         WHERE profile_id = ?1 ORDER BY ended_at_ms, id",
    )?;
    let mut rows = stmt.query([profile_id])?;
    while let Some(r) = rows.next()? {
        let local_ms = r.get::<_, i64>(1)? + r.get::<_, i64>(2)? * 60_000;
        for (work, episode) in keys.resolve(&r.get::<_, String>(0)?, &mut works) {
            plays.push(Play {
                work,
                episode,
                local_ms,
            });
        }
    }
    Ok(History {
        works,
        seen: seen.into_iter().collect(),
        plays,
    })
}

/// Unlocked by the active profile here or on another device, with the time.
fn unlocked(conn: &Connection, profile_id: i64) -> Result<HashMap<String, i64>, Error> {
    let mut out: HashMap<String, i64> = conn
        .prepare_cached(
            "SELECT achievement_id, unlocked_at_ms FROM achievement_unlocks WHERE profile_id = ?1",
        )?
        .query_map([profile_id], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<Result<_, _>>()?;
    let mut stmt = conn.prepare_cached(
        "SELECT s.name, s.value FROM ui_setting_sync s JOIN profiles p ON p.sync_id = s.profile
         WHERE p.id = ?1 AND substr(s.name, 1, ?2) = ?3",
    )?;
    let prefix = i64::try_from(ACHIEVEMENT_PREFIX.len()).unwrap_or(0);
    let mut rows = stmt.query(params![profile_id, prefix, ACHIEVEMENT_PREFIX])?;
    while let Some(r) = rows.next()? {
        let name: String = r.get(0)?;
        let at = r
            .get::<_, Option<String>>(1)?
            .and_then(|v| v.parse::<i64>().ok());
        if let (Some(id), Some(at)) = (name.strip_prefix(ACHIEVEMENT_PREFIX), at) {
            // The first time counts, wherever it was.
            out.entry(id.to_owned())
                .and_modify(|old| *old = (*old).min(at))
                .or_insert(at);
        }
    }
    Ok(out)
}

fn text(texts: &pa_achievements::Texts, language: &str) -> String {
    let short = language.split(['-', '_']).next().unwrap_or_default();
    texts
        .get(short)
        .or_else(|| texts.get("en"))
        .cloned()
        .unwrap_or_default()
}

fn view(
    a: &Definition,
    history: &History,
    unlocked: &HashMap<String, i64>,
    language: &str,
) -> Achievement {
    let p = pa_achievements::evaluate(&a.when, history);
    let at = unlocked.get(&a.id).copied();
    Achievement {
        id: a.id.clone(),
        title: text(&a.title, language),
        text: text(&a.text, language),
        icon: a.icon.clone(),
        level: a.level,
        hidden: a.hidden,
        ladder: a.ladder.clone(),
        // Files may be gone since.
        have: if at.is_some() { p.need } else { p.have },
        need: p.need,
        unlocked_at_ms: at,
    }
}

impl Catalog {
    /// Minutes the local time is ahead of UTC: conditions like «at night»
    /// mean the clock on the wall. The app sets it on start and when it
    /// comes back to the front.
    pub fn set_utc_offset(&self, minutes: i32) {
        self.utc_offset_min
            .store(minutes.clamp(-1440, 1440), Ordering::Relaxed);
    }

    /// Takes a newer document of definitions ([`Document::verify`]); `false`
    /// if the one in use is as new.
    pub fn set_achievement_definitions(&self, document: Document) -> bool {
        let mut defs = self
            .achievement_defs
            .write()
            .unwrap_or_else(|e| e.into_inner());
        if document.serial <= defs.get().serial {
            return false;
        }
        defs.0 = Some(Arc::new(document));
        true
    }

    fn definitions(&self) -> Definitions {
        self.achievement_defs
            .read()
            .unwrap_or_else(|e| e.into_inner())
            .clone()
    }

    /// Every achievement for the active profile, in the order of the
    /// document, with texts in `language` (`ru`, `uk-UA`…).
    pub fn achievements(&self, language: &str) -> Result<Vec<Achievement>, Error> {
        let defs = self.definitions();
        let conn = self.lock();
        let me = profile(&conn)?;
        let (history, unlocked) = (history(&conn, me)?, unlocked(&conn, me)?);
        Ok(defs
            .get()
            .achievements
            .iter()
            .map(|a| view(a, &history, &unlocked, language))
            .collect())
    }

    /// The achievements about the title `item` belongs to; empty for a title
    /// without any.
    pub fn item_achievements(
        &self,
        item: ItemRef,
        language: &str,
    ) -> Result<Vec<Achievement>, Error> {
        let defs = self.definitions();
        let conn = self.lock();
        crate::profiles::require_visible(&conn, item)?;
        let work: Option<i64> = match item {
            ItemRef::Movie(w) | ItemRef::Show(w) => Some(w),
            ItemRef::Episode(e) => conn
                .query_row("SELECT work_id FROM episodes WHERE id = ?1", [e], |r| {
                    r.get(0)
                })
                .optional()?,
            ItemRef::Track(_) => None,
        };
        let ids: HashSet<String> = conn
            .prepare_cached(
                "SELECT provider || CASE ext_kind WHEN '' THEN '' ELSE ':' || ext_kind END
                        || ':' || ext_id FROM external_ids WHERE work_id = ?1",
            )?
            .query_map([work], |r| r.get(0))?
            .collect::<Result<_, _>>()?;
        let about: Vec<&Definition> = defs
            .get()
            .achievements
            .iter()
            .filter(|a| a.titles().iter().any(|t| ids.contains(*t)))
            .collect();
        if about.is_empty() {
            return Ok(Vec::new());
        }
        let me = profile(&conn)?;
        let (history, unlocked) = (history(&conn, me)?, unlocked(&conn, me)?);
        Ok(about
            .into_iter()
            .map(|a| view(a, &history, &unlocked, language))
            .collect())
    }

    /// Unlocks what the active profile has done by now and returns what
    /// deserves a banner. Call it when something was watched, after a scan
    /// and on start.
    pub fn check_achievements(&self, language: &str) -> Result<Vec<Achievement>, Error> {
        let defs = self.definitions();
        let now = now_ms();
        let mut fresh = Vec::new();
        let (sync_id, untold) = {
            let mut conn = self.lock();
            let me = profile(&conn)?;
            let history = history(&conn, me)?;
            let mut known = unlocked(&conn, me)?;
            let tx = conn.transaction()?;
            let first = tx.execute(
                "INSERT OR IGNORE INTO achievement_profiles (profile_id, started_at_ms)
                 VALUES (?1, ?2)",
                params![me, now],
            )? > 0;
            for (id, at) in &known {
                // Unlocked on another device: said there already.
                tx.execute(
                    "INSERT OR IGNORE INTO achievement_unlocks
                         (profile_id, achievement_id, unlocked_at_ms, quiet, synced)
                     VALUES (?1, ?2, ?3, 1, 1)",
                    params![me, id, at],
                )?;
            }
            for a in &defs.get().achievements {
                if known.contains_key(&a.id)
                    || !pa_achievements::evaluate(&a.when, &history).is_done()
                {
                    continue;
                }
                tx.execute(
                    "INSERT INTO achievement_unlocks
                         (profile_id, achievement_id, unlocked_at_ms, quiet)
                     VALUES (?1, ?2, ?3, ?4)",
                    params![me, a.id, now, first],
                )?;
                known.insert(a.id.clone(), now);
                if !first {
                    fresh.push(view(a, &history, &known, language));
                }
            }
            tx.commit()?;
            let sync_id: String =
                conn.query_row("SELECT sync_id FROM profiles WHERE id = ?1", [me], |r| {
                    r.get(0)
                })?;
            let untold: Vec<(String, i64)> = conn
                .prepare_cached(
                    "SELECT achievement_id, unlocked_at_ms FROM achievement_unlocks
                     WHERE profile_id = ?1 AND synced = 0",
                )?
                .query_map([me], |r| Ok((r.get(0)?, r.get(1)?)))?
                .collect::<Result<_, _>>()?;
            (sync_id, untold)
        };
        for (id, at) in untold {
            let name = format!("{ACHIEVEMENT_PREFIX}{id}");
            // No family yet: told when there is one.
            if !self.record_ui_setting(&sync_id, &name, Some(&at.to_string()))? {
                break;
            }
            self.lock().execute(
                "UPDATE achievement_unlocks SET synced = 1
                 WHERE achievement_id = ?1
                   AND profile_id = (SELECT id FROM profiles WHERE sync_id = ?2)",
                params![id, sync_id],
            )?;
        }
        Ok(fresh)
    }
}
