// SPDX-License-Identifier: MPL-2.0
//! The open dataset "hash → id" (META-022): what a file is, known by its
//! hash alone, from matches people confirmed. No server: the dataset is a
//! text file in a public git repository, and people send their part as a
//! pull request. The builder is `tools/hash-dataset`.
//!
//! **What leaves the device** is only what [`Catalog::export_hash_votes`]
//! puts into a file the user asked for; nothing is sent by the app. The file
//! has no path, name, title, profile or time in it, and personal libraries
//! and own videos are never part of it.
//!
//! **k-anonymity.** A pull request is public and has an author, so a list of
//! hashes there would tell who has which file. A pair (hash, id) therefore
//! goes out in two steps:
//! 1. as a *vote*, a digest of the pair ([`Record::vote`]). Who does not
//!    know the pair cannot read it from the vote;
//! 2. in the open, only when the dataset says that enough people (three)
//!    cast the same vote, or the pair is already in the dataset.
//!
//! A vote is not secret from someone who has the same file, or a list with
//! its hash: they can compute the vote and look for it. The app says so
//! before it writes the file.
//!
//! **Use.** After a scan recognised a source, and after a dataset was
//! loaded, files whose match is automatic (`rule`, `scorer`, `llm`,
//! `embedded`) or missing are looked up by ed2k or OSHash and size
//! ([`apply_known`]). The dataset wins over a name (`decided_by =
//! hash_crowd`); decisions of the user, an NFO, a folder rule and the user's
//! own AniDB account stay.
//!
//! The format, one line each after the header `kinolune-hash-dataset 1`:
//!
//! ```text
//! v 5f0c…                                   a vote (export)
//! r oshash:8e245d9679d31e12:12909756 tmdb:movie:603      a pair (export)
//! r oshash:8e245d9679d31e12:12909756 tmdb:movie:603 4    … with its votes (dataset)
//! w 5f0c…                                   a vote whose pair is wanted (dataset)
//! ```

use std::collections::{BTreeSet, HashMap, HashSet};
use std::fmt;
use std::io::{BufRead, Read};

use pa_library::rusqlite::{Connection, OptionalExtension, Transaction, params};
use pa_model::MediaKey;
use sha2::{Digest, Sha256};

use crate::recognize::{EpisodeNo, create_work, ensure_episode, insert_match};
use crate::{Catalog, Error};

/// First line of an export and of a dataset.
pub const HEADER: &str = "kinolune-hash-dataset 1";
/// Smaller files are left out: OSHash reads 64 KiB at both ends, and a
/// release is never that small.
const MIN_SIZE: i64 = 128 * 1024;
/// The longest line that can be valid.
const MAX_LINE: u64 = 4096;
/// The most lines a dataset may have.
const MAX_LINES: usize = 20_000_000;
/// The most episodes of one file.
const MAX_EPISODES: usize = 24;
/// Confidence of a match the dataset gave.
const CONFIDENCE: f64 = 0.98;

/// Hash and size of a file.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub struct FileHash {
    /// 16 hex digits (OSHash) or 32 (ed2k).
    hash: String,
    size: u64,
}

impl FileHash {
    fn new(hash: &str, size: u64) -> Option<Self> {
        let hex = |c: u8| c.is_ascii_digit() || (b'a'..=b'f').contains(&c);
        (matches!(hash.len(), 16 | 32) && hash.bytes().all(hex) && size > 0).then(|| Self {
            hash: hash.to_owned(),
            size,
        })
    }

    fn parse(s: &str) -> Option<Self> {
        let mut parts = s.split(':');
        let (kind, hash, size) = (parts.next()?, parts.next()?, parts.next()?);
        let len = match kind {
            "oshash" => 16,
            "ed2k" => 32,
            _ => return None,
        };
        let n: u64 = size.parse().ok()?;
        // One spelling of a pair, or votes for it would differ.
        if parts.next().is_some() || hash.len() != len || n.to_string() != size {
            return None;
        }
        Self::new(hash, n)
    }
}

impl fmt::Display for FileHash {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let kind = if self.hash.len() == 16 {
            "oshash"
        } else {
            "ed2k"
        };
        write!(f, "{kind}:{}:{}", self.hash, self.size)
    }
}

/// What a file is: a movie, or the episodes it holds in order.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub struct Target(Vec<MediaKey>);

impl Target {
    /// `None` unless the keys are one movie or different episodes of one
    /// show of one provider.
    pub fn new(keys: Vec<MediaKey>) -> Option<Self> {
        let first = work_of(keys.first()?)?;
        let movie = matches!(keys[0], MediaKey::TmdbMovie { .. });
        let ok = keys.len() <= if movie { 1 } else { MAX_EPISODES }
            && keys
                .iter()
                .all(|k| k.is_valid() && work_of(k) == Some(first))
            && keys.iter().enumerate().all(|(i, k)| !keys[..i].contains(k));
        ok.then_some(Self(keys))
    }

    fn parse(s: &str) -> Option<Self> {
        let keys: Vec<MediaKey> = s
            .split(',')
            .take(MAX_EPISODES + 1)
            .map(|k| k.parse().ok())
            .collect::<Option<_>>()?;
        Self::new(keys)
    }

    /// Provider, `external_ids.ext_kind` and id of the work.
    fn work(&self) -> (&'static str, &'static str, u64) {
        work_of(&self.0[0]).unwrap_or(("tmdb", "", 0))
    }

    fn is_movie(&self) -> bool {
        matches!(self.0[0], MediaKey::TmdbMovie { .. })
    }
}

impl fmt::Display for Target {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        for (i, k) in self.0.iter().enumerate() {
            write!(f, "{}{k}", if i > 0 { "," } else { "" })?;
        }
        Ok(())
    }
}

fn work_of(key: &MediaKey) -> Option<(&'static str, &'static str, u64)> {
    match key {
        MediaKey::TmdbMovie { id } => Some(("tmdb", "movie", *id)),
        MediaKey::TmdbEpisode { show_id, .. } => Some(("tmdb", "tv", *show_id)),
        MediaKey::AnidbEpisode { aid, .. } => Some(("anidb", "", *aid)),
        _ => None,
    }
}

/// One pair of the dataset.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub struct Record {
    pub file: FileHash,
    pub target: Target,
}

impl Record {
    fn parse(file: &str, target: &str) -> Option<Self> {
        Some(Self {
            file: FileHash::parse(file)?,
            target: Target::parse(target)?,
        })
    }

    /// The vote for this pair: the first 128 bits of
    /// `SHA-256(header "\n" file " " target)`, hex.
    pub fn vote(&self) -> String {
        let digest = Sha256::digest(format!("{HEADER}\n{self}"));
        digest[..16].iter().map(|b| format!("{b:02x}")).collect()
    }
}

impl fmt::Display for Record {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{} {}", self.file, self.target)
    }
}

/// The file to send ([`Catalog::export_hash_votes`]).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct HashExport {
    /// The text of the file.
    pub text: String,
    /// Files of the library in it.
    pub files: usize,
    /// Pairs that go out as votes.
    pub votes: usize,
    /// Pairs in the open: enough people have voted for them.
    pub open: usize,
}

/// What loading a dataset did ([`Catalog::import_hash_dataset`]).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct HashImport {
    /// Pairs in the dataset.
    pub records: usize,
    /// Files of the library the dataset decided.
    pub matched: usize,
}

impl Catalog {
    /// Votes for the matches the user confirmed or made, as a text file to
    /// send with a pull request (see the [module docs](self)). Call it only
    /// when the user asked for the file. Lines are sorted, so neither the
    /// order of the library nor its times are in it.
    pub fn export_hash_votes(&self) -> Result<HashExport, Error> {
        let conn = self.lock();
        let mut out = HashExport::default();
        let mut lines = BTreeSet::new();
        for (hashes, targets) in confirmed(&conn)? {
            let before = lines.len();
            for file in &hashes {
                for target in &targets {
                    let record = Record {
                        file: file.clone(),
                        target: target.clone(),
                    };
                    if is_open(&conn, &record)? {
                        lines.insert(format!("r {record}"));
                    } else {
                        lines.insert(format!("v {}", record.vote()));
                    }
                }
            }
            // A second copy of a file adds nothing.
            out.files += usize::from(lines.len() > before);
        }
        out.open = lines.iter().filter(|l| l.starts_with('r')).count();
        out.votes = lines.len() - out.open;
        out.text = format!("{HEADER}\n");
        for l in &lines {
            out.text.push_str(l);
            out.text.push('\n');
        }
        Ok(out)
    }

    /// Replaces the loaded dataset with the one in `from`, all or nothing,
    /// and looks the library up in it.
    pub fn import_hash_dataset(&self, from: &mut dyn BufRead) -> Result<HashImport, Error> {
        let mut conn = self.lock();
        let tx = conn.transaction()?;
        tx.execute("DELETE FROM hash_dataset", [])?;
        tx.execute("DELETE FROM hash_dataset_wanted", [])?;
        let records = load(&tx, from)?;
        tx.commit()?;
        let matched = apply_known(&mut conn, None)?;
        if matched > 0 {
            let tx = conn.transaction()?;
            crate::recognize::remove_orphans(&tx)?;
            tx.commit()?;
            pa_library::search::sync(&conn)?;
        }
        tracing::info!(target: "pa_catalog::hash_dataset", records, matched, "hash dataset loaded");
        Ok(HashImport { records, matched })
    }

    /// Pairs in the loaded dataset; 0 if none is loaded.
    pub fn hash_dataset_len(&self) -> Result<usize, Error> {
        let n: i64 = self
            .lock()
            .query_row("SELECT count(*) FROM hash_dataset", [], |r| r.get(0))?;
        Ok(usize::try_from(n).unwrap_or(0))
    }

    /// Forgets the loaded dataset. Matches it gave stay.
    pub fn clear_hash_dataset(&self) -> Result<(), Error> {
        self.lock()
            .execute_batch("DELETE FROM hash_dataset; DELETE FROM hash_dataset_wanted;")?;
        Ok(())
    }
}

/// Hashes of one file, and what it is by each provider.
type Confirmed = (Vec<FileHash>, Vec<Target>);

/// Hashes and ids of the present files whose match the user confirmed or
/// made.
fn confirmed(conn: &Connection) -> Result<Vec<Confirmed>, Error> {
    type Row = (i64, i64, String, Option<String>, Option<String>, i64);
    let rows: Vec<Row> = conn
        .prepare(concat!(
            "SELECT m.id, m.work_id, w.kind, f.oshash, f.ed2k, f.size_bytes
             FROM matches m
             JOIN files f ON f.id = m.file_id
             JOIN works w ON w.id = m.work_id
             WHERE m.state IN ('user_confirmed', 'user_set')
               AND f.missing_since_ms IS NULL AND f.size_bytes >= ?1
               AND ifnull((SELECT k.kind FROM file_content_kinds k WHERE k.file_id = f.id),
                          'video') = 'video'
               AND NOT EXISTS (SELECT 1 FROM group_assets ga WHERE ga.file_id = f.id
                                 AND ga.role NOT IN ('main', 'part'))
               AND NOT ",
            pa_library::file_personal!("f")
        ))?
        .query_map([MIN_SIZE], |r| {
            Ok((
                r.get(0)?,
                r.get(1)?,
                r.get(2)?,
                r.get(3)?,
                r.get(4)?,
                r.get(5)?,
            ))
        })?
        .collect::<Result<_, _>>()?;
    let mut out = Vec::new();
    for (match_id, work, kind, oshash, ed2k, size) in rows {
        let size = u64::try_from(size).unwrap_or(0);
        let hashes: Vec<FileHash> = [oshash, ed2k]
            .iter()
            .flatten()
            .filter_map(|h| FileHash::new(h, size))
            .collect();
        let targets = targets_of(conn, match_id, work, &kind)?;
        if !hashes.is_empty() && !targets.is_empty() {
            out.push((hashes, targets));
        }
    }
    Ok(out)
}

/// The ids of a match, one per provider.
fn targets_of(
    conn: &Connection,
    match_id: i64,
    work: i64,
    kind: &str,
) -> Result<Vec<Target>, Error> {
    if kind == "movie" {
        let id: Option<String> = conn
            .prepare_cached(
                "SELECT ext_id FROM external_ids
                 WHERE work_id = ?1 AND provider = 'tmdb' AND ext_kind = 'movie'",
            )?
            .query_row([work], |r| r.get(0))
            .optional()?;
        return Ok(id
            .and_then(|id| id.parse().ok())
            .and_then(|id| Target::new(vec![MediaKey::TmdbMovie { id }]))
            .into_iter()
            .collect());
    }
    let episodes: Vec<i64> = conn
        .prepare_cached(
            "SELECT episode_id FROM match_episodes WHERE match_id = ?1 ORDER BY position",
        )?
        .query_map([match_id], |r| r.get(0))?
        .collect::<Result<_, _>>()?;
    let (mut tmdb, mut anidb) = (Vec::new(), Vec::new());
    for ep in &episodes {
        for key in pa_library::progress::episode_keys(conn, *ep)? {
            match key {
                // The numbers of an anime are AniDB's: they do not name a
                // TMDB episode.
                MediaKey::TmdbEpisode { .. } if kind == "show" => tmdb.push(key),
                MediaKey::AnidbEpisode { .. } => anidb.push(key),
                _ => {}
            }
        }
    }
    // Half of a double episode would be a wrong answer.
    Ok([tmdb, anidb]
        .into_iter()
        .filter(|keys| keys.len() == episodes.len())
        .filter_map(Target::new)
        .collect())
}

/// Whether enough people know the pair for it to go out in the open.
fn is_open(conn: &Connection, r: &Record) -> Result<bool, Error> {
    let size = i64::try_from(r.file.size).unwrap_or(i64::MAX);
    Ok(conn
        .prepare_cached(
            "SELECT EXISTS (SELECT 1 FROM hash_dataset_wanted WHERE vote = ?1)
                 OR EXISTS (SELECT 1 FROM hash_dataset
                             WHERE hash = ?2 AND size_bytes = ?3 AND ns = ?4 AND target = ?5)",
        )?
        .query_row(
            params![
                r.vote(),
                r.file.hash,
                size,
                r.target.work().0,
                r.target.to_string()
            ],
            |r| r.get(0),
        )?)
}

fn load(tx: &Transaction<'_>, from: &mut dyn BufRead) -> Result<usize, Error> {
    let bad = |n: usize| Error::Invalid(format!("hash dataset: line {n} is not valid"));
    let mut record = tx.prepare(
        "INSERT INTO hash_dataset (hash, size_bytes, ns, target, votes) VALUES (?1, ?2, ?3, ?4, ?5)
         ON CONFLICT DO NOTHING",
    )?;
    let mut wanted =
        tx.prepare("INSERT INTO hash_dataset_wanted (vote) VALUES (?1) ON CONFLICT DO NOTHING")?;
    let mut records = 0;
    let mut buf = Vec::new();
    for n in 1.. {
        buf.clear();
        let read = Read::take(&mut *from, MAX_LINE)
            .read_until(b'\n', &mut buf)
            .map_err(|e| Error::Invalid(format!("hash dataset: {e}")))?;
        if read == 0 {
            if n == 1 {
                return Err(bad(1));
            }
            break;
        }
        if n > MAX_LINES {
            return Err(Error::Invalid("hash dataset: too long".to_owned()));
        }
        let line = std::str::from_utf8(&buf).map_err(|_| bad(n))?;
        let line = line.trim_end_matches(['\n', '\r']);
        if n == 1 {
            if line != HEADER {
                return Err(bad(1));
            }
            continue;
        }
        let mut parts = line.split(' ');
        match (parts.next(), parts.next(), parts.next(), parts.next()) {
            (Some("r"), Some(file), Some(target), Some(votes)) if parts.next().is_none() => {
                let r = Record::parse(file, target).ok_or_else(|| bad(n))?;
                let votes: u32 = votes.parse().map_err(|_| bad(n))?;
                let size = i64::try_from(r.file.size).map_err(|_| bad(n))?;
                if votes == 0 {
                    return Err(bad(n));
                }
                records += record.execute(params![
                    r.file.hash,
                    size,
                    r.target.work().0,
                    r.target.to_string(),
                    votes
                ])?;
            }
            (Some("w"), Some(vote), None, None)
                if vote.len() == 32
                    && vote
                        .bytes()
                        .all(|c| c.is_ascii_digit() || (b'a'..=b'f').contains(&c)) =>
            {
                wanted.execute([vote])?;
            }
            _ => return Err(bad(n)),
        }
    }
    Ok(records)
}

/// A file the dataset knows.
struct Known {
    file: i64,
    path: String,
    target: Target,
    /// The work of its live match.
    work: Option<i64>,
}

/// The live match of a file.
struct Current {
    match_id: i64,
    work: i64,
    kind: String,
    title: String,
}

/// Decides the files the loaded dataset knows, of one source or of all;
/// returns how many. The caller removes orphans and syncs the search.
pub(crate) fn apply_known(conn: &mut Connection, source: Option<i64>) -> Result<usize, Error> {
    let loaded: bool = conn.query_row("SELECT EXISTS (SELECT 1 FROM hash_dataset)", [], |r| {
        r.get(0)
    })?;
    if !loaded {
        return Ok(0);
    }
    type Row = (i64, String, String, Option<i64>);
    let known: Vec<Row> = conn
        .prepare(concat!(
            // ed2k reads the whole file, so it goes before OSHash; the ids
            // of an anime are AniDB's.
            "SELECT f.id, f.path,
                    (SELECT d.target FROM hash_dataset d
                      WHERE d.size_bytes = f.size_bytes AND d.hash IN (f.ed2k, f.oshash)
                      ORDER BY length(d.hash) DESC,
                               (d.ns = 'anidb') = (ifnull(w.kind, 'anime') = 'anime') DESC, d.ns
                      LIMIT 1) AS target,
                    m.work_id
             FROM files f
             LEFT JOIN matches m ON m.file_id = f.id AND m.state <> 'rejected'
             LEFT JOIN works w ON w.id = m.work_id
             WHERE target IS NOT NULL AND (?1 IS NULL OR f.source_id = ?1)
               AND f.missing_since_ms IS NULL
               AND (m.id IS NULL OR (m.state IN ('auto', 'auto_review')
                                     AND m.decided_by IN ('rule', 'scorer', 'llm', 'embedded')))
               AND ifnull((SELECT k.kind FROM file_content_kinds k WHERE k.file_id = f.id),
                          'video') = 'video'
               AND NOT EXISTS (SELECT 1 FROM group_assets ga WHERE ga.file_id = f.id
                                 AND ga.role NOT IN ('main', 'part'))
               AND NOT ",
            pa_library::file_personal!("f"),
            " ORDER BY f.path"
        ))?
        .query_map([source], |r| {
            Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?))
        })?
        .collect::<Result<_, _>>()?;
    let known: Vec<Known> = known
        .into_iter()
        .filter_map(|(file, path, target, work)| {
            Some(Known {
                file,
                path,
                target: Target::parse(&target)?,
                work,
            })
        })
        .collect();
    // Works whose files are different things: such a work takes no id, as
    // its other files could be either. Found before anything moves.
    let mut named: HashMap<i64, &Target> = HashMap::new();
    let mut mixed: HashSet<i64> = HashSet::new();
    for k in &known {
        if let Some(work) = k.work
            && named.entry(work).or_insert(&k.target).work() != k.target.work()
        {
            mixed.insert(work);
        }
    }
    let now = crate::now_ms();
    let tx = conn.transaction()?;
    let mut done = 0;
    for k in &known {
        done += usize::from(decide(&tx, k, &mixed, now)?);
    }
    tx.commit()?;
    if done > 0 {
        tracing::info!(target: "pa_catalog::hash_dataset", files = done, "recognised by hash");
    }
    Ok(done)
}

fn decide(
    tx: &Transaction<'_>,
    known: &Known,
    mixed: &HashSet<i64>,
    now: i64,
) -> Result<bool, Error> {
    let (file, target) = (known.file, &known.target);
    let (provider, ext_kind, id) = target.work();
    let id = id.to_string();
    // The user said this file is not that.
    let refused: bool = tx.query_row(
        "SELECT EXISTS (SELECT 1 FROM matches m JOIN external_ids x ON x.work_id = m.work_id
                         WHERE m.file_id = ?1 AND m.state = 'rejected'
                           AND x.provider = ?2 AND x.ext_kind = ?3 AND x.ext_id = ?4)",
        params![file, provider, ext_kind, id],
        |r| r.get(0),
    )?;
    if refused {
        return Ok(false);
    }
    let current: Option<Current> = tx
        .query_row(
            "SELECT m.id, w.id, w.kind, w.title FROM matches m JOIN works w ON w.id = m.work_id
             WHERE m.file_id = ?1 AND m.state <> 'rejected'",
            [file],
            |r| {
                Ok(Current {
                    match_id: r.get(0)?,
                    work: r.get(1)?,
                    kind: r.get(2)?,
                    title: r.get(3)?,
                })
            },
        )
        .optional()?;
    let work = work_for(tx, known, current.as_ref(), mixed, now)?;
    let explanation = serde_json::json!({
        "signals": {"provider": provider, "tier": "hash"},
        "dataset": target.to_string(),
    })
    .to_string();
    let match_id = match &current {
        Some(c) => {
            tx.execute(
                "UPDATE matches SET work_id = ?2, state = 'auto', decided_by = 'hash_crowd',
                                    confidence = ?3, explanation_json = ?4, updated_at_ms = ?5,
                                    scheme_used = CASE WHEN work_id = ?2 THEN scheme_used END
                 WHERE id = ?1",
                params![c.match_id, work, CONFIDENCE, explanation, now],
            )?;
            c.match_id
        }
        None => {
            insert_match(
                tx,
                file,
                work,
                &[],
                CONFIDENCE,
                "auto",
                "hash_crowd",
                None,
                now,
            )?;
            let id = tx.query_row(
                "SELECT id FROM matches WHERE file_id = ?1 AND state <> 'rejected'",
                [file],
                |r| r.get(0),
            )?;
            tx.execute(
                "UPDATE matches SET explanation_json = ?2 WHERE id = ?1",
                params![id, explanation],
            )?;
            id
        }
    };
    let moved = current.as_ref().is_none_or(|c| c.work != work);
    if !target.is_movie() || moved {
        set_episodes(tx, match_id, work, target)?;
    }
    if let Some(c) = current.filter(|c| c.work != work) {
        let title: String = tx.query_row("SELECT title FROM works WHERE id = ?1", [work], |r| {
            r.get(0)
        })?;
        // A new work has no title of its own before the metadata comes.
        if title != c.title {
            tx.execute(
                "INSERT INTO match_notices (file_id, kind, provider, ext_id, old_title, new_title,
                                            created_at_ms)
                 VALUES (?1, 'hash_over_title', ?2, ?3, ?4, ?5, ?6)",
                params![file, provider, id, c.title, title, now],
            )?;
        }
    }
    Ok(true)
}

/// The work with the id of `target`: the one that has it, else the file's
/// own if it has none yet, else a new one.
fn work_for(
    tx: &Transaction<'_>,
    known: &Known,
    current: Option<&Current>,
    mixed: &HashSet<i64>,
    now: i64,
) -> Result<i64, Error> {
    let target = &known.target;
    let (provider, ext_kind, id) = target.work();
    let owner: Option<i64> = tx
        .prepare_cached(
            "SELECT work_id FROM external_ids WHERE provider = ?1 AND ext_kind = ?2 AND ext_id = ?3",
        )?
        .query_row(params![provider, ext_kind, id.to_string()], |r| r.get(0))
        .optional()?;
    if let Some(w) = owner {
        return Ok(w);
    }
    let fits = |c: &&Current| match c.kind.as_str() {
        "movie" => target.is_movie(),
        "show" => provider == "tmdb" && !target.is_movie(),
        _ => !target.is_movie(),
    };
    let own = match current.filter(fits) {
        Some(c) if !mixed.contains(&c.work) && has_no_id(tx, c.work, target)? => Some(c.work),
        _ => None,
    };
    let work = match own {
        Some(w) => w,
        None => {
            let kind = match (target.is_movie(), provider) {
                (true, _) => "movie",
                (false, "anidb") => "anime",
                (false, _) if current.is_some_and(|c| c.kind == "anime") => "anime",
                (false, _) => "show",
            };
            let name = known.path.rsplit('/').next().unwrap_or(&known.path);
            let stem = name.rsplit_once('.').map_or(name, |(s, _)| s);
            let title = current.map_or(stem, |c| c.title.as_str());
            create_work(tx, kind, title, None, now)?
        }
    };
    tx.execute(
        "INSERT INTO external_ids (work_id, provider, ext_kind, ext_id) VALUES (?1, ?2, ?3, ?4)",
        params![work, provider, ext_kind, id.to_string()],
    )?;
    // The providers are asked again, now by the id.
    tx.execute("DELETE FROM work_metadata WHERE work_id = ?1", [work])?;
    Ok(work)
}

/// Whether the work has no id of the provider of `target` yet.
fn has_no_id(tx: &Transaction<'_>, work: i64, target: &Target) -> Result<bool, Error> {
    let (provider, ext_kind, _) = target.work();
    Ok(tx.query_row(
        "SELECT NOT EXISTS (SELECT 1 FROM external_ids
                             WHERE work_id = ?1 AND provider = ?2 AND ext_kind = ?3)",
        params![work, provider, ext_kind],
        |r| r.get(0),
    )?)
}

/// Points the match at the episodes of `target`, unless it holds them.
fn set_episodes(
    tx: &Transaction<'_>,
    match_id: i64,
    work: i64,
    target: &Target,
) -> Result<(), Error> {
    let kind: String =
        tx.query_row("SELECT kind FROM works WHERE id = ?1", [work], |r| r.get(0))?;
    let mut wanted = Vec::new();
    for key in &target.0 {
        let no = match key {
            MediaKey::TmdbEpisode {
                season, episode, ..
            } => {
                let held: bool = tx.query_row(
                    "SELECT EXISTS (SELECT 1 FROM match_episodes me JOIN episodes e
                                      ON e.id = me.episode_id
                                     WHERE me.match_id = ?1 AND e.work_id = ?2)",
                    params![match_id, work],
                    |r| r.get(0),
                )?;
                if kind == "anime" && held {
                    // Its episodes have AniDB's numbers.
                    return Ok(());
                }
                EpisodeNo {
                    season: Some(i64::from(*season)),
                    episode: Some(i64::from(*episode)),
                    absolute: None,
                    kind: if *season == 0 { "special" } else { "regular" },
                    date: None,
                }
            }
            MediaKey::AnidbEpisode { episode, .. } => {
                crate::anidb::regular_episode(tx, work, i64::from(*episode))?
            }
            _ => continue,
        };
        wanted.push(ensure_episode(tx, work, no, None)?);
    }
    let held: Vec<i64> = tx
        .prepare_cached(
            "SELECT episode_id FROM match_episodes WHERE match_id = ?1 ORDER BY position",
        )?
        .query_map([match_id], |r| r.get(0))?
        .collect::<Result<_, _>>()?;
    if held == wanted {
        return Ok(());
    }
    tx.execute("DELETE FROM match_episodes WHERE match_id = ?1", [match_id])?;
    for (pos, ep) in wanted.iter().enumerate() {
        tx.execute(
            "INSERT INTO match_episodes (match_id, position, episode_id) VALUES (?1, ?2, ?3)",
            params![match_id, i64::try_from(pos).unwrap_or(0), ep],
        )?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_pair_has_one_spelling() {
        let r = Record::parse("oshash:8e245d9679d31e12:12909756", "tmdb:movie:603").unwrap();
        assert_eq!(
            r.to_string(),
            "oshash:8e245d9679d31e12:12909756 tmdb:movie:603"
        );
        for (file, target) in [
            ("oshash:8E245D9679D31E12:12909756", "tmdb:movie:603"),
            ("oshash:8e245d9679d31e12:012909756", "tmdb:movie:603"),
            ("oshash:8e245d9679d31e12:+1", "tmdb:movie:603"),
            ("oshash:8e245d9679d31e12:0", "tmdb:movie:603"),
            ("oshash:8e245d9679d31e12", "tmdb:movie:603"),
            ("ed2k:8e245d9679d31e12:1", "tmdb:movie:603"),
            ("oshash:8e245d9679d31e12:1", "tmdb:movie:0603"),
            ("oshash:8e245d9679d31e12:1", "file:8e245d9679d31e12"),
            ("oshash:8e245d9679d31e12:1", "tmdb:movie:603,tmdb:movie:604"),
            (
                "oshash:8e245d9679d31e12:1",
                "tmdb:episode:1:1:1,tmdb:episode:2:1:2",
            ),
            (
                "oshash:8e245d9679d31e12:1",
                "tmdb:episode:1:1:1,tmdb:episode:1:1:1",
            ),
            ("oshash:8e245d9679d31e12:1", ""),
        ] {
            assert_eq!(Record::parse(file, target), None, "{file} {target}");
        }
        assert!(
            Record::parse(
                "oshash:8e245d9679d31e12:1",
                "tmdb:episode:1:1:1,tmdb:episode:1:1:2"
            )
            .is_some()
        );
    }

    /// `tools/hash-dataset` counts the same votes: its tests read this file
    /// too.
    #[test]
    fn votes_are_those_of_the_builder() {
        let cases = include_str!("../../../../tools/hash-dataset/tests/votes.txt");
        let mut n = 0;
        for line in cases.lines().filter(|l| !l.starts_with('#')) {
            let mut p = line.split(' ');
            let r = Record::parse(p.next().unwrap(), p.next().unwrap()).unwrap();
            assert_eq!(r.vote(), p.next().unwrap(), "{line}");
            n += 1;
        }
        assert!(n >= 4);
    }
}
