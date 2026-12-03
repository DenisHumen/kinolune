// SPDX-License-Identifier: MPL-2.0
//! Anime recognised by their ed2k hash through AniDB (META-011,
//! ADR-0197-anidb-account, research 03 §4.3 step 4).
//!
//! **Only with the user's AniDB account** and only on the media server or
//! a desktop: the caller builds the client
//! ([`pa_metadata::anidb::udp::AnidbUdp`]) when the account is set in
//! Settings; phones never do (the ed2k job already skips them, and AniDB
//! counts limits per device and account).
//!
//! Which files: present video files (content kind `video`, not personal
//! media) with an ed2k hash and an automatic match (`auto`,
//! `auto_review`) or none, that are anime by their work, or whose name
//! carries a CRC32 (`[ABCD1234]`, a fansub release), or have no match.
//! Movies and live-action shows are not asked about: AniDB only knows
//! anime, and every packet costs four seconds of the user's quota. Files
//! the user decided (`user_set`, `user_confirmed`) are never touched.
//!
//! Per file, by AniDB's answer for (ed2k, size), cached in `anidb_files`
//! (a known file is never asked again, an unknown one after
//! [`AnidbRunOptions::recheck_unknown_after`]):
//! - the work of the match carries the same AniDB id, or has none and one
//!   of its titles is one of AniDB's names: the match is **confirmed**
//!   (`decided_by = hash_anidb`, confidence 1; the work takes the id);
//! - otherwise **the hash wins** over the name: the file moves to the work
//!   with that AniDB id (created from AniDB's names if none has it) with
//!   AniDB's episode, its match becomes `hash_anidb`, and a notice
//!   (`match_notices`) tells the user which name lost to which hash.
//!   Later rescans keep it: only `rule` and `scorer` matches are re-planned.
//!
//! The network runs without holding the database; the AniDB client is a
//! queue of one packet every four seconds, and its pause (a ban, a busy
//! server) is stored in `anidb_client`, so it outlives a restart.

use pa_library::rusqlite::{Connection, OptionalExtension, Transaction, params};
use pa_metadata::anidb::udp::{AnidbError, AnidbFile, AnidbFileLookup, EpisodeType};
use pa_recognition::title::TitleKey;
use pa_scanner::CancelToken;

use crate::recognize::EpisodeNo;
use crate::{Catalog, Error};

/// Provider id in `external_ids` and `match_notices`.
pub const PROVIDER: &str = "anidb";

/// Settings of a run.
#[derive(Debug, Clone)]
pub struct AnidbRunOptions {
    /// Files asked at most per run (four seconds each).
    pub max_files: usize,
    /// An unknown file is asked again after this long.
    pub recheck_unknown_after: std::time::Duration,
}

impl Default for AnidbRunOptions {
    fn default() -> Self {
        Self {
            max_files: 200,
            recheck_unknown_after: std::time::Duration::from_secs(30 * 24 * 3600),
        }
    }
}

/// What a run did.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct AnidbReport {
    /// Files that qualified.
    pub files: usize,
    /// Packets spent (files asked).
    pub asked: usize,
    /// Matches the hash confirmed.
    pub confirmed: usize,
    /// Files the hash moved to another work (a notice each).
    pub corrected: usize,
    /// Files AniDB does not know.
    pub unknown: usize,
    /// The client is paused until then (Unix seconds); the run stopped.
    pub paused_until: Option<u64>,
    /// Why the run stopped early (bad login, client refused, cancelled).
    pub error: Option<String>,
}

/// A notice for the user: the hash beat the name.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MatchNotice {
    /// Notice id.
    pub id: i64,
    /// The file.
    pub file_id: i64,
    /// Its path, relative to the source root.
    pub path: String,
    /// `anidb`.
    pub provider: String,
    /// The id the hash named (`aid`).
    pub ext_id: String,
    /// The work the name gave.
    pub old_title: Option<String>,
    /// The work the hash named.
    pub new_title: String,
    /// When it happened (Unix ms).
    pub created_at_ms: i64,
}

#[derive(Debug, Clone)]
struct Candidate {
    file_id: i64,
    size: u64,
    ed2k: String,
}

fn candidates(conn: &Connection, now_ms: i64, recheck_ms: i64) -> Result<Vec<Candidate>, Error> {
    let mut stmt = conn.prepare(concat!(
        "SELECT f.id, f.size_bytes, f.ed2k, f.path,
                (m.id IS NULL OR w.kind = 'anime' OR f.crc32_in_name IS NOT NULL)
         FROM files f
         LEFT JOIN matches m ON m.file_id = f.id AND m.state <> 'rejected'
         LEFT JOIN works w ON w.id = m.work_id
         LEFT JOIN anidb_files a ON a.ed2k = f.ed2k AND a.size_bytes = f.size_bytes
         WHERE f.ed2k IS NOT NULL AND f.missing_since_ms IS NULL
           AND ifnull((SELECT k.kind FROM file_content_kinds k WHERE k.file_id = f.id),
                      'video') = 'video'
           AND (m.id IS NULL OR (m.state IN ('auto', 'auto_review')
                                 AND m.decided_by <> 'hash_anidb'))
           AND (a.ed2k IS NULL OR a.aid IS NOT NULL OR a.checked_at_ms < ?1)
           AND NOT ",
        pa_library::file_personal!("f"),
        " ORDER BY f.size_bytes, f.id"
    ))?;
    let rows = stmt.query_map([now_ms - recheck_ms], |r| {
        let path: String = r.get(3)?;
        let eligible: bool = r.get(4)?;
        Ok((
            eligible || crc32_in_name(&path),
            Candidate {
                file_id: r.get(0)?,
                size: u64::try_from(r.get::<_, i64>(1)?).unwrap_or(0),
                ed2k: r.get(2)?,
            },
        ))
    })?;
    let rows: Vec<(bool, Candidate)> = rows.collect::<Result<_, _>>()?;
    Ok(rows
        .into_iter()
        .filter(|(e, _)| *e)
        .map(|(_, c)| c)
        .collect())
}

/// Whether the file name carries a CRC32 in brackets (`[ABCD1234]`,
/// `(ABCD1234)`): a fansub release, worth a packet even when the name gave
/// no anime title (SRV-024: scans do not fill `files.crc32_in_name`).
fn crc32_in_name(path: &str) -> bool {
    let name = path.rsplit('/').next().unwrap_or(path);
    let b = name.as_bytes();
    b.windows(10).any(|w| {
        matches!((w[0], w[9]), (b'[', b']') | (b'(', b')'))
            && w[1..9].iter().all(u8::is_ascii_hexdigit)
    })
}

/// The cached answer for (ed2k, size): `Some(None)` = AniDB does not know
/// it (and it is not due again yet), `None` = ask.
fn cached(
    conn: &Connection,
    c: &Candidate,
    now_ms: i64,
    recheck_ms: i64,
) -> Result<Option<Option<AnidbFile>>, Error> {
    let row = conn
        .query_row(
            "SELECT checked_at_ms, fid, aid, eid, gid, epno, anime_title, anime_type, year
             FROM anidb_files WHERE ed2k = ?1 AND size_bytes = ?2",
            params![c.ed2k, c.size as i64],
            |r| {
                Ok((
                    r.get::<_, i64>(0)?,
                    r.get::<_, Option<i64>>(1)?,
                    r.get::<_, Option<i64>>(2)?,
                    r.get::<_, Option<i64>>(3)?,
                    r.get::<_, Option<i64>>(4)?,
                    r.get::<_, Option<String>>(5)?,
                    r.get::<_, Option<String>>(6)?,
                    r.get::<_, Option<String>>(7)?,
                    r.get::<_, Option<i64>>(8)?,
                ))
            },
        )
        .optional()?;
    let Some((checked, fid, aid, eid, gid, epno, title, kind, year)) = row else {
        return Ok(None);
    };
    let Some(aid) = aid else {
        return Ok((checked >= now_ms - recheck_ms).then_some(None));
    };
    let n = |v: Option<i64>| v.and_then(|v| u32::try_from(v).ok()).unwrap_or(0);
    Ok(Some(Some(AnidbFile {
        fid: n(fid),
        aid: n(Some(aid)),
        eid: n(eid),
        gid: n(gid),
        epno: epno.unwrap_or_default(),
        english_name: title.unwrap_or_default(),
        anime_type: kind.unwrap_or_default(),
        year: year.map(|y| y.to_string()).unwrap_or_default(),
        ..AnidbFile::default()
    })))
}

fn store(
    conn: &Connection,
    c: &Candidate,
    f: Option<&AnidbFile>,
    now_ms: i64,
) -> Result<(), Error> {
    let title = f.map(|f| f.title().to_owned()).filter(|t| !t.is_empty());
    // A file without a usable name is kept as unknown.
    let f = f.filter(|_| title.is_some());
    conn.execute(
        "INSERT INTO anidb_files (ed2k, size_bytes, checked_at_ms, fid, aid, eid, gid, epno,
                                  anime_title, anime_type, year)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)
         ON CONFLICT (ed2k, size_bytes) DO UPDATE SET checked_at_ms = excluded.checked_at_ms,
             fid = excluded.fid, aid = excluded.aid, eid = excluded.eid, gid = excluded.gid,
             epno = excluded.epno, anime_title = excluded.anime_title,
             anime_type = excluded.anime_type, year = excluded.year",
        params![
            c.ed2k,
            c.size as i64,
            now_ms,
            f.map(|f| f.fid).filter(|v| *v > 0),
            f.map(|f| f.aid).filter(|v| *v > 0),
            f.map(|f| f.eid).filter(|v| *v > 0),
            f.map(|f| f.gid),
            f.map(|f| f.epno.clone()),
            title,
            f.map(|f| f.anime_type.clone()),
            f.and_then(AnidbFile::first_year)
                .filter(|y| (1800..=3000).contains(y)),
        ],
    )?;
    Ok(())
}

/// `works.anime_type` of AniDB's type.
fn anime_type(t: &str) -> Option<&'static str> {
    match t.trim().to_ascii_lowercase().as_str() {
        "tv series" | "tv special" => Some("tv"),
        "ova" => Some("ova"),
        "web" => Some("ona"),
        "movie" => Some("movie"),
        "music video" => Some("music_video"),
        "other" => None,
        _ => None,
    }
}

/// What applying an answer did.
#[derive(Debug, PartialEq, Eq)]
enum Applied {
    Confirmed,
    Corrected,
    Skipped,
}

fn loose(s: &str) -> String {
    let k = TitleKey::new(s);
    if k.loose.is_empty() { k.plain } else { k.loose }
}

/// `true` if a title of `work` is one of AniDB's names of the file.
fn titles_agree(tx: &Transaction<'_>, work: i64, f: &AnidbFile) -> Result<bool, Error> {
    let names: Vec<String> = [&f.romaji_name, &f.english_name, &f.kanji_name]
        .into_iter()
        .filter(|n| !n.trim().is_empty())
        .map(|n| loose(n))
        .collect();
    let mut stmt = tx.prepare(
        "SELECT title FROM works WHERE id = ?1
         UNION SELECT text FROM titles WHERE work_id = ?1",
    )?;
    let titles: Vec<String> = stmt
        .query_map([work], |r| r.get(0))?
        .collect::<Result<_, _>>()?;
    Ok(titles.iter().any(|t| {
        let t = loose(t);
        !t.is_empty() && names.contains(&t)
    }))
}

/// AniDB's episode of the file in the numbering of `work`: a regular
/// episode joins an absolutely numbered anime (`- 05`) by its absolute
/// number, else as season 1; specials and the rest as season 0.
fn episode_in(tx: &Transaction<'_>, work: i64, f: &AnidbFile) -> Result<Option<EpisodeNo>, Error> {
    let Some(ep) = f.episode() else {
        return Ok(None);
    };
    let n = i64::from(ep.number);
    let kind = match ep.kind {
        EpisodeType::Regular => {
            let absolute: bool = tx.query_row(
                "SELECT EXISTS (SELECT 1 FROM episodes WHERE work_id = ?1 AND season_number IS NULL
                                  AND absolute_number IS NOT NULL AND episode_type = 'regular')",
                [work],
                |r| r.get(0),
            )?;
            return Ok(Some(if absolute {
                EpisodeNo {
                    season: None,
                    episode: None,
                    absolute: Some(n),
                    kind: "regular",
                    date: None,
                }
            } else {
                EpisodeNo {
                    season: Some(1),
                    episode: Some(n),
                    absolute: None,
                    kind: "regular",
                    date: None,
                }
            }));
        }
        EpisodeType::Special => "special",
        EpisodeType::Credit => "credit",
        EpisodeType::Trailer => "trailer",
        EpisodeType::Parody => "parody",
        EpisodeType::Other => "other",
    };
    Ok(Some(EpisodeNo {
        season: Some(0),
        episode: Some(n),
        absolute: None,
        kind,
        date: None,
    }))
}

/// Points the match at AniDB's episode in `work`.
fn set_episode(tx: &Transaction<'_>, match_id: i64, work: i64, f: &AnidbFile) -> Result<(), Error> {
    let Some(no) = episode_in(tx, work, f)? else {
        return Ok(());
    };
    let ep = crate::recognize::ensure_episode(
        tx,
        work,
        no,
        Some(f.episode_name.as_str()).filter(|t| !t.trim().is_empty()),
    )?;
    tx.execute("DELETE FROM match_episodes WHERE match_id = ?1", [match_id])?;
    tx.execute(
        "INSERT INTO match_episodes (match_id, position, episode_id) VALUES (?1, 0, ?2)",
        params![match_id, ep],
    )?;
    Ok(())
}

/// The work with AniDB id `aid`.
fn owner_of(tx: &Transaction<'_>, aid: &str) -> Result<Option<i64>, Error> {
    Ok(tx
        .query_row(
            "SELECT work_id FROM external_ids WHERE provider = 'anidb' AND ext_kind = '' AND ext_id = ?1",
            [aid],
            |r| r.get(0),
        )
        .optional()?)
}

/// The work that carries AniDB id `aid`, created from AniDB's names if
/// none does.
fn work_for(tx: &Transaction<'_>, f: &AnidbFile, now: i64) -> Result<i64, Error> {
    let aid = f.aid.to_string();
    if let Some(w) = owner_of(tx, &aid)? {
        return Ok(w);
    }
    // An anime work named like AniDB's anime, still without an AniDB id
    // (the other files of the release, named right): it takes the id.
    let unnamed: Vec<i64> = {
        let mut stmt = tx.prepare(
            "SELECT w.id FROM works w WHERE w.kind = 'anime' AND NOT EXISTS (
                 SELECT 1 FROM external_ids x WHERE x.work_id = w.id AND x.provider = 'anidb')
             ORDER BY w.id",
        )?;
        stmt.query_map([], |r| r.get(0))?
            .collect::<Result<_, _>>()?
    };
    for w in unnamed {
        if titles_agree(tx, w, f)? {
            tx.execute(
                "INSERT INTO external_ids (work_id, provider, ext_kind, ext_id) VALUES (?1, 'anidb', '', ?2)",
                params![w, aid],
            )?;
            return Ok(w);
        }
    }
    let title = f.title();
    tx.execute(
        "INSERT INTO works (kind, anime_type, title, original_title, year, created_at_ms, updated_at_ms)
         VALUES ('anime', ?1, ?2, ?3, ?4, ?5, ?5)",
        params![
            anime_type(&f.anime_type),
            title,
            Some(f.kanji_name.as_str()).filter(|t| !t.trim().is_empty() && *t != title),
            f.first_year().filter(|y| (1800..=3000).contains(y)),
            now
        ],
    )?;
    let work = tx.last_insert_rowid();
    for (text, kind, lang) in [
        (title, "main", ""),
        (f.romaji_name.as_str(), "romaji", "ja"),
        (f.english_name.as_str(), "official", "en"),
        (f.kanji_name.as_str(), "official", "ja"),
    ] {
        if !text.trim().is_empty() {
            tx.execute(
                "INSERT INTO titles (work_id, lang, text, kind, source) VALUES (?1, ?2, ?3, ?4, 'anidb')
                 ON CONFLICT (work_id, kind, lang, script, text) DO NOTHING",
                params![work, lang, text.trim(), kind],
            )?;
        }
    }
    tx.execute(
        "INSERT INTO external_ids (work_id, provider, ext_kind, ext_id) VALUES (?1, 'anidb', '', ?2)",
        params![work, aid],
    )?;
    Ok(work)
}

fn apply(conn: &mut Connection, file_id: i64, f: &AnidbFile) -> Result<Applied, Error> {
    if f.aid == 0 || f.title().is_empty() {
        return Ok(Applied::Skipped);
    }
    let now = crate::now_ms();
    let tx = conn.transaction()?;
    let current: Option<(i64, i64, String, String)> = tx
        .query_row(
            "SELECT m.id, m.work_id, m.state, w.title FROM matches m JOIN works w ON w.id = m.work_id
             WHERE m.file_id = ?1 AND m.state <> 'rejected'",
            [file_id],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
        )
        .optional()?;
    if let Some((_, _, state, _)) = &current
        && !matches!(state.as_str(), "auto" | "auto_review")
    {
        // The user decided this file.
        return Ok(Applied::Skipped);
    }
    let aid = f.aid.to_string();
    let explanation = serde_json::json!({
        PROVIDER: {"aid": f.aid, "eid": f.eid, "fid": f.fid, "epno": f.epno},
        "signals": {"provider": PROVIDER, "tier": "hash"},
    })
    .to_string();
    if let Some((match_id, work, _, old_title)) = current {
        let work_aid: Option<String> = tx
            .query_row(
                "SELECT ext_id FROM external_ids WHERE work_id = ?1 AND provider = 'anidb' AND ext_kind = ''",
                [work],
                |r| r.get(0),
            )
            .optional()?;
        let agrees = match &work_aid {
            Some(a) => *a == aid,
            None => titles_agree(&tx, work, f)?,
        };
        if agrees {
            let mut target = work;
            if work_aid.is_none() {
                match owner_of(&tx, &aid)? {
                    // Another work already is this anime: the file joins it.
                    Some(o) => {
                        target = o;
                        tx.execute(
                            "UPDATE matches SET work_id = ?2, scheme_used = NULL WHERE id = ?1",
                            params![match_id, o],
                        )?;
                        set_episode(&tx, match_id, o, f)?;
                    }
                    None => {
                        tx.execute(
                            "INSERT INTO external_ids (work_id, provider, ext_kind, ext_id)
                             VALUES (?1, 'anidb', '', ?2)",
                            params![work, aid],
                        )?;
                    }
                }
            }
            tx.execute(
                "UPDATE matches SET state = 'auto', decided_by = 'hash_anidb', confidence = 1.0,
                                    explanation_json = ?2, updated_at_ms = ?3
                 WHERE id = ?1",
                params![match_id, explanation, now],
            )?;
            if target != work {
                crate::recognize::remove_orphans(&tx)?;
            }
            tx.commit()?;
            if target != work {
                pa_library::search::sync(conn)?;
            }
            return Ok(Applied::Confirmed);
        }
        // The hash wins: the file moves to the work AniDB named.
        let target = work_for(&tx, f, now)?;
        tx.execute(
            "UPDATE matches SET work_id = ?2, state = 'auto', decided_by = 'hash_anidb',
                                confidence = 1.0, scheme_used = NULL, explanation_json = ?3,
                                updated_at_ms = ?4
             WHERE id = ?1",
            params![match_id, target, explanation, now],
        )?;
        set_episode(&tx, match_id, target, f)?;
        let new_title: String =
            tx.query_row("SELECT title FROM works WHERE id = ?1", [target], |r| {
                r.get(0)
            })?;
        tx.execute(
            "INSERT INTO match_notices (file_id, kind, provider, ext_id, old_title, new_title,
                                        created_at_ms)
             VALUES (?1, 'hash_over_title', 'anidb', ?2, ?3, ?4, ?5)",
            params![file_id, aid, old_title, new_title, now],
        )?;
        crate::recognize::remove_orphans(&tx)?;
        tx.commit()?;
        pa_library::search::sync(conn)?;
        tracing::info!(
            target: "pa_catalog::anidb",
            file = file_id,
            from = work,
            to = target,
            aid = f.aid,
            "AniDB hash beat the name"
        );
        return Ok(Applied::Corrected);
    }
    // No match yet: the hash decides.
    let target = work_for(&tx, f, now)?;
    let eps: Vec<i64> = match episode_in(&tx, target, f)? {
        Some(no) => vec![crate::recognize::ensure_episode(
            &tx,
            target,
            no,
            Some(f.episode_name.as_str()).filter(|t| !t.trim().is_empty()),
        )?],
        None => Vec::new(),
    };
    crate::recognize::insert_match(
        &tx,
        file_id,
        target,
        &eps,
        1.0,
        "auto",
        "hash_anidb",
        None,
        now,
    )?;
    tx.execute(
        "UPDATE matches SET explanation_json = ?2 WHERE file_id = ?1 AND state <> 'rejected'",
        params![file_id, explanation],
    )?;
    tx.commit()?;
    pa_library::search::sync(conn)?;
    Ok(Applied::Confirmed)
}

/// The persisted pause of the AniDB client, Unix seconds.
fn stored_pause(conn: &Connection) -> Result<Option<u64>, Error> {
    Ok(conn
        .query_row(
            "SELECT paused_until_s FROM anidb_client WHERE one = 1",
            [],
            |r| r.get::<_, i64>(0),
        )
        .optional()?
        .and_then(|s| u64::try_from(s).ok()))
}

fn store_pause(conn: &Connection, until: u64, reason: &str) -> Result<(), Error> {
    conn.execute(
        "INSERT INTO anidb_client (one, paused_until_s, reason) VALUES (1, ?1, ?2)
         ON CONFLICT (one) DO UPDATE SET paused_until_s = excluded.paused_until_s,
                                         reason = excluded.reason",
        params![i64::try_from(until).unwrap_or(i64::MAX), reason],
    )?;
    Ok(())
}

impl Catalog {
    /// Asks AniDB about the ed2k hashes of eligible files and applies the
    /// answers (see the [module docs](self)): the hash confirms a match or
    /// wins over the name, with a notice. `on_progress(done, total)` after
    /// every file.
    pub fn identify_by_anidb(
        &self,
        lookup: &dyn AnidbFileLookup,
        options: &AnidbRunOptions,
        cancel: &CancelToken,
        on_progress: &mut dyn FnMut(usize, usize),
    ) -> Result<AnidbReport, Error> {
        let mut report = AnidbReport::default();
        let recheck_ms =
            i64::try_from(options.recheck_unknown_after.as_millis()).unwrap_or(i64::MAX);
        let now = crate::now_ms();
        let files = {
            let conn = self.lock();
            if let Some(until) = stored_pause(&conn)? {
                lookup.hold_until(until);
            }
            candidates(&conn, now, recheck_ms)?
        };
        report.files = files.len();
        let total = files.len();
        for (done, c) in files.into_iter().enumerate() {
            if cancel.is_cancelled() {
                report.error = Some("cancelled".to_owned());
                break;
            }
            let known = cached(&self.lock(), &c, crate::now_ms(), recheck_ms)?;
            let answer = match known {
                Some(a) => a,
                None => {
                    if report.asked >= options.max_files {
                        break;
                    }
                    if let Some(until) = lookup.paused_until() {
                        report.paused_until = Some(until);
                        break;
                    }
                    report.asked += 1;
                    match lookup.file_by_hash(c.size, &c.ed2k) {
                        Ok(a) => {
                            store(&self.lock(), &c, a.as_ref(), crate::now_ms())?;
                            a
                        }
                        Err(e) => {
                            if let AnidbError::Paused {
                                until_unix, reason, ..
                            } = &e
                            {
                                store_pause(&self.lock(), *until_unix, reason)?;
                                report.paused_until = Some(*until_unix);
                            } else if let Some(until) = lookup.paused_until() {
                                store_pause(&self.lock(), until, &e.to_string())?;
                                report.paused_until = Some(until);
                            }
                            report.error = Some(e.to_string());
                            break;
                        }
                    }
                }
            };
            match answer {
                None => report.unknown += 1,
                Some(f) => {
                    let _scan = self.scan_lock.lock().unwrap_or_else(|e| e.into_inner());
                    match apply(&mut self.lock(), c.file_id, &f)? {
                        Applied::Confirmed => report.confirmed += 1,
                        Applied::Corrected => report.corrected += 1,
                        Applied::Skipped => {}
                    }
                }
            }
            on_progress(done + 1, total);
        }
        Ok(report)
    }

    /// Notices the user has not seen yet, newest first.
    pub fn match_notices(&self) -> Result<Vec<MatchNotice>, Error> {
        let conn = self.lock();
        let mut stmt = conn.prepare(
            "SELECT n.id, n.file_id, f.path, n.provider, n.ext_id, n.old_title, n.new_title,
                    n.created_at_ms
             FROM match_notices n JOIN files f ON f.id = n.file_id
             WHERE n.seen_at_ms IS NULL
             ORDER BY n.created_at_ms DESC, n.id DESC",
        )?;
        let rows = stmt.query_map([], |r| {
            Ok(MatchNotice {
                id: r.get(0)?,
                file_id: r.get(1)?,
                path: r.get(2)?,
                provider: r.get(3)?,
                ext_id: r.get(4)?,
                old_title: r.get(5)?,
                new_title: r.get(6)?,
                created_at_ms: r.get(7)?,
            })
        })?;
        Ok(rows.collect::<Result<_, _>>()?)
    }

    /// Marks notices as seen; an empty list marks all of them.
    pub fn mark_match_notices_seen(&self, ids: &[i64]) -> Result<usize, Error> {
        let conn = self.lock();
        let now = crate::now_ms();
        if ids.is_empty() {
            return Ok(conn.execute(
                "UPDATE match_notices SET seen_at_ms = ?1 WHERE seen_at_ms IS NULL",
                [now],
            )?);
        }
        let mut n = 0;
        for id in ids {
            n += conn.execute(
                "UPDATE match_notices SET seen_at_ms = ?2 WHERE id = ?1 AND seen_at_ms IS NULL",
                params![id, now],
            )?;
        }
        Ok(n)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_crc_in_the_name_is_seen() {
        assert!(crc32_in_name("/Downloads/[SubsPlease] [1A2B3C4D].mkv"));
        assert!(crc32_in_name("x/[Grp] Show - 05 (abcd1234).mkv"));
        assert!(!crc32_in_name("/Movies/Dune (2021).mkv"));
        assert!(!crc32_in_name("/[ABCD1234]/movie.mkv"));
        assert!(!crc32_in_name("/a/[GHIJ1234].mkv"));
    }

    #[test]
    fn anime_types() {
        assert_eq!(anime_type("TV Series"), Some("tv"));
        assert_eq!(anime_type("Web"), Some("ona"));
        assert_eq!(anime_type("Other"), None);
    }
}
