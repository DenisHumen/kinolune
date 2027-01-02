// SPDX-License-Identifier: MPL-2.0
//! TMDB episode numbers of anime from what their files say (META-015).
//!
//! The scan files an episode the way its name is written: `Shingeki no
//! Kyojin - 38` is "absolute 38", `Shingeki no Kyojin Season 3 Part 2 - 05`
//! is "season 3, episode 5" (the season of the title). Neither is a TMDB
//! position: TMDB has the 38th episode as S03E01 and the fifth episode of
//! the second cour as S03E17. When the metadata run has matched an anime
//! work to a TMDB series, [`series`] lays the series out with the episode
//! numbering module (`pa_recognition::numbering`):
//!
//! - the TMDB season sizes from the details response;
//! - with the Anime-Lists list downloaded on the device (META-008,
//!   META-029), the AniDB entries of the series with their TMDB season and
//!   offset; entry sizes come from the next entry of the season or the
//!   season's end.
//!
//! [`renumber`] reads every file name of the work through that layout
//! (`Series::read_parsed`: the entry the title names, a running count, an
//! explicit season) and [`apply`] points the file's match at the episode
//! rows with the TMDB numbers (the running count kept as
//! `absolute_number`), so TMDB titles, stills and the AniDB order (META-029)
//! reach the right episodes. Explicit `SxxEyy` names of the series stay as
//! they are, unless the seasons of the release and of TMDB are cut
//! differently. Every anime is renumbered, also one the scan filed as a show
//! (BUG-414); other shows are not. What the list does not say,
//! anime-offline-database on the device may (`crate::sequels`).

use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};

use pa_anime_mappings::MappingIndex;
use pa_library::rusqlite::{OptionalExtension, Transaction, params};
use pa_metadata::tmdb::Details;
use pa_recognition::numbering::{
    Canonical, EpisodeGroup, Placement, Projections, SeasonEpisode, Series, Written,
};
use pa_recognition::parse::{ParsedName, parse};
use pa_recognition::title::TitleKey;
use pa_recognition::title::variants::clean_query;

use crate::Error;
use crate::sequels::{Place, Sequels};

/// SQL condition (on `matches AS m`) of a match a newer scorer or the
/// renumbering may decide again: automatic and not confirmed (`auto`,
/// `auto_review`; never `user_confirmed` or `user_set`), and not under a
/// user folder rule of its source (`folder_rules`, META-017). The rule of a
/// film is about its own files, which are `user_set`: the films and shows
/// beside it in the folder are decided as ever (BUG-940).
macro_rules! recomputable {
    () => {
        "(m.state IN ('auto', 'auto_review') AND NOT EXISTS (
            SELECT 1 FROM files rf JOIN folder_rules fr ON fr.source_id = rf.source_id
                JOIN works rw ON rw.id = fr.work_id AND rw.kind <> 'movie'
            WHERE rf.id = m.file_id
              AND (trim(fr.path_prefix, '/') = ''
                   OR ltrim(rf.path, '/') = trim(fr.path_prefix, '/')
                   OR substr(ltrim(rf.path, '/'), 1, length(trim(fr.path_prefix, '/')) + 1)
                      = trim(fr.path_prefix, '/') || '/')))"
    };
}
pub(crate) use recomputable;

/// The episodes of one file of a work in every order the series has data
/// for.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Renumbered {
    /// `files.id`.
    pub file_id: i64,
    /// One per episode of the file, in file order; each has a TMDB position.
    pub episodes: Vec<Projections>,
    /// The season the name was read in as written (`S02E05`, a sequel
    /// number, `Season 2/`), `None` when the episodes were counted from an
    /// AniDB entry or as a running count (`Series::written_season`).
    pub read_season: Option<u32>,
}

/// What [`renumber_files`] decided about the files of a work.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Renumbering {
    /// Files with a TMDB position for every episode.
    pub files: Vec<Renumbered>,
    /// Files (`files.id`) of a sequel written as season 1 that has no place
    /// in the series: a question, never versions of season 1 (BUG-414).
    pub unplaced: Vec<i64>,
    /// Season → its last episode, where anime-offline-database counts more
    /// episodes than TMDB has: those are no question (BUG-414).
    pub known: BTreeMap<u32, u32>,
    /// `files.id` → whether the title of the file is a name of the series
    /// ([`flag_title_collisions`]); one entry per file (BUG-414).
    pub named: BTreeMap<i64, bool>,
}

/// A file whose season the renumbering read differently from the scan
/// (BUG-075): it keeps the scan's episodes and goes to the review inbox.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SeasonConflict {
    /// `matches.id`.
    pub match_id: i64,
    /// The season the scan gave the file (`matches.features_json`).
    pub scan: u32,
    /// The season the renumbering read in its name.
    pub name: u32,
}

/// The layout of TMDB TV series `tmdb`: season sizes `(season, regular
/// episodes)` and, from `mappings`, its AniDB entries.
#[must_use]
pub fn series(
    tmdb: u32,
    seasons: impl IntoIterator<Item = (u32, u32)>,
    mappings: Option<&MappingIndex>,
) -> Series {
    series_with(tmdb, seasons, mappings, None)
}

/// [`series`] whose AniDB entries also take their episode counts and
/// titles (romaji, English, Russian synonyms) from anime-offline-database
/// on the device (META-030). Counts inferred from the TMDB layout fill only
/// what the database does not know.
#[must_use]
pub fn series_with(
    tmdb: u32,
    seasons: impl IntoIterator<Item = (u32, u32)>,
    mappings: Option<&MappingIndex>,
    anime: Option<&crate::AnimeTitles>,
) -> Series {
    let mut s = mappings
        .and_then(|m| Series::from_mappings(m, Some(tmdb), None))
        .unwrap_or_default();
    s.tmdb = Some(tmdb);
    s.tmdb_seasons = seasons
        .into_iter()
        .filter(|&(season, count)| season >= 1 && count > 0)
        .collect();
    if let Some(anime) = anime {
        let ids: Vec<u32> = s.entries.iter().map(|e| e.anidb).collect();
        for id in ids {
            if let Some(e) = anime.entry(id) {
                s.fill(id, e.episodes, std::iter::once(&e.title).chain(&e.synonyms));
            }
        }
    }
    s.infer_counts();
    s
}

/// [`series`] of a TMDB TV details response.
#[must_use]
pub fn series_of_details(details: &Details, mappings: Option<&MappingIndex>) -> Option<Series> {
    series_of_details_with(details, mappings, None)
}

/// [`series_with`] of a TMDB TV details response.
#[must_use]
pub fn series_of_details_with(
    details: &Details,
    mappings: Option<&MappingIndex>,
    anime: Option<&crate::AnimeTitles>,
) -> Option<Series> {
    let tmdb = u32::try_from(details.id).ok()?;
    let mut s = series_with(
        tmdb,
        details
            .seasons
            .iter()
            .map(|s| (s.season_number, s.episode_count)),
        mappings,
        anime,
    );
    s.tmdb_years = details
        .seasons
        .iter()
        .filter(|s| s.season_number >= 1)
        .filter_map(|s| {
            let year = s.air_date.as_deref()?.get(..4)?.parse().ok()?;
            Some((s.season_number, year))
        })
        .collect();
    s.names = [&details.title, &details.original_title]
        .into_iter()
        .flatten()
        .cloned()
        .collect();
    Some(s)
}

/// A TMDB episode group as a layout: position = season of the group, 0 for
/// its specials (a group without them starts at its first season).
fn group_layout(g: &pa_metadata::tmdb::EpisodeGroup) -> EpisodeGroup {
    let mut parts: Vec<_> = g.groups.iter().collect();
    parts.sort_by_key(|p| p.order);
    let mut seasons: Vec<Vec<SeasonEpisode>> = Vec::with_capacity(parts.len() + 1);
    for (i, part) in parts.iter().enumerate() {
        let mut eps: Vec<_> = part.episodes.iter().collect();
        eps.sort_by_key(|e| e.order);
        let specials = !eps.is_empty() && eps.iter().all(|e| e.season_number == 0);
        if i == 0 && !specials {
            seasons.push(Vec::new());
        }
        seasons.push(
            eps.iter()
                .map(|e| SeasonEpisode::new(e.season_number, e.episode_number))
                .collect(),
        );
    }
    EpisodeGroup {
        id: g.id.clone(),
        name: g.name.clone(),
        seasons,
    }
}

/// Whether some of `files` is written in a season TMDB does not have and
/// the AniDB entries cannot place: the TMDB episode groups may know it
/// (META-039). Asked before they are fetched, as they cost requests.
#[must_use]
pub fn wants_groups(series: &Series, files: &[(i64, String)]) -> bool {
    files.iter().any(|(_, path)| {
        let parsed = named_season(parse(path).best().parsed.clone());
        parsed.season.is_some_and(|s| {
            series.lacks_season(s)
                && parsed.episodes.iter().any(|e| {
                    series.entries.is_empty()
                        || series
                            .resolve(Written::Season(SeasonEpisode::new(s, e.number)))
                            .is_none()
                })
        })
    })
}

/// Adds the TMDB episode group `g` to `series`.
pub fn add_group(series: &mut Series, g: &pa_metadata::tmdb::EpisodeGroup) {
    series.groups.push(group_layout(g));
}

/// BUG-075: the sequel number is the season, as the scan reads it
/// (`Title 2 - S01E05` is season 2, META-032); without this the written
/// `S01` folded sequels into season 1. Only over a written season 1:
/// `… 2nd Season Part 2 - S02E02` names its season and part already, its
/// last `2` is no sequel number.
fn named_season(mut parsed: ParsedName) -> ParsedName {
    if parsed.season == Some(1)
        && let Some(title) = parsed.title.clone()
        && let Some((base, season)) = crate::recognize::sequel_season(&title, &parsed)
    {
        parsed.title = Some(base);
        parsed.season = Some(season);
    }
    parsed
}

/// The seasons of the files as one long season (META-038): a release cut
/// into seasons 1…k whose folders are complete (`1-12`, `1-12`) and together
/// are exactly the one season TMDB has (24). `None` in every other case.
fn cut_season(series: &Series, files: &[(i64, ParsedName)]) -> Option<EpisodeGroup> {
    let mut sizes = series.tmdb_seasons.iter();
    let (&season, &count) = sizes.next()?;
    if season != 1 || sizes.next().is_some() {
        return None;
    }
    let mut written: BTreeMap<u32, BTreeSet<u32>> = BTreeMap::new();
    for (_, p) in files {
        let Some(s) = p.season.filter(|&s| s >= 1) else {
            continue;
        };
        let set = written.entry(s).or_default();
        set.extend(p.episodes.iter().map(|e| e.number));
    }
    if written.len() < 2 {
        return None;
    }
    let mut seasons = vec![Vec::new()];
    let mut next = 1;
    for (i, (&s, eps)) in written.iter().enumerate() {
        let size = u32::try_from(eps.len()).ok()?;
        if usize::try_from(s).ok()? != i + 1 || !eps.iter().copied().eq(1..=size) {
            return None;
        }
        seasons.push(
            (next..next + size)
                .map(|e| SeasonEpisode::new(1, e))
                .collect(),
        );
        next += size;
    }
    (next - 1 == count).then(|| EpisodeGroup {
        id: "files".to_owned(),
        name: String::new(),
        seasons,
    })
}

/// What the rest of the name says about the season of a file written
/// `S01` or without a season, checked against the series (META-038,
/// META-039); `None` when nothing does.
fn evident_season(series: &Series, parsed: &ParsedName) -> Option<(Option<String>, u32)> {
    if parsed.season.is_some_and(|s| s != 1) || !parsed.absolute.is_empty() {
        return None;
    }
    let fits = |season: u32| {
        let size = series.tmdb_seasons.get(&season).copied().unwrap_or(0);
        !parsed.episodes.is_empty() && parsed.episodes.iter().all(|e| e.number <= size)
    };
    // `Title III - S01E05`: a sequel only when the series has a season 3.
    if parsed.season == Some(1)
        && let Some(title) = parsed.title.as_deref()
        && let Some((base, last)) = title.trim().rsplit_once(' ')
        && last.chars().all(|c| matches!(c, 'I' | 'V' | 'X'))
        && let Some(season) = TitleKey::new(title).season.filter(|&s| s >= 2)
        && !is_name(series, title)
        && fits(season)
    {
        return Some((Some(base.to_owned()), season));
    }
    // `Title (2013)/… S01E05`: the season that began that year.
    let season = series.season_of_year(i32::from(parsed.year?))?;
    fits(season).then(|| (parsed.title.clone(), season))
}

/// Whether `title` is a name of the whole series.
fn is_name(series: &Series, title: &str) -> bool {
    let key = TitleKey::new(title).loose;
    series.names.iter().any(|n| TitleKey::new(n).loose == key)
}

/// TMDB positions of the files `(file id, relative path)` of an anime work
/// known by `titles` (local titles first). A file is left out when any of
/// its episodes has no TMDB position (no layout data, a `.5` episode, an
/// extra).
#[must_use]
pub fn renumber(series: &Series, files: &[(i64, String)], titles: &[String]) -> Vec<Renumbered> {
    renumber_with(series, files, titles, None)
}

/// [`renumber`] that falls back to the AniDB entry `anidb` (the work
/// recognised by the local anime-offline-database, META-030) when none of
/// the work's titles names an entry of the series.
#[must_use]
pub fn renumber_with(
    series: &Series,
    files: &[(i64, String)],
    titles: &[String],
    anidb: Option<u32>,
) -> Vec<Renumbered> {
    renumber_files(series, files, titles, anidb, None).files
}

/// The release numbers the seasons of TMDB in one run, `S01E01…S01E24` for
/// two seasons of 12 (BUG-414): all files are written in season 1, every
/// number after its end is there, and the last one is exactly the end of a
/// later season. One file more (an OVA numbered 13) is not that.
fn runs_on(series: &Series, files: &[(i64, ParsedName)], known: &BTreeMap<u32, u32>) -> bool {
    let Some(&first) = series.tmdb_seasons.get(&1) else {
        return false;
    };
    let mut written: BTreeSet<u32> = BTreeSet::new();
    for (_, p) in files {
        match p.season {
            Some(1) => written.extend(p.episodes.iter().map(|e| e.number)),
            Some(s) if s > 1 => return false,
            _ => {}
        }
    }
    let Some(&last) = written.last() else {
        return false;
    };
    let mut end = 0;
    let ends_a_season = series
        .tmdb_seasons
        .iter()
        .enumerate()
        .take_while(|&(i, (&s, _))| usize::try_from(s).is_ok_and(|s| s == i + 1))
        .any(|(_, (_, &n))| {
            end += n;
            end == last
        });
    last > first
        && ends_a_season
        && known.get(&1).is_none_or(|&n| n < last)
        && (first + 1..=last).all(|n| written.contains(&n))
}

/// `title` as a name of a series: without what the release adds to it — the
/// voice-over, the quality, `Season 1`, `TV-1` (BUG-414). `Show OVA`, `Show
/// Movie` and `Show 2` keep their words: they are other works.
fn series_title(title: &str) -> String {
    let clean = clean_query(title);
    let f = &clean.features;
    let other_work = f.specials || f.ova || f.film || f.part.is_some();
    let key = TitleKey::new(if other_work { title } else { &clean.title });
    let first = (key.season.is_some() || key.part.is_some())
        && key.season.is_none_or(|s| s == 1)
        && key.part.is_none_or(|p| p == 1)
        && key.year.is_none()
        && !key.loose.split(' ').any(|w| w == "final");
    let name = if first { key.base } else { key.loose };
    match name.strip_suffix(" tv") {
        Some(rest) => rest.to_owned(),
        None => name,
    }
}

/// How a sequel in a folder of its own goes on with the count of its series
/// instead of beginning at 1 (BUG-414).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum RunsOn {
    /// `S01E13…E24` of the second half of season 1: the TMDB numbers of that
    /// season.
    Season(u32),
    /// The running count over all seasons.
    Series,
    /// Both readings fit and differ.
    Unclear,
}

/// Whether the `numbers` of one folder go on with the count of the series:
/// some are past the episodes of the entry the folder is named after, and
/// all of them stand in its place `(season, offset, episodes)` or after it
/// when counted from before. Numbers that all fit the entry are its own.
fn sequel_runs_on(
    series: &Series,
    known: &BTreeMap<u32, u32>,
    (season, offset, episodes): (u32, u32, Option<u32>),
    numbers: &BTreeSet<u32>,
) -> Option<RunsOn> {
    let size = *series.tmdb_seasons.get(&season)?;
    let size = known.get(&season).copied().unwrap_or(0).max(size);
    let own = episodes
        .filter(|&n| n > 0)
        .unwrap_or_else(|| size.saturating_sub(offset));
    if *numbers.last()? <= own {
        return None;
    }
    let before = (1..season)
        .map(|s| series.tmdb_seasons.get(&s).copied())
        .sum::<Option<u32>>();
    let total: u32 = series.tmdb_seasons.range(1..).map(|(_, n)| n).sum();
    let (&first, &last) = (numbers.first()?, numbers.last()?);
    let in_season = first > offset && last <= size;
    let in_series = before.is_some_and(|b| first > b + offset && last <= total);
    // An episode more than TMDB has asks alone ([`flag_beyond_provider`]).
    let past = offset > 0
        && (offset + 1..=size).contains(&first)
        && series.tmdb_seasons.last_key_value().map(|(&s, _)| s) == Some(season);
    match (in_season, in_series) {
        (true, true) if before != Some(0) => Some(RunsOn::Unclear),
        (true, _) => Some(RunsOn::Season(season)),
        (false, true) => Some(RunsOn::Series),
        (false, false) => past.then_some(RunsOn::Season(season)),
    }
}

/// [`renumber_with`] that also asks anime-offline-database `anime` where a
/// sequel, a second season or an episode TMDB lacks belongs when the
/// Anime-Lists list does not say it (BUG-414, `crate::sequels`).
#[must_use]
#[allow(clippy::too_many_lines)]
pub fn renumber_files(
    series: &Series,
    files: &[(i64, String)],
    titles: &[String],
    anidb: Option<u32>,
    anime: Option<&crate::AnimeTitles>,
) -> Renumbering {
    let hint = titles
        .iter()
        .find_map(|t| series.entry_named(t))
        .or_else(|| anidb.and_then(|a| series.entry(a)));
    let folders: HashMap<i64, &str> = files
        .iter()
        .map(|(id, path)| (*id, path.rsplit_once('/').map_or("", |(d, _)| d)))
        .collect();
    let files: Vec<(i64, ParsedName)> = files
        .iter()
        .map(|(id, path)| (*id, named_season(parse(path).best().parsed.clone())))
        .collect();
    let sequels = anime.map(|a| Sequels::new(series, a, titles));
    let known = sequels.as_ref().map(Sequels::past_tmdb).unwrap_or_default();
    // TMDB seasons alone: what a running count over them means.
    let bare = Series {
        entries: Vec::new(),
        groups: Vec::new(),
        ..series.clone()
    };
    let own_entry = |t: &str| {
        series
            .entry_named(t)
            .or_else(|| series.entry_suffixed(t, titles))
    };
    // The names of the series: TMDB's, and those of the entry it begins with.
    let names: HashSet<String> = series
        .names
        .iter()
        .chain(
            series
                .entries
                .iter()
                .filter(|e| {
                    let start = Placement::Season {
                        season: 1,
                        offset: 0,
                    };
                    e.tmdb == Some(start)
                })
                .flat_map(|e| &e.titles),
        )
        .map(String::as_str)
        .chain(sequels.iter().flat_map(Sequels::first_names))
        .map(series_title)
        .collect();
    let named = files
        .iter()
        .map(|(id, p)| {
            let title = p.title.as_deref();
            (*id, title.is_none_or(|t| names.contains(&series_title(t))))
        })
        .collect();
    // Numbered from its own start: `S01` of a sequel, or its bare `- 05`,
    // is not the series' first season.
    let own_start = |p: &ParsedName| {
        p.season.is_none_or(|s| s == 1) && !(p.episodes.is_empty() && p.absolute.is_empty())
    };
    // The numbers of every folder under one title.
    let mut counts: HashMap<(&str, &str), BTreeSet<u32>> = HashMap::new();
    for (id, p) in files.iter().filter(|(_, p)| own_start(p)) {
        if let Some(title) = p.title.as_deref() {
            let numbers = if p.absolute.is_empty() {
                &p.episodes
            } else {
                &p.absolute
            };
            counts
                .entry((folders[id], title))
                .or_default()
                .extend(numbers.iter().map(|n| n.number));
        }
    }
    // The place of every title the list has no entry for, asked once.
    let mut places: HashMap<String, Option<Place>> = HashMap::new();
    if let Some(sequels) = &sequels {
        for title in files.iter().filter_map(|(_, p)| p.title.as_deref()) {
            if !places.contains_key(title) {
                let place = own_entry(title)
                    .is_none()
                    .then(|| sequels.place(title))
                    .flatten();
                places.insert(title.to_owned(), place);
            }
        }
    }
    let place_of = |id: i64, p: &ParsedName| {
        let title = p.title.as_deref()?;
        let place = places.get(title).copied().flatten()?;
        // Every number is past the episodes of its entry: it is the count of
        // the series, read as written.
        let first = counts.get(&(folders[&id], title)).and_then(BTreeSet::first);
        match (place, first) {
            (Place::Unknown { episodes: Some(n) }, Some(&first)) if first > n => None,
            _ => Some(place),
        }
    };
    let main: Vec<(i64, ParsedName)> = files
        .iter()
        .filter(|(id, p)| {
            place_of(*id, p).is_none()
                && p.title
                    .as_deref()
                    .and_then(own_entry)
                    .is_none_or(|e| starts_series(series, e))
        })
        .cloned()
        .collect();
    let running = runs_on(series, &main, &known);
    let mut cut;
    let series = match cut_season(series, &files).filter(|_| series.groups.is_empty()) {
        Some(g) => {
            cut = series.clone();
            cut.groups.push(g);
            &cut
        }
        None => series,
    };
    let mut out = Renumbering {
        known,
        named,
        ..Default::default()
    };
    for (id, parsed) in &files {
        let (id, mut parsed) = (*id, parsed.clone());
        let own = parsed.title.as_deref().and_then(|t| {
            series
                .entry_named(t)
                .or_else(|| series.entry_suffixed(t, titles))
        });
        let numbers = if parsed.absolute.is_empty() {
            &parsed.episodes
        } else {
            &parsed.absolute
        };
        let own_start = own_start(&parsed);
        let place = place_of(id, &parsed).filter(|_| own_start);
        let sequel = place.is_some() || own.is_some_and(|e| !starts_series(series, e));
        let counted = |to: &dyn Fn(u32) -> Option<SeasonEpisode>| -> Vec<Projections> {
            let at: Option<Vec<Projections>> = numbers
                .iter()
                .map(|n| {
                    let at = to(n.number).filter(|_| n.fraction.is_none())?;
                    Some(bare.project(Canonical::Tmdb(at)))
                })
                .collect();
            at.unwrap_or_default()
        };
        let is_main = own.is_none_or(|e| starts_series(series, e));
        // `S02E01` nothing else places: neither the list nor a TMDB order.
        let astray = parsed.season == Some(2)
            && is_main
            && series.lacks_season(2)
            && parsed.episodes.first().is_some_and(|n| {
                let written = SeasonEpisode::new(2, n.number);
                series
                    .resolve(Written::Season(written))
                    .is_none_or(|c| c == Canonical::Tmdb(written))
            });
        let second = astray
            .then(|| sequels.as_ref()?.second_season(parsed.title.as_deref()))
            .flatten();
        let stands = match place {
            Some(Place::At {
                season,
                offset,
                episodes,
            }) => Some((season, offset, Some(episodes))),
            Some(Place::Unknown { .. }) => None,
            None => own
                .filter(|&e| own_start && !starts_series(series, e))
                .and_then(|e| match series.entries[e].tmdb? {
                    Placement::Season { season, offset } if season >= 1 => Some((
                        season,
                        u32::try_from(offset).ok()?,
                        series.entries[e].episodes,
                    )),
                    _ => None,
                }),
        };
        let on = stands.and_then(|at| {
            let title = parsed.title.as_deref()?;
            sequel_runs_on(series, &out.known, at, counts.get(&(folders[&id], title))?)
        });
        let decided = if let Some(on) = on {
            Some(counted(&|n| match on {
                RunsOn::Season(season) => Some(SeasonEpisode::new(season, n)),
                RunsOn::Series => tmdb_absolute(&bare, n),
                RunsOn::Unclear => None,
            }))
        } else if let Some(place) = place {
            let found = counted(&|n| place.episode(n));
            // `Show Subtitle - 26` may go on with the count of the series.
            let goes_on = found.is_empty()
                && parsed.season.is_none()
                && matches!(place, Place::At { episodes, .. }
                    if numbers.iter().all(|n| n.number > episodes));
            (!goes_on).then_some(found)
        } else if let Some(second) = second {
            Some(counted(&|n| second.episode(n))).filter(|e| !e.is_empty())
        } else if running && is_main && parsed.season == Some(1) {
            Some(counted(&|n| tmdb_absolute(&bare, n)))
        } else {
            None
        };
        if let Some(episodes) = decided {
            if episodes.is_empty() {
                out.unplaced.push(id);
            } else {
                out.files.push(Renumbered {
                    file_id: id,
                    episodes,
                    read_season: None,
                });
            }
            continue;
        }
        let mut evident = false;
        if let Some(e) = own {
            // `Railgun S - S01E05`: the release numbers the entry it
            // names from 1, its `S01` is not the series' first season.
            if parsed.season == Some(1) && !starts_series(series, e) {
                parsed.season = None;
            }
        } else if let Some((title, season)) = evident_season(series, &parsed) {
            parsed.title = title;
            parsed.season = Some(season);
            evident = true;
        } else if let Some(t) = parsed.title.as_deref()
            && is_name(series, t)
            && TitleKey::new(t)
                .season
                .is_some_and(|s| series.lacks_season(s))
        {
            // `Title III - 02` where «Title III» is the whole series.
            parsed.title = None;
        }
        let key = parsed.title.as_deref().map(TitleKey::new);
        // A title with its own season or part (`Haikyu!! Season 2`) is
        // not the entry another title of the work names (`Haikyu!!`).
        let qualified = key.is_some_and(|k| k.season.is_some() || k.part.is_some());
        let used = own.or(hint.filter(|_| !qualified));
        let episodes = series.read_parsed(&parsed, used);
        // A season read off the year or a roman numeral is checked against
        // TMDB already: no question to the user.
        let read_season = series.written_season(&parsed, used).filter(|_| !evident);
        // Season 0 only for an entry TMDB files as specials (an OVA
        // known by its AniDB entry, ADR-0227); a guessed special is not.
        let specials = used
            .and_then(|e| series.entries.get(e))
            .is_some_and(|e| matches!(e.tmdb, Some(Placement::Season { season: 0, .. })));
        let placed = !episodes.is_empty()
            && episodes.iter().all(|p| {
                p.tmdb
                    .is_some_and(|t| (t.season >= 1 || specials) && t.episode >= 1)
            });
        if placed {
            out.files.push(Renumbered {
                file_id: id,
                episodes,
                read_season,
            });
        } else if sequel && own_start {
            out.unplaced.push(id);
        }
    }
    out
}

/// The TMDB episode of the running count `n`; `bare` is a layout without
/// AniDB entries.
fn tmdb_absolute(bare: &Series, n: u32) -> Option<SeasonEpisode> {
    match bare.resolve(Written::Absolute(n))? {
        Canonical::Tmdb(t) => Some(t),
        Canonical::Anidb { .. } => None,
    }
}

/// Whether entry `e` is the one the series begins with, or one the list
/// gives no TMDB place: its `S01` is the series' first season.
fn starts_series(series: &Series, e: usize) -> bool {
    matches!(
        series.entries[e].tmdb,
        None | Some(Placement::Season {
            season: 1,
            offset: 0
        })
    )
}

/// Splits the renumbered files of `work` into the ones to move and the
/// ones whose name the renumbering read in another season than the scan
/// gave the file (BUG-075: the scan said S2 — a sequel number, a `season`
/// folder, the numbering of the folder — and the renumbering S1). Those
/// are not moved silently: they keep the scan's episodes and
/// [`flag_conflicts`] sends them to the review inbox. Only files whose
/// scan season is known (recorded since BUG-075) and whose name the
/// renumbering read in a season as written are compared: an entry offset
/// or a running count placing a file in another TMDB season is the layout,
/// not a conflict.
pub(crate) fn season_conflicts(
    tx: &Transaction<'_>,
    work: i64,
    renumbered: &[Renumbered],
) -> Result<(Vec<Renumbered>, Vec<SeasonConflict>), Error> {
    let mut keep = Vec::with_capacity(renumbered.len());
    let mut conflicts = Vec::new();
    for r in renumbered {
        let mut conflict = None;
        if let Some(name) = r.read_season {
            let found: Option<(i64, Option<i64>)> = tx
                .query_row(
                    concat!(
                        "SELECT m.id, CASE WHEN json_valid(m.features_json)
                                THEN json_extract(m.features_json, '$.scan_season') END
                         FROM matches m WHERE m.file_id = ?1 AND m.work_id = ?2 AND ",
                        recomputable!(),
                        " ORDER BY m.id DESC LIMIT 1"
                    ),
                    params![r.file_id, work],
                    |row| Ok((row.get(0)?, row.get(1)?)),
                )
                .optional()?;
            if let Some((match_id, Some(scan))) = found
                && let Ok(scan) = u32::try_from(scan)
                && scan != name
            {
                conflict = Some(SeasonConflict {
                    match_id,
                    scan,
                    name,
                });
            }
        }
        match conflict {
            Some(c) => conflicts.push(c),
            None => keep.push(r.clone()),
        }
    }
    Ok((keep, conflicts))
}

/// Marks the matches of [`season_conflicts`] `auto_review` with both
/// seasons in their explanation (`signals.scan_season`, `signals.name_season`): the reason
/// the inbox shows. Runs after the scorer wrote its decision, which would
/// otherwise overwrite it. Returns the number of matches flagged.
pub(crate) fn flag_conflicts(
    tx: &Transaction<'_>,
    conflicts: &[SeasonConflict],
    now: i64,
) -> Result<usize, Error> {
    let mut n = 0;
    for c in conflicts {
        n += tx.execute(
            concat!(
                "UPDATE matches AS m SET state = 'auto_review',
                     explanation_json = json_set(
                         CASE WHEN json_valid(m.explanation_json) THEN m.explanation_json
                              ELSE '{}' END,
                         '$.signals', json_patch(
                             CASE WHEN json_valid(m.explanation_json)
                                   AND json_type(m.explanation_json, '$.signals') = 'object'
                                  THEN json_extract(m.explanation_json, '$.signals')
                                  ELSE '{}' END,
                             json_object('scan_season', ?2, 'name_season', ?3))),
                     updated_at_ms = ?4
                 WHERE m.id = ?1 AND ",
                recomputable!()
            ),
            params![c.match_id, c.scan, c.name, now],
        )?;
    }
    if n > 0 {
        tracing::info!(
            target: "pa_catalog::metadata",
            files = n,
            "scan and renumbering read different seasons: sent to review"
        );
    }
    Ok(n)
}

/// META-038, a layout self-check: files the scan placed in different
/// seasons (`features_json.scan_season`) that landed on one episode of
/// `work` are not versions of it — one of the seasons is laid out wrong.
/// Their automatic matches go to review with `signals.season_collision`
/// (the seasons the scan read) instead of standing as versions. Returns the
/// number of matches flagged.
pub(crate) fn flag_season_collisions(
    tx: &Transaction<'_>,
    work: i64,
    now: i64,
) -> Result<usize, Error> {
    let n = tx.execute(
        concat!(
            "WITH scanned AS (
                 SELECT me.episode_id, m.id AS match_id,
                        CASE WHEN json_valid(m.features_json)
                             THEN json_extract(m.features_json, '$.scan_season') END AS season
                 FROM matches m JOIN match_episodes me ON me.match_id = m.id
                 WHERE m.work_id = ?1 AND ",
            recomputable!(),
            "),
             collided AS (
                 SELECT episode_id, group_concat(DISTINCT season) AS seasons
                 FROM scanned WHERE season IS NOT NULL
                 GROUP BY episode_id HAVING count(DISTINCT season) > 1)
             UPDATE matches AS m SET state = 'auto_review',
                 explanation_json = json_set(
                     CASE WHEN json_valid(m.explanation_json) THEN m.explanation_json
                          ELSE '{}' END,
                     '$.signals', json_patch(
                         CASE WHEN json_valid(m.explanation_json)
                               AND json_type(m.explanation_json, '$.signals') = 'object'
                              THEN json_extract(m.explanation_json, '$.signals')
                              ELSE '{}' END,
                         json_object('season_collision',
                             (SELECT c.seasons FROM scanned s
                              JOIN collided c ON c.episode_id = s.episode_id
                              WHERE s.match_id = m.id LIMIT 1)))),
                 updated_at_ms = ?2
             WHERE m.state = 'auto' AND m.id IN (
                 SELECT s.match_id FROM scanned s JOIN collided c ON c.episode_id = s.episode_id)"
        ),
        params![work, now],
    )?;
    if n > 0 {
        tracing::info!(
            target: "pa_catalog::metadata",
            work,
            files = n,
            "files of different seasons on one episode: sent to review"
        );
    }
    Ok(n)
}

/// Marks the matches of `work` whose every episode without a provider's row
/// is one anime-offline-database counts (`known`: season → its last episode,
/// [`Renumbering::known`]): `features_json.known_episode`, read by
/// [`flag_beyond_provider`], also when no provider is at hand (BUG-414).
pub(crate) fn mark_known(
    tx: &Transaction<'_>,
    work: i64,
    known: &BTreeMap<u32, u32>,
) -> Result<(), Error> {
    if known.is_empty() {
        return Ok(());
    }
    tx.execute(
        "UPDATE matches AS m SET features_json = json_set(
                 CASE WHEN json_valid(m.features_json) THEN m.features_json ELSE '{}' END,
                 '$.known_episode', (
                     SELECT min(ifnull(e.episode_number, 0) <= ifnull(
                                (SELECT k.value FROM json_each(?2) k
                                 WHERE k.key = CAST(e.season_number AS TEXT)), -1))
                     FROM match_episodes me JOIN episodes e ON e.id = me.episode_id
                     WHERE me.match_id = m.id AND e.canonical_ref IS NULL
                       AND e.episode_type = 'regular'))
         WHERE m.work_id = ?1
           AND EXISTS (SELECT 1 FROM match_episodes me JOIN episodes e ON e.id = me.episode_id
                       WHERE me.match_id = m.id AND e.canonical_ref IS NULL
                         AND e.episode_type = 'regular')",
        params![work, serde_json::json!(known).to_string()],
    )?;
    Ok(())
}

/// META-038, a second layout self-check: a file of `work` whose episode the
/// providers do not have (no `canonical_ref`, e.g. episode 25 of a 24-episode
/// season, or a season 2 TMDB does not list) while the providers list other
/// episodes of the work — the layout went past the provider's seasons. Its
/// automatic match goes to review with `signals.beyond_provider` = `SxEy`.
/// Not when anime-offline-database counts that episode ([`mark_known`],
/// BUG-414): TMDB lacks it, the series does not.
/// Returns the number of matches flagged.
pub(crate) fn flag_beyond_provider(
    tx: &Transaction<'_>,
    work: i64,
    now: i64,
) -> Result<usize, Error> {
    let n = tx.execute(
        concat!(
            "UPDATE matches AS m SET state = 'auto_review',
                 explanation_json = json_set(
                     CASE WHEN json_valid(m.explanation_json) THEN m.explanation_json
                          ELSE '{}' END,
                     '$.signals', json_patch(
                         CASE WHEN json_valid(m.explanation_json)
                               AND json_type(m.explanation_json, '$.signals') = 'object'
                              THEN json_extract(m.explanation_json, '$.signals')
                              ELSE '{}' END,
                         json_object('beyond_provider',
                             (SELECT 'S' || ifnull(e.season_number, '?') || 'E'
                                     || ifnull(e.episode_number, '?')
                              FROM match_episodes me JOIN episodes e ON e.id = me.episode_id
                              WHERE me.match_id = m.id AND e.canonical_ref IS NULL LIMIT 1)))),
                 updated_at_ms = ?2
             WHERE m.work_id = ?1 AND m.state = 'auto' AND ",
            recomputable!(),
            " AND EXISTS (SELECT 1 FROM match_episodes me JOIN episodes e ON e.id = me.episode_id
                          WHERE me.match_id = m.id AND e.canonical_ref IS NULL
                            AND e.episode_type = 'regular')
              AND NOT (json_valid(ifnull(m.features_json, ''))
                       AND ifnull(json_extract(m.features_json, '$.known_episode'), 0) = 1)
              AND EXISTS (SELECT 1 FROM episodes p WHERE p.work_id = ?1
                          AND p.canonical_ref IS NOT NULL AND p.episode_type = 'regular')"
        ),
        params![work, now],
    )?;
    if n > 0 {
        tracing::info!(
            target: "pa_catalog::metadata",
            work,
            files = n,
            "files past the provider's episodes: sent to review"
        );
    }
    Ok(n)
}

/// The `signals.<name>` of a match set to true and the match sent to review.
fn flag(tx: &Transaction<'_>, matched: i64, name: &str, now: i64) -> Result<(), Error> {
    flag_with(tx, matched, name, &serde_json::Value::Bool(true), now)
}

/// The `signals.<name>` of a match set to `value` and the match sent to
/// review.
fn flag_with(
    tx: &Transaction<'_>,
    matched: i64,
    name: &str,
    value: &serde_json::Value,
    now: i64,
) -> Result<(), Error> {
    tx.execute(
        "UPDATE matches AS m SET state = 'auto_review',
             explanation_json = json_set(
                 CASE WHEN json_valid(m.explanation_json) THEN m.explanation_json
                      ELSE '{}' END,
                 '$.signals', json_patch(
                     CASE WHEN json_valid(m.explanation_json)
                           AND json_type(m.explanation_json, '$.signals') = 'object'
                          THEN json_extract(m.explanation_json, '$.signals')
                          ELSE '{}' END,
                     json_object(?2, json(?4)))),
             updated_at_ms = ?3
         WHERE m.id = ?1",
        params![matched, name, now, value.to_string()],
    )?;
    Ok(())
}

/// Files of a sequel that has no place in the series
/// ([`Renumbering::unplaced`]) ask the user (`signals.unplaced`, BUG-414).
pub(crate) fn flag_unplaced(
    tx: &Transaction<'_>,
    work: i64,
    files: &[i64],
    now: i64,
) -> Result<usize, Error> {
    let mut n = 0;
    for file in files {
        let id: Option<i64> = tx
            .query_row(
                concat!(
                    "SELECT m.id FROM matches m WHERE m.file_id = ?1 AND m.work_id = ?2 AND ",
                    recomputable!(),
                    " ORDER BY m.id DESC LIMIT 1"
                ),
                params![file, work],
                |r| r.get(0),
            )
            .optional()?;
        if let Some(id) = id {
            flag(tx, id, "unplaced", now)?;
            n += 1;
        }
    }
    Ok(n)
}

/// Marks the automatic matches of `work` as files of a series nobody knows
/// the place of in it, or takes the mark off (`features_json.apart`,
/// BUG-414): such a work does not mix with the series ([`is_apart`]).
pub(crate) fn mark_apart(tx: &Transaction<'_>, work: i64, apart: bool) -> Result<(), Error> {
    let sql = if apart {
        concat!(
            "UPDATE matches AS m SET features_json = json_set(
                 CASE WHEN json_valid(m.features_json) THEN m.features_json ELSE '{}' END,
                 '$.apart', 1)
             WHERE m.work_id = ?1 AND ",
            recomputable!()
        )
    } else {
        "UPDATE matches SET features_json = json_remove(features_json, '$.apart')
         WHERE work_id = ?1 AND json_valid(features_json)
           AND json_extract(features_json, '$.apart') IS NOT NULL"
    };
    tx.execute(sql, [work])?;
    Ok(())
}

/// Whether every file of `work` has the mark of [`mark_apart`] and still
/// waits for the user.
pub(crate) fn is_apart(tx: &Transaction<'_>, work: i64) -> Result<bool, Error> {
    Ok(tx.query_row(
        "SELECT count(*) > 0 AND count(*) = total(
                    m.state = 'auto_review' AND json_valid(m.features_json)
                    AND ifnull(json_extract(m.features_json, '$.apart'), 0) = 1)
         FROM matches m WHERE m.work_id = ?1 AND m.state <> 'rejected'",
        [work],
        |r| r.get(0),
    )?)
}

/// Marks whether the titles of the files of an anime `work` are names of its
/// series ([`Renumbering::named`]): `features_json.series_name`, read by
/// [`flag_title_collisions`], also when no provider is at hand (BUG-414).
pub(crate) fn mark_named(
    tx: &Transaction<'_>,
    work: i64,
    named: &BTreeMap<i64, bool>,
) -> Result<(), Error> {
    let mut stmt = tx.prepare_cached(concat!(
        "UPDATE matches AS m SET features_json = json_set(
             CASE WHEN json_valid(m.features_json) THEN m.features_json ELSE '{}' END,
             '$.series_name', ?3)
         WHERE m.file_id = ?1 AND m.work_id = ?2 AND ",
        recomputable!()
    ))?;
    for (file, named) in named {
        stmt.execute(params![file, work, i64::from(*named)])?;
    }
    Ok(())
}

/// A file on an episode another file is on too.
struct Shared {
    match_id: i64,
    episode: i64,
    folder: String,
    /// The title as written ([`TitleKey::loose`]).
    written: String,
    /// The title without the words of the release ([`series_title`]).
    title: String,
    /// The title is a name of the series ([`mark_named`]).
    named: bool,
    auto: bool,
    season: Option<i64>,
    /// The length of one episode: a file of two is as long as both.
    duration_ms: Option<i64>,
}

/// Versions of an episode are about as long; from this share of the longer
/// one on, and from [`OTHER_LENGTH_MS`], the files are not the same episode.
const OTHER_LENGTH: f64 = 0.15;
const OTHER_LENGTH_MS: i64 = 3 * 60 * 1000;

/// BUG-414, a layout self-check: files of two folders with different names
/// on one episode of an anime `work` may be versions (the series in two
/// languages) or two seasons. They are not versions when
///
/// - one name is the other with more words (`Show` and `Show Subtitle`),
///   the words are not those of a release (a voice-over, `Season 1`:
///   [`series_title`]), and nobody calls the series or its first season by
///   the longer one: the files of the longer name ask;
/// - their episodes last differently ([`OTHER_LENGTH`]): all of them ask.
///
/// Only anime cuts its seasons into works with names of their own.
///
/// The reason is `signals.season_collision` = the season written in the file
/// and `?`. Returns the number of matches flagged.
pub(crate) fn flag_title_collisions(
    tx: &Transaction<'_>,
    work: i64,
    now: i64,
) -> Result<usize, Error> {
    let anime: bool = tx.query_row(
        "SELECT EXISTS (SELECT 1 FROM works WHERE id = ?1 AND kind = 'anime')
             OR EXISTS (SELECT 1 FROM matches m
                        WHERE m.work_id = ?1 AND json_valid(m.features_json)
                          AND json_extract(m.features_json, '$.series_name') IS NOT NULL)",
        [work],
        |r| r.get(0),
    )?;
    if !anime {
        return Ok(0);
    }
    let shared: Vec<Shared> = {
        let mut stmt = tx.prepare_cached(concat!(
            "SELECT m.id, me.episode_id, f.path, m.state = 'auto' AND ",
            recomputable!(),
            ", e.season_number,
                    f.duration_ms / (SELECT count(*) FROM match_episodes a
                                     WHERE a.match_id = m.id),
                    CASE WHEN json_valid(m.features_json)
                         THEN ifnull(json_extract(m.features_json, '$.series_name'), 0)
                         ELSE 0 END
             FROM matches m JOIN match_episodes me ON me.match_id = m.id
             JOIN episodes e ON e.id = me.episode_id
             JOIN files f ON f.id = m.file_id
             WHERE m.work_id = ?1 AND m.state <> 'rejected' AND f.missing_since_ms IS NULL
               AND (SELECT count(*) FROM match_episodes o JOIN matches om ON om.id = o.match_id
                    WHERE o.episode_id = me.episode_id AND om.state <> 'rejected') > 1
             ORDER BY me.episode_id, m.id"
        ))?;
        stmt.query_map([work], |r| {
            let path: String = r.get(2)?;
            let title = parse(&path).best().parsed.title.clone().unwrap_or_default();
            Ok(Shared {
                match_id: r.get(0)?,
                episode: r.get(1)?,
                folder: path.rsplit_once('/').map_or("", |(d, _)| d).to_owned(),
                written: TitleKey::new(&title).loose,
                title: series_title(&title),
                named: r.get(6)?,
                auto: r.get(3)?,
                season: r.get(4)?,
                duration_ms: r.get(5)?,
            })
        })?
        .collect::<Result<_, _>>()?
    };
    if shared.is_empty() {
        return Ok(0);
    }
    let names: HashSet<String> = {
        let mut stmt = tx.prepare_cached(
            "SELECT text FROM titles WHERE work_id = ?1 AND source NOT IN ('local', '')",
        )?;
        stmt.query_map([work], |r| r.get::<_, String>(0))?
            .map(|t| t.map(|t| series_title(&t)))
            .collect::<Result<_, _>>()?
    };
    let longer = |a: &str, b: &str| {
        a.strip_prefix(b)
            .is_some_and(|rest| !b.is_empty() && rest.starts_with(' '))
    };
    let mut ask: BTreeMap<i64, Option<i64>> = BTreeMap::new();
    for on_one in shared.chunk_by(|a, b| a.episode == b.episode) {
        for a in on_one {
            for b in on_one {
                if a.folder == b.folder || a.written == b.written || !a.auto {
                    continue;
                }
                let subtitle = longer(&a.title, &b.title) && !a.named && !names.contains(&a.title);
                let lengths = match (a.duration_ms, b.duration_ms) {
                    (Some(x), Some(y)) if x > 0 && y > 0 => {
                        #[allow(clippy::cast_precision_loss)]
                        let share = (x - y).abs() as f64 / x.max(y) as f64;
                        (x - y).abs() > OTHER_LENGTH_MS && share > OTHER_LENGTH
                    }
                    _ => false,
                };
                if subtitle || lengths {
                    ask.insert(a.match_id, a.season);
                }
            }
        }
    }
    for (&id, season) in &ask {
        let seasons = season.map_or_else(|| "?".to_owned(), |s| format!("{s},?"));
        flag_with(tx, id, "season_collision", &seasons.into(), now)?;
    }
    if !ask.is_empty() {
        tracing::info!(
            target: "pa_catalog::metadata",
            work,
            files = ask.len(),
            "files of differently named folders on one episode: sent to review"
        );
    }
    Ok(ask.len())
}

/// META-038, a third layout self-check: every file is accounted for.
///
/// - A file written with an episode number that has no episode in the
///   matched series `work` would be nowhere in the library
///   (`signals.unplaced`).
/// - A special numbered by its release (`Title Specials - S01E02`, not
///   `S00E02` or a `Specials` folder of the series) is not the second
///   special of the provider's list when that list is longer than the
///   release (META-039, `signals.special_guessed`).
///
/// `specials` is the size of the provider's season 0, when it was read just
/// now. Returns the number of matches sent to review.
pub(crate) fn flag_lost_files(
    tx: &Transaction<'_>,
    work: i64,
    specials: Option<usize>,
    now: i64,
) -> Result<usize, Error> {
    let rows: Vec<(i64, String, Option<i64>)> = {
        let mut stmt = tx.prepare_cached(concat!(
            "SELECT m.id, f.path,
                    (SELECT min(e.season_number) FROM match_episodes me
                     JOIN episodes e ON e.id = me.episode_id WHERE me.match_id = m.id)
             FROM matches m JOIN files f ON f.id = m.file_id
             JOIN works w ON w.id = m.work_id
             WHERE m.work_id = ?1 AND m.state = 'auto' AND w.kind IN ('show', 'anime')
               AND f.missing_since_ms IS NULL
               AND NOT EXISTS (SELECT 1 FROM match_episodes me JOIN episodes e
                               ON e.id = me.episode_id
                               WHERE me.match_id = m.id AND ifnull(e.season_number, 1) <> 0)
               AND ",
            recomputable!()
        ))?;
        stmt.query_map([work], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?
            .collect::<Result<_, _>>()?
    };
    if rows.is_empty() {
        return Ok(0);
    }
    let guessed = specials.unwrap_or(0) > rows.iter().filter(|(_, _, s)| *s == Some(0)).count();
    let mut n = 0;
    for (id, path, season) in &rows {
        let result = parse(path);
        let p = &result.best().parsed;
        let numbered = !(p.episodes.is_empty() && p.absolute.is_empty());
        let signal = match season {
            None if numbered => "unplaced",
            Some(0)
                if guessed
                    && result
                        .best()
                        .reasons
                        .iter()
                        .any(|r| r == "season:specials_suffix") =>
            {
                "special_guessed"
            }
            _ => continue,
        };
        flag(tx, *id, signal, now)?;
        n += 1;
    }
    if n > 0 {
        tracing::info!(
            target: "pa_catalog::metadata",
            work,
            files = n,
            "files without a sure episode: sent to review"
        );
    }
    Ok(n)
}

/// TMDB seasons the renumbered episodes fall into.
#[must_use]
pub fn seasons(renumbered: &[Renumbered]) -> Vec<u32> {
    let mut out: Vec<u32> = renumbered
        .iter()
        .flat_map(|r| r.episodes.iter().filter_map(|p| p.tmdb.map(|t| t.season)))
        .collect();
    out.sort_unstable();
    out.dedup();
    out
}

/// The regular episode row of `work` at TMDB `season`x`episode`, created if
/// needed; its running count is filled when unknown.
fn episode_row(
    tx: &Transaction<'_>,
    work: i64,
    season: i64,
    episode: i64,
    absolute: Option<i64>,
) -> Result<i64, Error> {
    let found: Option<i64> = tx
        .query_row(
            "SELECT id FROM episodes
             WHERE work_id = ?1 AND season_number = ?2 AND episode_number = ?3
               AND episode_type = 'regular'
             ORDER BY id LIMIT 1",
            params![work, season, episode],
            |r| r.get(0),
        )
        .optional()?;
    if let Some(id) = found {
        if absolute.is_some() {
            tx.execute(
                "UPDATE episodes SET absolute_number = ?2 WHERE id = ?1 AND absolute_number IS NULL",
                params![id, absolute],
            )?;
        }
        return Ok(id);
    }
    tx.execute(
        "INSERT INTO episodes (work_id, episode_type, season_number, episode_number,
                               absolute_number)
         VALUES (?1, 'regular', ?2, ?3, ?4)",
        params![work, season, episode, absolute],
    )?;
    Ok(tx.last_insert_rowid())
}

/// Points the automatic, unconfirmed matches of the renumbered files of
/// `work` (never user decisions or files under a user folder rule) at the
/// episode rows with their TMDB numbers; rows no match uses any more are
/// removed.
/// Returns the number of episodes moved.
pub(crate) fn apply(
    tx: &Transaction<'_>,
    work: i64,
    renumbered: &[Renumbered],
) -> Result<usize, Error> {
    let mut moved = 0;
    let mut left: Vec<i64> = Vec::new();
    for r in renumbered {
        let Some(m): Option<i64> = tx
            .query_row(
                concat!(
                    "SELECT m.id FROM matches m WHERE m.file_id = ?1 AND m.work_id = ?2 AND ",
                    recomputable!(),
                    " ORDER BY m.id DESC LIMIT 1"
                ),
                params![r.file_id, work],
                |row| row.get(0),
            )
            .optional()?
        else {
            continue;
        };
        let current: Vec<(i64, i64, String)> = {
            let mut stmt = tx.prepare_cached(
                "SELECT me.position, me.episode_id, e.episode_type
                 FROM match_episodes me JOIN episodes e ON e.id = me.episode_id
                 WHERE me.match_id = ?1 ORDER BY me.position",
            )?;
            stmt.query_map([m], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)))?
                .collect::<Result<_, _>>()?
        };
        // A file the scan took for a film (an OVA, a special) that the found
        // record makes an episode of the series gets its episodes here
        // (BUG-086, ADR-0227).
        if current.is_empty() {
            for (position, p) in r.episodes.iter().enumerate() {
                let Some(t) = p.tmdb else { continue };
                let new = episode_row(
                    tx,
                    work,
                    i64::from(t.season),
                    i64::from(t.episode),
                    p.tvdb_absolute.map(i64::from),
                )?;
                moved += tx.execute(
                    "INSERT OR IGNORE INTO match_episodes (match_id, position, episode_id)
                     VALUES (?1, ?2, ?3)",
                    params![m, i64::try_from(position).unwrap_or(i64::MAX), new],
                )?;
            }
            continue;
        }
        if current.len() != r.episodes.len() || current.iter().any(|(_, _, t)| t != "regular") {
            continue;
        }
        for ((position, old), p) in current.iter().map(|(a, b, _)| (a, b)).zip(&r.episodes) {
            let Some(t) = p.tmdb else { continue };
            let new = episode_row(
                tx,
                work,
                i64::from(t.season),
                i64::from(t.episode),
                p.tvdb_absolute.map(i64::from),
            )?;
            if new == *old {
                continue;
            }
            let n = tx.execute(
                "UPDATE OR IGNORE match_episodes SET episode_id = ?3
                 WHERE match_id = ?1 AND position = ?2",
                params![m, position, new],
            )?;
            if n > 0 {
                moved += 1;
                left.push(*old);
            }
        }
    }
    for old in left {
        tx.execute(
            "DELETE FROM episodes WHERE id = ?1
               AND NOT EXISTS (SELECT 1 FROM match_episodes WHERE episode_id = ?1)",
            [old],
        )?;
    }
    Ok(moved)
}

#[cfg(test)]
mod tests {
    use super::*;
    use pa_recognition::numbering::SeasonEpisode;

    const LIST: &str = r#"<anime-list>
  <anime anidbid="9541" tvdbid="267440" defaulttvdbseason="1" tmdbtv="1429" tmdbseason="1"><name>Shingeki no Kyojin</name></anime>
  <anime anidbid="10944" tvdbid="267440" defaulttvdbseason="2" tmdbtv="1429" tmdbseason="2"><name>Shingeki no Kyojin Season 2</name></anime>
  <anime anidbid="13241" tvdbid="267440" defaulttvdbseason="3" tmdbtv="1429" tmdbseason="3"><name>Shingeki no Kyojin Season 3</name></anime>
  <anime anidbid="14444" tvdbid="267440" defaulttvdbseason="3" episodeoffset="12" tmdbtv="1429" tmdbseason="3" tmdboffset="12"><name>Shingeki no Kyojin Season 3 Part 2</name></anime>
</anime-list>"#;

    fn tmdb(r: &[Renumbered]) -> Vec<SeasonEpisode> {
        r.iter()
            .flat_map(|x| x.episodes.iter().filter_map(|p| p.tmdb))
            .collect()
    }

    fn files(paths: &[&str]) -> Vec<(i64, String)> {
        paths
            .iter()
            .enumerate()
            .map(|(i, p)| (i64::try_from(i).unwrap(), (*p).to_owned()))
            .collect()
    }

    /// BUG-086, ADR-0227: an OVA known by its AniDB entry (Shikimori →
    /// MAL → AniDB) lands in TMDB season 0 at the entry's offset.
    #[test]
    fn ova_of_a_known_entry_lands_in_season_zero() {
        const OVA: &str = r#"<anime-list>
  <anime anidbid="100" tvdbid="1" defaulttvdbseason="1" tmdbtv="7" tmdbseason="1"><name>Test Show</name></anime>
  <anime anidbid="101" tvdbid="1" defaulttvdbseason="0" episodeoffset="2" tmdbtv="7" tmdbseason="0" tmdboffset="2"><name>Test Show OVA</name></anime>
</anime-list>"#;
        let mut index = MappingIndex::new();
        index.add_anime_lists(pa_anime_mappings::anime_lists::parse(OVA).unwrap());
        let mut s = series(7, [(0, 5), (1, 12)], Some(&index));
        // anime-offline-database gives the OVA its one episode on the device.
        s.fill(101, Some(1), std::iter::empty::<&String>());
        let r = renumber_with(
            &s,
            &files(&["Anime/Test Show Some Subtitle (Dub Studio).mp4"]),
            &["Test Show Some Subtitle".to_owned()],
            Some(101),
        );
        assert_eq!(tmdb(&r), [SeasonEpisode::new(0, 3)], "{r:?}");
    }

    /// BUG-414: what a release adds to a name, and what makes it another one.
    #[test]
    fn release_words_are_not_part_of_a_name() {
        let show = series_title("Glass Harbor");
        for same in [
            "Glass Harbor Озвучка AniStar",
            "Glass Harbor Озвучка Дримкаст",
            "Glass Harbor Субтитры",
            "Glass Harbor Season 1",
            "Glass Harbor Part 1",
            "Glass Harbor TV-1",
            "Glass Harbor ТВ-1",
            "Glass Harbor TV",
        ] {
            assert_eq!(series_title(same), show, "{same}");
        }
        for other in [
            "Glass Harbor Falling Star",
            "Glass Harbor Falling Star Озвучка AniStar",
            "Glass Harbor 2",
            "Glass Harbor Season 2",
            "Glass Harbor Part 2",
            "Glass Harbor Final Season",
            "Glass Harbor OVA",
            "Glass Harbor Movie",
            "Glass Harbor Specials",
        ] {
            assert_ne!(series_title(other), show, "{other}");
        }
    }

    /// BUG-414: the numbers of a sequel's folder, its own or the series'.
    #[test]
    fn a_sequel_counts_from_its_start_or_goes_on() {
        let on = |seasons: &[(u32, u32)], at, numbers: std::ops::RangeInclusive<u32>| {
            let s = series(7, seasons.iter().copied(), None);
            sequel_runs_on(&s, &BTreeMap::new(), at, &numbers.collect())
        };
        let half = (1, 12, Some(12));
        assert_eq!(on(&[(1, 24)], half, 1..=12), None);
        assert_eq!(on(&[(1, 24)], half, 13..=24), Some(RunsOn::Season(1)));
        assert_eq!(on(&[(1, 24)], half, 20..=20), Some(RunsOn::Season(1)));
        // Its own twelve and the next ones; one more than TMDB has.
        assert_eq!(on(&[(1, 36)], half, 1..=24), None);
        assert_eq!(on(&[(1, 24)], half, 13..=25), Some(RunsOn::Season(1)));
        // A long second half: 13 and 14 are its own.
        assert_eq!(on(&[(1, 36)], (1, 12, Some(24)), 13..=14), None);
        assert_eq!(
            on(&[(1, 36)], (1, 12, Some(24)), 13..=36),
            Some(RunsOn::Season(1))
        );
        // Another season, and the second half of one.
        assert_eq!(
            on(&[(1, 12), (2, 12)], (2, 0, Some(12)), 13..=24),
            Some(RunsOn::Series)
        );
        assert_eq!(
            on(&[(1, 12), (2, 24)], (2, 12, Some(12)), 13..=24),
            Some(RunsOn::Season(2))
        );
        assert_eq!(
            on(&[(1, 3), (2, 24)], (2, 12, Some(6)), 16..=20),
            Some(RunsOn::Unclear)
        );
    }

    fn anime(entries: &[(u32, &str, &str, u32, u16)]) -> crate::AnimeTitles {
        crate::AnimeTitles::new(
            entries
                .iter()
                .map(|&(anidb, title, kind, episodes, year)| {
                    serde_json::from_value(serde_json::json!({
                        "anidb": anidb, "title": title, "type": kind,
                        "episodes": episodes, "year": year,
                    }))
                    .expect("an offline entry")
                })
                .collect(),
        )
    }

    /// TMDB seasons as `(episodes, year)` from season 1 on.
    fn dated(name: &str, seasons: &[(u32, i32)]) -> Series {
        let numbered = || (1..).zip(seasons);
        let mut s = series(7, numbered().map(|(s, &(n, _))| (s, n)), None);
        s.tmdb_years = numbered().map(|(s, &(_, y))| (s, y)).collect();
        s.names = vec![name.to_owned()];
        s
    }

    /// BUG-414: without a list the year and the size of the season decide,
    /// and what fits nowhere is a question.
    #[test]
    fn a_subtitled_sequel_is_placed_by_its_entry() {
        let db = anime(&[
            (1, "Quiet Shore", "TV", 25, 2007),
            (2, "Quiet Shore: Falling Star", "TV", 12, 2009),
            (3, "Quiet Shore: Side Story", "OVA", 4, 2009),
        ]);
        let sequel = files(&["Quiet Shore Falling Star/Quiet Shore Falling Star S01E05.mkv"]);
        let run = |s: &Series, f: &[(i64, String)]| renumber_files(s, f, &[], None, Some(&db));

        let s = dated("Quiet Shore", &[(25, 2007), (12, 2009)]);
        let r = run(&s, &sequel);
        assert_eq!(tmdb(&r.files), [SeasonEpisode::new(2, 5)]);
        assert!(r.unplaced.is_empty());
        // The same with a bare number, which may also run on.
        let bare = files(&[
            "Quiet Shore Falling Star/[Grp] Quiet Shore Falling Star - 05.mkv",
            "Quiet Shore Falling Star/[Grp] Quiet Shore Falling Star - 26.mkv",
        ]);
        let r = run(&s, &bare);
        assert_eq!(
            tmdb(&r.files),
            [SeasonEpisode::new(2, 5), SeasonEpisode::new(2, 1)]
        );
        // One long season that both entries fill.
        let r = run(&dated("Quiet Shore", &[(37, 2007)]), &sequel);
        assert_eq!(tmdb(&r.files), [SeasonEpisode::new(1, 30)]);
        // The season of that year has another size, or there is none.
        for seasons in [&[(25, 2007), (24, 2009)][..], &[(25, 2007)][..]] {
            let r = run(&dated("Quiet Shore", seasons), &sequel);
            assert!(r.files.is_empty(), "{r:?}");
            assert_eq!(r.unplaced, [0]);
        }
        // An OVA numbered from S01 is no season.
        let ova = files(&["Quiet Shore Side Story/Quiet Shore Side Story S01E01.mkv"]);
        assert_eq!(run(&s, &ova).unplaced, [0]);
        // The series itself and an unknown subtitle are left to the rest.
        let own = files(&[
            "Quiet Shore/Quiet Shore S01E05.mkv",
            "Quiet Shore Other/Quiet Shore Other S01E05.mkv",
        ]);
        assert!(run(&s, &own).unplaced.is_empty());
    }

    /// BUG-414: 22 episodes in the database, 20 on TMDB.
    #[test]
    fn episodes_tmdb_lacks_are_known_from_the_database() {
        let db = anime(&[(1, "Quiet Shore", "TV", 22, 2003)]);
        let known = |seasons: &[(u32, i32)]| {
            renumber_files(&dated("Quiet Shore", seasons), &[], &[], None, Some(&db)).known
        };
        assert_eq!(known(&[(20, 2003)]), BTreeMap::from([(1, 22)]));
        assert!(known(&[(22, 2003)]).is_empty());
        // The entry runs on into season 2 of TMDB: nothing is missing.
        assert!(known(&[(12, 2003), (10, 2004)]).is_empty());
    }

    #[test]
    fn running_count_lands_in_tmdb_seasons_without_a_list() {
        let s = series(1429, [(0, 8), (1, 25), (2, 12), (3, 22)], None);
        let r = renumber(
            &s,
            &files(&[
                "Anime/Attack on Titan/[SubsPlease] Attack on Titan - 38 (1080p).mkv",
                "Anime/Attack on Titan/[SubsPlease] Attack on Titan - 59 (1080p).mkv",
                "Anime/Attack on Titan/[SubsPlease] Attack on Titan - 60 (1080p).mkv",
                "TV/Attack on Titan/Season 03/Attack.on.Titan.S03E15.1080p.WEB.mkv",
            ]),
            &["Attack on Titan".to_owned()],
        );
        assert_eq!(
            tmdb(&r),
            [
                SeasonEpisode::new(3, 1),
                SeasonEpisode::new(3, 22),
                SeasonEpisode::new(3, 15)
            ]
        );
        assert_eq!(r[0].episodes[0].tvdb_absolute, Some(38));
        assert_eq!(seasons(&r), [3]);
    }

    #[test]
    fn entry_titles_need_the_list() {
        let mut index = MappingIndex::new();
        index.add_anime_lists(pa_anime_mappings::anime_lists::parse(LIST).unwrap());
        let s = series(1429, [(1, 25), (2, 12), (3, 22)], Some(&index));
        assert_eq!(
            s.entries.iter().map(|e| e.episodes).collect::<Vec<_>>(),
            [Some(25), Some(12), Some(12), Some(10)]
        );
        let names = files(&[
            "Anime/Shingeki no Kyojin Season 3 Part 2/[Grp] Shingeki no Kyojin Season 3 Part 2 - 05 (1080p).mkv",
            "Anime/Shingeki no Kyojin Season 3/[Grp] Shingeki no Kyojin Season 3 - 15 (1080p).mkv",
            "Anime/Shingeki no Kyojin/[Grp] Shingeki no Kyojin - 38 (1080p).mkv",
            "Anime/Shingeki no Kyojin/[Grp] Shingeki no Kyojin - NCOP1 (1080p).mkv",
        ]);
        let r = renumber(&s, &names, &[]);
        assert_eq!(
            tmdb(&r),
            [
                SeasonEpisode::new(3, 17),
                SeasonEpisode::new(3, 15),
                SeasonEpisode::new(3, 1)
            ]
        );
        // Without the list the second cour's own numbering cannot be placed
        // and stays as written.
        let bare = series(1429, [(1, 25), (2, 12), (3, 22)], None);
        let r = renumber(&bare, &names[..1], &[]);
        assert_eq!(tmdb(&r), [SeasonEpisode::new(3, 5)]);
    }
}
