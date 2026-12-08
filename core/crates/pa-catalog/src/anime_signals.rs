// SPDX-License-Identifier: MPL-2.0
//! «Похоже на аниме» (META-042): signals that a work recognised as a show
//! or a film is anime, so that the frame search (META-031, ADR-0105) may
//! look at it when the user has it on.
//!
//! The recogniser calls a work `anime` from its name and folder (a fansub
//! `[Group]`, a CRC, `- 03` numbering, an «Аниме» library root). A Russian
//! release keeps none of these: `Сериал S01E03 [AniLibria].mkv` in
//! «Сериалы», a «X Спецвыпуски» folder next to the show. Such a work stays a
//! show; when neither TMDB nor AniList knows its name, the frames would.
//!
//! Signals, from what the library already knows (no file is read, nothing
//! is sent):
//!
//! - **strong** — enough alone:
//!   - an anime dubbing team or fansub group in the parsed release group,
//!     in `[brackets]`, or (distinctive team names only) in any word of a
//!     path (a lexicon, `pa_recognition::parse::anime_group_in` and
//!     `is_anime_release_group`; never names of works);
//!   - a Japanese audio track (probed `audio_langs`);
//!   - most works in the folders around the work's folder are anime
//!     (`kind = anime` or an anime id);
//!   - the work's folder is a specials or OVA folder (`Specials`,
//!     «Спецвыпуски», `OVA`) next to an anime;
//! - **weak** — two are needed:
//!   - episodes of about 24 minutes ([`EPISODE_MS`]): many live-action
//!     sitcoms are that long too;
//!   - `OVA`/`OAD`/`ONA` in a folder name with no anime next to it.
//!
//! A work without signals sends no frames: trace.moe knows only anime.

use std::collections::HashMap;

use pa_library::rusqlite::{Connection, params};
use serde::Serialize;

use crate::Error;

/// Duration range of an anime TV episode (about 24 minutes).
pub const EPISODE_MS: std::ops::RangeInclusive<i64> = 20 * 60 * 1000..=30 * 60 * 1000;

/// Anime ids that make a neighbour work anime.
const ANIME_PROVIDERS: &str = "('anilist', 'mal', 'anidb', 'shikimori')";

/// One reason to think a work is anime.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(tag = "signal", rename_all = "snake_case")]
pub enum AnimeSignal {
    /// An anime-only dubbing team or fansub group, as written in the path.
    Group { name: String },
    /// A Japanese audio track.
    JapaneseAudio,
    /// Most works in the folders around it are anime.
    AnimeNeighbours,
    /// A specials or OVA folder next to an anime.
    SpecialsNextToAnime,
    /// Episodes of about 24 minutes (weak).
    EpisodeLength,
    /// `OVA`/`OAD`/`ONA` in a folder name (weak).
    OvaWord,
}

impl AnimeSignal {
    /// Whether the signal is enough alone.
    #[must_use]
    pub fn strong(&self) -> bool {
        !matches!(self, Self::EpisodeLength | Self::OvaWord)
    }
}

/// Whether `signals` make a work look like anime: one strong signal, or
/// two weak ones.
#[must_use]
pub fn looks_like_anime(signals: &[AnimeSignal]) -> bool {
    signals.iter().any(AnimeSignal::strong) || signals.iter().filter(|s| !s.strong()).count() >= 2
}

/// A file of the work, as the library knows it.
#[derive(Debug, Clone, Default)]
pub(crate) struct WorkFile {
    pub source_id: i64,
    pub path: String,
    pub duration_ms: Option<i64>,
    pub audio_langs: Vec<String>,
    /// Release group and dub studio the parser found.
    pub groups: Vec<String>,
}

fn is_japanese(code: &str) -> bool {
    matches!(
        code.trim().to_ascii_lowercase().as_str(),
        "jpn" | "ja" | "jp" | "japanese"
    )
}

/// `Season 1`, `Сезон 2`, `S03`, `2 сезон`.
fn is_season_folder(name: &str) -> bool {
    let lower = name.trim().to_lowercase();
    let rest = ["season", "сезон", "s"]
        .iter()
        .find_map(|p| lower.strip_prefix(p))
        .or_else(|| lower.strip_suffix("сезон"))
        .map(str::trim);
    rest.is_some_and(|r| !r.is_empty() && r.chars().all(|c| c.is_ascii_digit()))
}

/// The folder of a path (`""` at the root).
fn parent(path: &str) -> &str {
    path.rsplit_once('/').map_or("", |(d, _)| d)
}

fn last(dir: &str) -> &str {
    dir.rsplit_once('/').map_or(dir, |(_, n)| n)
}

/// The words of a folder name.
fn words(name: &str) -> Vec<&str> {
    name.split(|c: char| !c.is_alphanumeric())
        .filter(|w| !w.is_empty())
        .collect()
}

/// The folder that holds the work: the file's folder, or the one above a
/// season folder.
fn work_folder(path: &str) -> &str {
    let dir = parent(path);
    if is_season_folder(last(dir)) {
        parent(dir)
    } else {
        dir
    }
}

/// Lower-case words of a folder name.
fn lower_words(name: &str) -> Vec<String> {
    words(name).into_iter().map(str::to_lowercase).collect()
}

/// A specials or OVA folder: the words of the name with that word cut off
/// (the show it belongs to; empty for a bare `Specials`), or `None`.
fn specials_stem(name: &str) -> Option<Vec<String>> {
    let w = lower_words(name);
    let (lastw, rest) = w.split_last()?;
    pa_recognition::parse::is_specials_or_ova_word(lastw).then(|| rest.to_vec())
}

fn has_ova_word(path: &str) -> bool {
    let lower = path.to_lowercase();
    parent(&lower)
        .split('/')
        .flat_map(words)
        .any(|w| matches!(w, "ova" | "ovas" | "oad" | "oads" | "ona" | "onas"))
}

/// A work under a folder: (work id, is anime, top folder name under it).
type FolderWork = (i64, bool, String);

/// Works under the folders a run has looked at, by `(source, folder)`:
/// one frame-search run asks about many works of the same folders, and
/// each folder is read once (META-042).
#[derive(Debug, Default)]
pub(crate) struct FolderCache {
    works: HashMap<(i64, String), Vec<FolderWork>>,
}

impl FolderCache {
    /// Works under folder `dir` (no leading `/`; `""`: the source root) of
    /// source `source` other than `work`: (work, is anime, top folder name
    /// under `dir`).
    fn under(
        &mut self,
        conn: &Connection,
        source: i64,
        dir: &str,
        work: i64,
    ) -> Result<Vec<FolderWork>, Error> {
        let key = (source, dir.to_owned());
        if !self.works.contains_key(&key) {
            let found = works_under(conn, source, dir)?;
            self.works.insert(key.clone(), found);
        }
        Ok(self.works[&key]
            .iter()
            .filter(|(id, _, _)| *id != work)
            .cloned()
            .collect())
    }
}

/// Works under folder `dir` of source `source`: (work, is anime, top
/// folder name under `dir`). Paths are matched by range, with and without
/// a leading `/`, so the `files (source_id, path)` index serves it.
fn works_under(conn: &Connection, source: i64, dir: &str) -> Result<Vec<FolderWork>, Error> {
    let prefix = if dir.is_empty() {
        String::new()
    } else {
        format!("{dir}/")
    };
    let sql = format!(
        "SELECT w.id,
                w.kind = 'anime' OR EXISTS (SELECT 1 FROM external_ids x
                                             WHERE x.work_id = w.id
                                               AND x.provider IN {ANIME_PROVIDERS}),
                min(ltrim(f.path, '/'))
         FROM files f
         JOIN matches m ON m.file_id = f.id AND m.state <> 'rejected'
         JOIN works w ON w.id = m.work_id
         WHERE f.source_id = ?1 AND f.missing_since_ms IS NULL
           AND ((f.path >= ?2 AND f.path < ?2 || char(1114111))
                OR (f.path >= '/' || ?2 AND f.path < '/' || ?2 || char(1114111)))
         GROUP BY w.id"
    );
    let mut stmt = conn.prepare_cached(&sql)?;
    let rows = stmt.query_map(params![source, prefix], |r| {
        Ok((
            r.get::<_, i64>(0)?,
            r.get::<_, bool>(1)?,
            r.get::<_, String>(2)?,
        ))
    })?;
    let mut out = Vec::new();
    for row in rows {
        let (id, anime, path) = row?;
        let top = path
            .get(prefix.len()..)
            .unwrap_or_default()
            .split('/')
            .next()
            .unwrap_or_default()
            .to_owned();
        out.push((id, anime, top));
    }
    Ok(out)
}

/// The files of `work` the signals look at: present, not rejected.
pub(crate) fn work_files(conn: &Connection, work: i64) -> Result<Vec<WorkFile>, Error> {
    let mut stmt = conn.prepare(
        "SELECT DISTINCT f.id, f.source_id, f.path, f.duration_ms, f.audio_langs,
                json_extract(pr.hypotheses_json, '$[0].parsed.release_group'),
                json_extract(pr.hypotheses_json, '$[0].parsed.dub_studio')
         FROM matches m JOIN files f ON f.id = m.file_id
         LEFT JOIN parse_results pr ON pr.file_id = f.id
         WHERE m.work_id = ?1 AND m.state <> 'rejected' AND f.missing_since_ms IS NULL
         ORDER BY f.path, f.id",
    )?;
    let rows = stmt.query_map([work], |r| {
        let langs: Option<String> = r.get(4)?;
        let groups: Vec<String> = [r.get::<_, Option<String>>(5)?, r.get(6)?]
            .into_iter()
            .flatten()
            .collect();
        Ok(WorkFile {
            source_id: r.get(1)?,
            // Relative to the source root, without the leading `/`.
            path: r.get::<_, String>(2)?.trim_start_matches('/').to_owned(),
            duration_ms: r.get(3)?,
            audio_langs: langs
                .and_then(|l| serde_json::from_str(&l).ok())
                .unwrap_or_default(),
            groups,
        })
    })?;
    Ok(rows.collect::<Result<_, _>>()?)
}

/// What makes `work` look like anime (see the [module docs](self)); empty:
/// nothing does.
///
/// # Errors
///
/// Database errors.
pub fn work_signals(conn: &Connection, work: i64) -> Result<Vec<AnimeSignal>, Error> {
    work_signals_with(conn, work, &mut FolderCache::default())
}

/// [`work_signals`], with the folders read in this run.
pub(crate) fn work_signals_with(
    conn: &Connection,
    work: i64,
    cache: &mut FolderCache,
) -> Result<Vec<AnimeSignal>, Error> {
    let files = work_files(conn, work)?;
    let mut out: Vec<AnimeSignal> = Vec::new();
    let mut push = |s: AnimeSignal| {
        if !out.contains(&s) {
            out.push(s);
        }
    };
    if let Some(name) = files.iter().find_map(|f| {
        f.groups
            .iter()
            .find(|g| pa_recognition::parse::is_anime_release_group(g))
            .cloned()
            .or_else(|| pa_recognition::parse::anime_group_in(&f.path))
    }) {
        push(AnimeSignal::Group { name });
    }
    if files
        .iter()
        .any(|f| f.audio_langs.iter().any(|l| is_japanese(l)))
    {
        push(AnimeSignal::JapaneseAudio);
    }
    // Folders around: each folder once.
    let mut folders: Vec<(i64, &str)> = files
        .iter()
        .map(|f| (f.source_id, work_folder(&f.path)))
        .collect();
    folders.sort_unstable();
    folders.dedup();
    for (source, folder) in folders {
        let name = last(folder);
        if let Some(stem) = specials_stem(name)
            // A bare `Specials` at the library root is next to everything.
            && !(stem.is_empty() && parent(folder).is_empty())
        {
            // `X Спецвыпуски` next to `X (2020)`; a bare `Specials` inside
            // the show's folder: any anime there.
            let anime_next = cache
                .under(conn, source, parent(folder), work)?
                .iter()
                .any(|(_, anime, top)| *anime && lower_words(top).starts_with(&stem));
            if anime_next {
                push(AnimeSignal::SpecialsNextToAnime);
            }
        }
        // Neighbours: other works under the folder above the work's
        // folder; the library root is too wide to say anything.
        let around = parent(folder);
        if !around.is_empty() {
            let others = cache.under(conn, source, around, work)?;
            let anime = others.iter().filter(|(_, a, _)| *a).count();
            if anime > 0 && anime * 2 >= others.len() {
                push(AnimeSignal::AnimeNeighbours);
            }
        }
    }
    let durations: Vec<i64> = files.iter().filter_map(|f| f.duration_ms).collect();
    if !durations.is_empty()
        && durations.iter().filter(|d| EPISODE_MS.contains(d)).count() * 2 > durations.len()
    {
        push(AnimeSignal::EpisodeLength);
    }
    if files.iter().any(|f| has_ova_word(&f.path)) {
        push(AnimeSignal::OvaWord);
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn strong_alone_weak_in_pairs() {
        assert!(!looks_like_anime(&[]));
        assert!(looks_like_anime(&[AnimeSignal::JapaneseAudio]));
        assert!(!looks_like_anime(&[AnimeSignal::EpisodeLength]));
        assert!(looks_like_anime(&[
            AnimeSignal::EpisodeLength,
            AnimeSignal::OvaWord
        ]));
    }

    #[test]
    fn folders() {
        assert!(is_season_folder("Season 1"));
        assert!(is_season_folder("Сезон 2"));
        assert!(is_season_folder("2 сезон"));
        assert!(is_season_folder("S03"));
        assert!(!is_season_folder("Show"));
        assert!(!is_season_folder("Season"));
        assert_eq!(work_folder("A/Show/Season 1/e.mkv"), "A/Show");
        assert_eq!(work_folder("A/Show/e.mkv"), "A/Show");
        assert_eq!(work_folder("e.mkv"), "");
        assert_eq!(
            specials_stem("Some Show T Спецвыпуски"),
            Some(vec!["some".to_owned(), "show".to_owned(), "t".to_owned()])
        );
        assert_eq!(specials_stem("Specials"), Some(vec![]));
        assert_eq!(specials_stem("OVA"), Some(vec![]));
        assert_eq!(specials_stem("Some Show"), None);
        assert!(has_ova_word("Shows/Some Show OVA/01.mkv"));
        assert!(!has_ova_word("Shows/Nova/01.mkv"));
        assert!(is_japanese("jpn") && is_japanese("JA") && !is_japanese("rus"));
    }
}
