// SPDX-License-Identifier: MPL-2.0
//! A ready library from the other devices of the owner (SYNC-027, ADR-0264).
//!
//! A device that has read a source knows the hash, the streams and the
//! length of every file, and has the answers of the providers about its
//! titles. Another device with the same source takes both instead of reading
//! the files and asking the providers again:
//!
//! - [`Fact`]: what is known about a file, by the source's id in the family,
//!   its path, size and time of change. A file that is another one by now
//!   matches nothing and is read as usual;
//! - [`Answer`]: a provider's answer, for the providers whose answers are
//!   the same for everybody ([`shared::is_shared`]).
//!
//! They go through a sealed file next to the journal of the device in the
//! cloud or the user's folder (`files.rs`) and over the home network
//! (`lan.rs`). Personal media is never told of, neither are answers under a
//! personal key. Everything here can be lost at any time: then the files are
//! read and the providers asked, as without it.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use pa_library::rusqlite::{Connection, OptionalExtension, params};
use pa_metadata::cache::{CacheEntry, SqliteCache};
use pa_metadata::shared;
use pa_scanner::CancelToken;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::{Catalog, Error, now_ms};

/// SQL: the files that were read here and belong to a source the other
/// devices know, without personal media.
macro_rules! known_files {
    () => {
        concat!(
            "FROM files f JOIN sources s ON s.id = f.source_id
             WHERE s.sync_id IS NOT NULL AND f.missing_since_ms IS NULL
               AND f.oshash IS NOT NULL AND f.container IS NOT NULL
               AND f.probed_at_ms IS NOT NULL AND NOT ",
            pa_library::file_personal!("f")
        )
    };
}

mod files;
mod lan;
mod store;

pub(crate) use lan::is_ours;

use store::Store;

/// An answer this old is still a good start for a new device, also when its
/// owner would ask again by now: a search is good for a day, the card of a
/// running show too. Within the half a year TMDB lets its data be kept.
const GOOD_S: u64 = 150 * 24 * 3600;
/// What is good for less than this is not passed on, and counts as gone. A
/// taken answer is not asked for again before this.
const MIN_LIFE_S: u64 = 24 * 3600;
/// Until when a [`Fact`] is good: as long as the file is.
const FOREVER: u64 = i64::MAX as u64;
/// The largest answer taken; the largest of TMDB is far below.
const MAX_ANSWER: usize = 900 * 1024;
/// Something came this long ago: more is on its way.
const ARRIVING: Duration = Duration::from_secs(5);
/// How long the first scan of a source waits for the first news of it.
const GRACE: Duration = Duration::from_millis(1500);

/// What a device knows about a file of a source.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct Fact {
    /// `sources.sync_id`: the same on every device.
    #[serde(rename = "s")]
    source: String,
    #[serde(rename = "p")]
    path: String,
    #[serde(rename = "n")]
    size: i64,
    #[serde(rename = "m", default, skip_serializing_if = "Option::is_none")]
    mtime_ms: Option<i64>,
    #[serde(rename = "w")]
    added_at_ms: i64,
    #[serde(rename = "h")]
    oshash: String,
    #[serde(rename = "e", default, skip_serializing_if = "Option::is_none")]
    ed2k: Option<String>,
    #[serde(rename = "c")]
    container: String,
    #[serde(rename = "d", default, skip_serializing_if = "Option::is_none")]
    duration_ms: Option<i64>,
    #[serde(rename = "v", default, skip_serializing_if = "Option::is_none")]
    video: Option<String>,
    #[serde(rename = "a", default, skip_serializing_if = "Option::is_none")]
    audio_langs: Option<String>,
    #[serde(rename = "b", default, skip_serializing_if = "Option::is_none")]
    sub_langs: Option<String>,
    #[serde(rename = "f", default, skip_serializing_if = "Option::is_none")]
    audio_formats: Option<String>,
    #[serde(rename = "t", default, skip_serializing_if = "Option::is_none")]
    tags: Option<String>,
}

/// An answer of a provider.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct Answer {
    #[serde(rename = "k")]
    key: String,
    #[serde(rename = "b")]
    body: String,
    #[serde(rename = "f")]
    fetched_at: u64,
    #[serde(rename = "x")]
    expires_at: u64,
}

/// What goes in one page or message.
#[derive(Debug, Default, Serialize, Deserialize)]
pub(crate) struct Parcel {
    #[serde(rename = "f", default, skip_serializing_if = "Vec::is_empty")]
    facts: Vec<Fact>,
    #[serde(rename = "a", default, skip_serializing_if = "Vec::is_empty")]
    answers: Vec<Answer>,
}

impl Parcel {
    fn is_empty(&self) -> bool {
        self.facts.is_empty() && self.answers.is_empty()
    }

    /// The ids of what it holds and until when each is good.
    fn items(&self) -> Vec<(i64, u64)> {
        let facts = self.facts.iter().map(|f| (f.id(), FOREVER));
        let answers = self
            .answers
            .iter()
            .map(|a| (answer_id(&a.key), good_until(a.fetched_at, a.expires_at)));
        facts.chain(answers).collect()
    }
}

fn id_of(parts: &[&str]) -> i64 {
    let mut h = Sha256::new();
    for p in parts {
        h.update(p.as_bytes());
        h.update([0]);
    }
    let d = h.finalize();
    i64::from_be_bytes([d[0], d[1], d[2], d[3], d[4], d[5], d[6], d[7]])
}

fn file_id(source: &str, path: &str, size: i64, mtime_ms: Option<i64>) -> i64 {
    let (size, mtime) = (size.to_string(), mtime_ms.unwrap_or(-1).to_string());
    id_of(&["file", source, path, &size, &mtime])
}

fn answer_id(key: &str) -> i64 {
    id_of(&["answer", key])
}

impl Fact {
    fn id(&self) -> i64 {
        file_id(&self.source, &self.path, self.size, self.mtime_ms)
    }
}

/// Where something the device has is.
#[derive(Debug, Clone)]
enum Place {
    /// `files.id`.
    File(i64),
    /// Key and length.
    Answer(String, usize),
}

/// Everything this device can pass on: until when it is good and where it
/// is, by id.
type Mine = BTreeMap<i64, (u64, Place)>;

fn now_s() -> u64 {
    u64::try_from(now_ms() / 1000).unwrap_or(0)
}

/// Until when an answer is worth passing on.
fn good_until(fetched_at: u64, expires_at: u64) -> u64 {
    expires_at.max(fetched_at.saturating_add(GOOD_S))
}

/// Whether what is good until `until` still counts.
fn lives(until: u64, now: u64) -> bool {
    until > now.saturating_add(MIN_LIFE_S)
}

/// Shared by the calls of a [`Catalog`].
#[derive(Debug, Default)]
pub(crate) struct ReadyShared {
    /// The folder of the provider cache; `None`: nothing is passed on.
    dir: Mutex<Option<PathBuf>>,
    /// Rounds that are reading the files of the others.
    reading: AtomicUsize,
    lan: Mutex<lan::Lan>,
    /// Files came that the library does not show yet.
    due: AtomicBool,
    /// Films appeared outside of a scan: the screens do not know (BUG-725).
    shown: AtomicBool,
    /// The same films, by source: nobody has fetched their posters yet.
    undescribed: Mutex<BTreeMap<i64, usize>>,
    /// Told when `undescribed` grows.
    wake: Mutex<Option<pa_sync::OnRecord>>,
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

/// Says that something is being read while it lives.
struct Reading<'a>(&'a AtomicUsize);

impl<'a> Reading<'a> {
    fn new(n: &'a AtomicUsize) -> Self {
        n.fetch_add(1, Ordering::AcqRel);
        Self(n)
    }
}

impl Drop for Reading<'_> {
    fn drop(&mut self) {
        self.0.fetch_sub(1, Ordering::AcqRel);
    }
}

impl Catalog {
    /// Passes what this device knows about the library on to the other
    /// devices of the owner and takes what they know (SYNC-027). `dir` is
    /// the folder of the provider cache (`provider-cache.sqlite`), the same
    /// one the metadata runs use. Call it right after opening the library.
    pub fn share_ready(&self, dir: &Path) -> Result<(), Error> {
        std::fs::create_dir_all(dir).map_err(|e| Error::Io(e.to_string()))?;
        *lock(&self.ready.dir) = Some(dir.to_path_buf());
        Ok(())
    }

    /// What is kept between the calls; `None` while the app has not said
    /// where.
    fn ready_store(&self) -> Result<Option<Store>, Error> {
        let Some(dir) = lock(&self.ready.dir).clone() else {
            return Ok(None);
        };
        Store::open(&dir).map(Some)
    }

    /// More is coming from the other devices just now.
    fn ready_arrives(&self) -> bool {
        self.ready.reading.load(Ordering::Acquire) > 0 || lock(&self.ready.lan).busy()
    }

    /// Waits while the other devices are sending, for `most` at most: what
    /// comes need not be read or asked for.
    pub(crate) fn ready_wait(&self, most: Duration, cancel: &CancelToken) {
        let start = Instant::now();
        while self.ready_arrives() && start.elapsed() < most && !cancel.is_cancelled() {
            std::thread::sleep(Duration::from_millis(50));
        }
    }

    /// The first scan of a source that came from another device: the news of
    /// its files come over the same way a moment later.
    pub(crate) fn ready_await_first(
        &self,
        conn: &Connection,
        source_id: i64,
        cancel: &CancelToken,
    ) -> Result<(), Error> {
        if lock(&self.ready.dir).is_none() || lock(&self.sync).is_none() {
            return Ok(());
        }
        let waits: bool = conn.query_row(
            "SELECT sync_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM files WHERE source_id = ?1)
             FROM sources WHERE id = ?1",
            [source_id],
            |r| r.get(0),
        )?;
        if waits {
            let start = Instant::now();
            while !self.ready_arrives()
                && !self.ready_knows(conn, source_id)?
                && start.elapsed() < GRACE
                && !cancel.is_cancelled()
            {
                std::thread::sleep(Duration::from_millis(50));
            }
        }
        self.ready_wait(Duration::from_secs(30), cancel);
        Ok(())
    }

    fn ready_knows(&self, conn: &Connection, source_id: i64) -> Result<bool, Error> {
        let (Some(store), Some(sync_id)) = (self.ready_store()?, sync_id(conn, source_id)?) else {
            return Ok(false);
        };
        store.knows(&sync_id)
    }

    /// Whether films of another device appeared since the last call, outside
    /// of a scan (BUG-725): the screens have to be told.
    pub fn take_ready_shown(&self) -> bool {
        self.ready.shown.swap(false, Ordering::AcqRel)
    }

    /// How many films of each source appeared like that since the last call:
    /// their posters and descriptions are to be fetched.
    pub fn take_ready_undescribed(&self) -> BTreeMap<i64, usize> {
        std::mem::take(&mut *lock(&self.ready.undescribed))
    }

    /// `call` runs when [`take_ready_undescribed`](Self::take_ready_undescribed)
    /// has something new. It may only leave a note for somebody else.
    pub(crate) fn on_ready_undescribed(&self, call: pa_sync::OnRecord) {
        *lock(&self.ready.wake) = Some(call);
    }

    /// The videos of a source that was never listed here appear at once, as
    /// another device has seen them: also when the source cannot be reached.
    /// What comes later is added until the first listing (BUG-725), which
    /// corrects all of them. Returns how many are on the shelves now that
    /// were not before. After an error the rest is done by the next call.
    pub(crate) fn ready_lay_out(
        &self,
        conn: &mut Connection,
        source_id: i64,
    ) -> Result<usize, Error> {
        let done = self.ready_lay_source(conn, source_id);
        if done.is_err() {
            self.ready.due.store(true, Ordering::Release);
        }
        done
    }

    fn ready_lay_source(&self, conn: &mut Connection, source_id: i64) -> Result<usize, Error> {
        let (Some(store), Some(sync_id)) = (self.ready_store()?, sync_id(conn, source_id)?) else {
            return Ok(0);
        };
        let (films, empty) = films_and_empty(conn, source_id)?;
        if !films || !(empty || store.laid(source_id)?) {
            return Ok(0);
        }
        let facts: Vec<Fact> = store
            .facts(&sync_id)?
            .into_values()
            .filter(|f| f.video.as_deref().is_some_and(|v| v != "null"))
            .collect();
        if facts.is_empty() {
            return Ok(0);
        }
        // Before the files: without the mark the rest could not follow.
        store.set_laid(source_id, true)?;
        let now = now_ms();
        let mut laid = 0;
        let tx = conn.transaction()?;
        {
            let mut insert = tx.prepare_cached(
                "INSERT OR IGNORE INTO files (source_id, path, size_bytes, mtime_ms, added_at_ms)
                 VALUES (?1, ?2, ?3, ?4, ?5)",
            )?;
            for f in &facts {
                let added = f.added_at_ms.clamp(0, now);
                laid += insert.execute(params![source_id, f.path, f.size, f.mtime_ms, added])?;
            }
        }
        // BUG-725: also before them. The library may be held a moment later,
        // and the next call finds no new file.
        if laid > 0 {
            store.add_unshown(source_id, laid)?;
        }
        tx.commit()?;
        let waiting = store.unshown(source_id)?;
        if waiting == 0 {
            return Ok(0);
        }
        self.ready_apply(conn, source_id)?;
        // BUG-906: episodes that say nothing but a number are a show only in
        // their folder. What came in parts is looked at again as a whole.
        pa_scanner::analyze_known(conn, source_id)?;
        replan(conn, source_id)?;
        crate::recognize::run(conn, source_id, &mut |_, _| {})?;
        pa_library::search::sync(conn)?;
        store.set_shown(source_id)?;
        Ok(waiting)
    }

    /// Gives the files of `source_id` that were not read here what other
    /// devices know about them. Returns how many.
    pub(crate) fn ready_apply(
        &self,
        conn: &mut Connection,
        source_id: i64,
    ) -> Result<usize, Error> {
        let (Some(store), Some(sync_id)) = (self.ready_store()?, sync_id(conn, source_id)?) else {
            return Ok(0);
        };
        if !store.knows(&sync_id)? {
            return Ok(0);
        }
        let unread: Vec<(i64, String, i64, Option<i64>)> = conn
            .prepare(
                "SELECT id, path, size_bytes, mtime_ms FROM files
                 WHERE source_id = ?1 AND missing_since_ms IS NULL
                   AND (oshash IS NULL OR probed_at_ms IS NULL)",
            )?
            .query_map([source_id], |r| {
                Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?))
            })?
            .collect::<Result<_, _>>()?;
        if unread.is_empty() {
            return Ok(0);
        }
        let facts = store.facts(&sync_id)?;
        let now = now_ms();
        let mut given = 0;
        let tx = conn.transaction()?;
        {
            // What was read here stays.
            let mut update = tx.prepare_cached(
                "UPDATE files SET
                     fingerprint = ifnull(fingerprint, ?2), oshash = ifnull(oshash, ?2),
                     hashed_at_ms = ifnull(hashed_at_ms, ?12), ed2k = ifnull(ed2k, ?3),
                     container = ?4, duration_ms = ?5, video_json = ?6, audio_langs = ?7,
                     sub_langs = ?8, audio_formats = ?9, embedded_tags_json = ?10,
                     probed_at_ms = ?12, added_at_ms = min(added_at_ms, ?11)
                 WHERE id = ?1 AND probed_at_ms IS NULL AND ifnull(oshash, ?2) = ?2",
            )?;
            for (id, path, size, mtime_ms) in unread {
                let Some(f) = facts.get(&path) else { continue };
                if f.size != size || f.mtime_ms != mtime_ms {
                    continue;
                }
                let done = update.execute(params![
                    id,
                    f.oshash,
                    f.ed2k,
                    f.container,
                    f.duration_ms,
                    f.video,
                    f.audio_langs,
                    f.sub_langs,
                    f.audio_formats,
                    f.tags,
                    f.added_at_ms.max(0),
                    now
                ]);
                match done {
                    Ok(n) => given += n,
                    // A newer build may write what this one does not take.
                    Err(e) => tracing::debug!(target: "pa_catalog::ready", "a fact not taken: {e}"),
                }
            }
        }
        tx.commit()?;
        if given > 0 {
            tracing::info!(
                target: "pa_catalog::ready",
                source = source_id,
                files = given,
                "files known from another device"
            );
        }
        Ok(given)
    }

    /// The files of a source laid out by [`ready_lay_out`](Self::ready_lay_out)
    /// were recognized before its folders were seen: after the first listing
    /// what the folders say differently is recognized again.
    pub(crate) fn ready_listed(&self, conn: &mut Connection, source_id: i64) -> Result<(), Error> {
        let Some(store) = self.ready_store()? else {
            return Ok(());
        };
        if !store.laid(source_id)? {
            return Ok(());
        }
        replan(conn, source_id)?;
        store.set_laid(source_id, false)
    }

    /// Lays out the sources that wait for it, unless a scan is running: it
    /// calls [`ready_show_due`](Self::ready_show_due) at its end.
    fn ready_show(&self) -> Result<(), Error> {
        let Ok(_serial) = self.scan_lock.try_lock() else {
            return Ok(());
        };
        self.ready.due.store(false, Ordering::Release);
        let done = self.ready_lay_all();
        if done.is_err() {
            self.ready.due.store(true, Ordering::Release);
        }
        done
    }

    /// Shows what came and could not be shown at once.
    pub(crate) fn ready_show_due(&self) -> Result<(), Error> {
        if self.ready.due.load(Ordering::Acquire) {
            return self.ready_show();
        }
        Ok(())
    }

    fn ready_lay_all(&self) -> Result<(), Error> {
        let mut conn = pa_library::open(&self.path)?;
        for src in crate::sources::list(&conn)? {
            let laid = self.ready_lay_out(&mut conn, src.id)?;
            if laid == 0 {
                continue;
            }
            *lock(&self.ready.undescribed).entry(src.id).or_default() += laid;
            self.ready.shown.store(true, Ordering::Release);
            let wake = lock(&self.ready.wake).clone();
            if let Some(wake) = wake {
                wake.call();
            }
        }
        Ok(())
    }

    /// Everything this device can pass on.
    fn ready_mine(&self, conn: &Connection, cache: &SqliteCache) -> Result<Mine, Error> {
        let mut mine = Mine::new();
        let mut stmt = conn.prepare_cached(concat!(
            "SELECT f.id, s.sync_id, f.path, f.size_bytes, f.mtime_ms ",
            known_files!()
        ))?;
        let mut rows = stmt.query([])?;
        while let Some(r) = rows.next()? {
            let (source, path) = (r.get_ref(1)?.as_str(), r.get_ref(2)?.as_str());
            let (Ok(source), Ok(path)) = (source, path) else {
                continue;
            };
            let id = file_id(source, path, r.get(3)?, r.get(4)?);
            mine.insert(id, (FOREVER, Place::File(r.get(0)?)));
        }
        let now = now_s();
        for h in cache.held(shared::SHARED).map_err(cache_error)? {
            let until = good_until(h.fetched_at, h.expires_at);
            if lives(until, now) && h.len <= MAX_ANSWER && shared::is_shared(&h.key) {
                mine.insert(answer_id(&h.key), (until, Place::Answer(h.key, h.len)));
            }
        }
        Ok(mine)
    }

    /// Changes when [`ready_mine`](Self::ready_mine) may have changed.
    fn ready_stamp(&self, conn: &Connection, cache: &SqliteCache) -> Result<String, Error> {
        let (files, read): (i64, i64) = conn.query_row(
            "SELECT count(probed_at_ms), ifnull(max(probed_at_ms), 0) FROM files",
            [],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )?;
        let (answers, fetched) = cache.stamp().map_err(cache_error)?;
        // Answers get old without a change.
        let day = now_s() / MIN_LIFE_S;
        Ok(format!("{files}:{read}:{answers}:{fetched}:{day}"))
    }

    /// Takes what another device sent. Returns how many files and answers
    /// are new here.
    fn ready_take_parcel(
        &self,
        store: &mut Store,
        cache: &SqliteCache,
        parcel: Parcel,
    ) -> Result<(usize, usize), Error> {
        let facts = store.keep(&parcel.facts)?;
        if facts > 0 {
            self.ready.due.store(true, Ordering::Release);
        }
        let now = now_s();
        let latest = now.saturating_add(MIN_LIFE_S);
        let answers: Vec<(String, String, CacheEntry)> = parcel
            .answers
            .into_iter()
            .filter(|a| {
                shared::is_shared(&a.key)
                    && a.body.len() <= MAX_ANSWER
                    && a.fetched_at <= latest
                    && lives(good_until(a.fetched_at, a.expires_at), now)
            })
            .map(|a| {
                let most = pa_metadata::cache::MAX_CACHE_AGE.as_secs();
                let entry = CacheEntry {
                    // Asked for again later, not by every new device at once.
                    expires_at: a
                        .expires_at
                        .max(latest)
                        .min(a.fetched_at.saturating_add(most)),
                    fetched_at: a.fetched_at,
                    body: a.body,
                };
                (shared::provider_of(&a.key).to_owned(), a.key, entry)
            })
            .collect();
        let answers = cache.put_newer(&answers).map_err(cache_error)?;
        Ok((facts, answers))
    }
}

/// Plans every file of the source again by what its folders say now.
fn replan(conn: &mut Connection, source_id: i64) -> Result<(), Error> {
    let files: Vec<pa_library::fingerprints::Moved> = conn
        .prepare("SELECT id, path FROM files WHERE source_id = ?1 AND missing_since_ms IS NULL")?
        .query_map([source_id], |r| {
            let path: String = r.get(1)?;
            Ok(pa_library::fingerprints::Moved {
                file_id: r.get(0)?,
                from_path: path.clone(),
                to_path: path,
            })
        })?
        .collect::<Result<_, _>>()?;
    crate::recognize::replan_moved(conn, source_id, &files)?;
    Ok(())
}

fn cache_error(e: pa_metadata::cache::CacheError) -> Error {
    Error::Io(e.to_string())
}

fn open_cache(dir: &Path) -> Result<SqliteCache, Error> {
    SqliteCache::open(&dir.join("provider-cache.sqlite")).map_err(cache_error)
}

fn sync_id(conn: &Connection, source_id: i64) -> Result<Option<String>, Error> {
    let id: Option<Option<String>> = conn
        .query_row(
            "SELECT sync_id FROM sources WHERE id = ?1",
            [source_id],
            |r| r.get(0),
        )
        .optional()?;
    Ok(id.flatten())
}

/// Whether it is a source of films for the library, and whether it has not a
/// single file there.
fn films_and_empty(conn: &Connection, source_id: i64) -> Result<(bool, bool), Error> {
    Ok(conn.query_row(
        "SELECT content_type = 'video' AND scan_into_library,
                NOT EXISTS (SELECT 1 FROM files WHERE source_id = ?1)
         FROM sources WHERE id = ?1",
        [source_id],
        |r| Ok((r.get(0)?, r.get(1)?)),
    )?)
}

/// The things themselves; what is gone by now is left out.
fn fetch(conn: &Connection, cache: &SqliteCache, what: &[&Place]) -> Result<Parcel, Error> {
    let mut out = Parcel::default();
    let mut file = conn.prepare_cached(concat!(
        "SELECT s.sync_id, f.path, f.size_bytes, f.mtime_ms, f.added_at_ms, f.oshash, f.ed2k,
                f.container, f.duration_ms, f.video_json, f.audio_langs, f.sub_langs,
                f.audio_formats, f.embedded_tags_json ",
        known_files!(),
        " AND f.id = ?1"
    ))?;
    for place in what {
        match place {
            Place::File(id) => out.facts.extend(
                file.query_row([id], |r| {
                    Ok(Fact {
                        source: r.get(0)?,
                        path: r.get(1)?,
                        size: r.get(2)?,
                        mtime_ms: r.get(3)?,
                        added_at_ms: r.get(4)?,
                        oshash: r.get(5)?,
                        ed2k: r.get(6)?,
                        container: r.get(7)?,
                        duration_ms: r.get(8)?,
                        video: r.get(9)?,
                        audio_langs: r.get(10)?,
                        sub_langs: r.get(11)?,
                        audio_formats: r.get(12)?,
                        tags: r.get(13)?,
                    })
                })
                .optional()?,
            ),
            Place::Answer(key, _) => {
                use pa_metadata::cache::ProviderCache as _;
                out.answers
                    .extend(cache.get(key).map_err(cache_error)?.map(|e| Answer {
                        key: key.clone(),
                        body: e.body,
                        fetched_at: e.fetched_at,
                        expires_at: e.expires_at,
                    }));
            }
        }
    }
    Ok(out)
}

/// Files first, then the answers, the small ones before the big: most
/// questions are spared by the least to carry.
fn by_worth(mine: &Mine, mut wanted: Vec<i64>) -> Vec<i64> {
    wanted.sort_by_key(|id| match mine.get(id) {
        Some((_, Place::File(_))) => (0, 0, *id),
        Some((_, Place::Answer(_, len))) => (1, *len, *id),
        None => (2, 0, *id),
    });
    wanted
}

/// How long something is as JSON, about.
fn weight(place: &Place) -> usize {
    match place {
        Place::File(_) => 1000,
        // Quotes are escaped.
        Place::Answer(_, len) => len + len / 4 + 200,
    }
}
