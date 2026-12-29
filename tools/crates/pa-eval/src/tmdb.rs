// SPDX-License-Identifier: MPL-2.0
//! Adapter of the library's basic matcher (META-013) to [`Recognizer`]:
//! `pa-eval run --recognizer tmdb`.
//!
//! The pipeline is the one `pa-catalog` runs on a source, without the
//! database:
//!
//! 1. folder groups of the case's files (`pa_scanner::structure::analyze`,
//!    LIB-007: discs, split files, extras, samples);
//! 2. a plan per video (`pa_catalog::recognize::plan_files`: parser, group
//!    roles, NFO ids) and works by title key or NFO id
//!    (`pa_catalog::recognize::group_works`);
//! 3. per work, the TMDB search and ranking of the metadata run
//!    (`pa_catalog::metadata::match_search`) — a work with an NFO TMDB id
//!    is taken as it is.
//!
//! Provider calls are neutral `tmdb/search` requests (`kind`, `query`,
//! optional `year`; the shape of `pa_metadata`'s `TmdbClient` provider), so
//! the same recognizer runs against a tape recorded from TMDB
//! (`--record-tmdb`, kept locally: TMDB terms do not allow publishing its
//! data) or against [`SyntheticTmdb`], a stand-in search over a local
//! catalog of titles.

use std::cell::RefCell;
use std::collections::{HashMap, HashSet};

use pa_catalog::metadata::{
    AiFallback, AnimeHit, AnimeSource, CascadeSources, ResultFacts, SearchDecision, WorkEvidence,
    WorkQuery, ai_choose, search_ranked,
};
use pa_catalog::pa_metadata::anilist::Media;
use pa_catalog::pa_metadata::shikimori::AnimeShort;
use pa_catalog::pa_metadata::tmdb::{Details, MediaKind, SearchResult};
use pa_catalog::pa_metadata::{jikan, kitsu};
use pa_catalog::recognize::{FilePlan, PlanRole, WorkPlan, group_works, plan_files};
use pa_recognition::numbering::Canonical;
use pa_recognition::title::normalize::fold;
use pa_recognition::title::{TitleRecord, WorkKind};
use pa_scanner::structure::{ListedFile, Role, StructureOptions, analyze};
use serde_json::{Value, json};

use crate::corpus::{AnidbEpisode, CaseInput, Ids, Numbering, SeasonEpisode};
use crate::provider::{Provider, ProviderError, ProviderRequest};
use crate::recognizer::{FilePrediction, Recognizer, WorkGuess, from_product_parse};
use pa_anime_mappings::MappingIndex;

/// The META-013 matcher over provider responses. With an Anime-Lists list
/// (`--anime-lists`), anime works matched to a TMDB series are renumbered
/// into TMDB order the way the metadata run does it (META-015,
/// `pa_catalog::numbering`); without one, through the TMDB season sizes
/// alone.
///
/// With anime-offline-database (`--anime`, the database the app ships and
/// updates, META-030) anime works are also recognised by the local title
/// index the way the metadata run does it (`pa_catalog::metadata::
/// local_anime`): a work TMDB search does not find gets the TMDB series of
/// its AniDB entry from the list, and the numbering takes entry sizes and
/// titles from the database.
#[derive(Debug, Default)]
pub struct Tmdb {
    /// The list the device would have downloaded.
    pub mappings: Option<MappingIndex>,
    /// anime-offline-database on the device.
    pub anime: Option<pa_catalog::AnimeTitles>,
    /// The opt-in LLM fallback (META-020) as the metadata run asks it: a
    /// work nothing else decided asks the model by one of its files. In
    /// the eval a scripted model stands in for the user's.
    pub ai: Option<AiFallback>,
    /// Run the title cascade of META-041 (Shikimori, AniList, Kitsu,
    /// Jikan) for works TMDB does not decide: the provider answers their
    /// requests too (`--synthetic-anime`, [`crate::anime`]).
    pub cascade: bool,
}

/// TMDB numbering of the files of an anime work matched to TV series
/// `tmdb`: `(path, numbering)` of each renumbered file, and the paths the app
/// asks the user about because the series has no place for them (BUG-414).
fn renumber(
    tmdb: &str,
    paths: &[&str],
    titles: &[String],
    (mappings, anime, anidb): (
        Option<&MappingIndex>,
        Option<&pa_catalog::AnimeTitles>,
        Option<u32>,
    ),
    provider: &mut dyn Provider,
) -> (HashMap<String, Vec<Numbering>>, HashSet<String>) {
    let Some(id) = tmdb.strip_prefix("tv:") else {
        return Default::default();
    };
    let request = ProviderRequest::new("tmdb", "details")
        .param("kind", "tv")
        .param("id", id);
    let Some(details) = provider
        .call(&request)
        .ok()
        .and_then(|v| serde_json::from_value::<Details>(v).ok())
    else {
        return Default::default();
    };
    let Some(series) = pa_catalog::numbering::series_of_details_with(&details, mappings, anime)
    else {
        return Default::default();
    };
    let files: Vec<(i64, String)> = paths
        .iter()
        .enumerate()
        .map(|(i, p)| (i64::try_from(i).unwrap_or(i64::MAX), (*p).to_owned()))
        .collect();
    let path_of = |id: i64| paths.get(usize::try_from(id).ok()?).copied();
    let out = pa_catalog::numbering::renumber_files(&series, &files, titles, anidb, anime);
    let unplaced = out
        .unplaced
        .iter()
        .filter_map(|&id| path_of(id).map(str::to_owned))
        .collect();
    let numbered = out
        .files
        .into_iter()
        .filter_map(|r| {
            let path = path_of(r.file_id)?;
            let numbering = r
                .episodes
                .iter()
                .map(|x| Numbering {
                    anidb: match x.canonical {
                        Canonical::Anidb {
                            anidb,
                            kind,
                            number,
                        } => Some(AnidbEpisode {
                            kind: kind.as_str().to_owned(),
                            number,
                            entry: Some(u64::from(anidb)),
                        }),
                        Canonical::Tmdb(_) => None,
                    },
                    tvdb_absolute: x
                        .tvdb_absolute
                        .or_else(|| x.tmdb.and_then(|t| absolute(t.season, t.episode))),
                    tmdb: x.tmdb.map(|t| SeasonEpisode {
                        season: t.season,
                        episode: t.episode,
                    }),
                    ..Default::default()
                })
                .collect();
            Some((path.to_owned(), numbering))
        })
        .collect();
    (numbered, unplaced)
}

/// Results of a neutral `tmdb/search` response as TMDB search results.
fn search_results(response: &Value, kind: MediaKind) -> Vec<SearchResult> {
    let Some(results) = response.get("results").and_then(Value::as_array) else {
        return Vec::new();
    };
    results
        .iter()
        .filter_map(|r| {
            let tmdb = r.get("ids")?.get("tmdb")?.as_str()?;
            let (k, id) = tmdb.split_once(':')?;
            if k != kind.as_str() {
                return None;
            }
            let text = |key: &str| r.get(key).and_then(Value::as_str).map(str::to_owned);
            Some(SearchResult {
                id: id.parse().ok()?,
                media_type: Some(kind.as_str().to_owned()),
                title: text("title"),
                original_title: text("original_title"),
                original_language: text("original_language"),
                release_date: r
                    .get("year")
                    .and_then(Value::as_u64)
                    .map(|y| format!("{y:04}-01-01")),
                origin_country: Vec::new(),
                genre_ids: Vec::new(),
                overview: None,
                poster_path: None,
                backdrop_path: None,
                popularity: r.get("popularity").and_then(Value::as_f64).unwrap_or(0.0),
                adult: false,
            })
        })
        .collect()
}

/// The ids and confidence of a work, from its NFO ids or the TMDB search,
/// and the AniDB entry the local anime database recognised, if any.
fn match_work(
    work: &WorkPlan,
    evidence: WorkEvidence,
    provider: &mut dyn Provider,
    local_db: (Option<&pa_catalog::AnimeTitles>, Option<&MappingIndex>),
    ai: Option<(&AiFallback, &str)>,
    cascade: bool,
) -> Option<(Ids, f64, Option<u32>)> {
    let mut ids = Ids::default();
    for (provider_name, kind, id) in work.external_ids() {
        match provider_name.as_str() {
            "tmdb" => ids.tmdb = Some(format!("{kind}:{id}")),
            "imdb" => ids.imdb = Some(id),
            "tvdb" => ids.tvdb = Some(id),
            "anidb" => ids.anidb = id.parse().ok(),
            _ => {}
        }
    }
    if ids.tmdb.is_some() {
        return Some((ids, 1.0, None));
    }
    let query = WorkQuery {
        kind: work.kind.to_owned(),
        year: work.year,
        titles: std::iter::once(&work.title)
            .chain(&work.alt_titles)
            .cloned()
            .collect(),
        evidence,
    };
    let local = local_db
        .0
        .and_then(|t| pa_catalog::metadata::local_anime(&query, t, local_db.1));
    let anidb = local.as_ref().and_then(|l| l.anidb);
    let provider = RefCell::new(provider);
    let mut decision = tmdb_decision(&query, &provider);
    let mut found = decision.chosen.as_ref().map(|m| (m.result.id, m.score));
    // The metadata run lets the local database's own entry decide an
    // uncertain TMDB match (BUG-256).
    if let (Some(l), Some(m)) = (&local, &decision.chosen)
        && pa_catalog::metadata::own_entry(work.kind, m, l, local_db.1).is_some()
    {
        found = None;
    }
    // The title cascade of the metadata run (META-041): another
    // database's names of a Russian title or an anime.
    // A work the local database knows enters it when no list gives its TMDB
    // work.
    let listed = local.as_ref().is_some_and(|l| l.tmdb_tv.is_some());
    if cascade
        && (local.is_none() || (found.is_none() && !listed))
        && !local
            .as_ref()
            .is_some_and(|l| pa_catalog::metadata::stands_alone(&query, l, local_db.1))
        && found.is_none_or(|(_, s)| s < CASCADE_BELOW)
    {
        let mut sources = EvalSources {
            provider: &provider,
            titles: local_db.0,
            mappings: local_db.1,
        };
        let verdict =
            pa_catalog::metadata::title_cascade(&query, found, &mut sources, &mut json!({}));
        if let Some(v) = verdict.filter(|v| local.is_none() || v.confidence >= CASCADE_BELOW) {
            found = Some((v.tmdb, v.confidence));
        }
    }
    let kind = if work.is_series() { "tv" } else { "movie" };
    match found {
        Some((id, score)) => {
            ids.tmdb = Some(format!("{kind}:{id}"));
            Some((ids, score, anidb))
        }
        // As the metadata run: TMDB does not know the title, the local
        // database and the list know the series (META-030).
        None => {
            if let Some(l) = local {
                if kind != "tv" {
                    return None;
                }
                match l.tmdb_tv {
                    Some(tv) => ids.tmdb = Some(format!("tv:{tv}")),
                    // TMDB has no such series: the metadata run shows the
                    // entry by its AniList id.
                    None if l.anilist.is_some() => ids.anidb = l.anidb.map(u64::from),
                    None => return None,
                }
                return Some((ids, l.score, anidb));
            }
            // The last resort, as in the metadata run (META-020): only
            // when the local database did not know the work either.
            let (ai, path) = ai?;
            let media = if work.is_series() {
                pa_catalog::pa_metadata::tmdb::MediaKind::Tv
            } else {
                pa_catalog::pa_metadata::tmdb::MediaKind::Movie
            };
            let (m, _) = ai_choose(ai, path, media, &mut decision.candidates);
            let m = m?;
            ids.tmdb = Some(format!("{kind}:{}", m.result.id));
            Some((ids, m.score, anidb))
        }
    }
}

/// The `auto` threshold of the metadata run: the cascade runs below it.
const CASCADE_BELOW: f64 = 0.92;

/// TMDB search and ranking of `query` through `provider` (`tmdb/search`,
/// `tmdb/details`, `tmdb/titles`).
fn tmdb_decision(query: &WorkQuery, provider: &RefCell<&mut dyn Provider>) -> SearchDecision {
    search_ranked::<std::convert::Infallible>(
        query,
        &mut |kind, q, year| {
            let mut request = ProviderRequest::new("tmdb", "search")
                .param("kind", kind.as_str())
                .param("query", q);
            if let Some(y) = year {
                request = request.param("year", y.to_string());
            }
            // A failed or missing response is "nothing found" (tape misses
            // are counted by the runner).
            Ok(provider
                .borrow_mut()
                .call(&request)
                .map(|v| search_results(&v, kind))
                .unwrap_or_default())
        },
        &mut |kind, id| {
            let request = ProviderRequest::new("tmdb", "details")
                .param("kind", kind.as_str())
                .param("id", id.to_string());
            Ok(provider
                .borrow_mut()
                .call(&request)
                .ok()
                .and_then(|v| result_facts(&v)))
        },
        // Titles in other languages (META-033): translations and
        // alternative titles, as a list.
        &mut |kind, id| {
            let request = ProviderRequest::new("tmdb", "titles")
                .param("kind", kind.as_str())
                .param("id", id.to_string());
            Ok(provider
                .borrow_mut()
                .call(&request)
                .ok()
                .and_then(|v| serde_json::from_value(v.get("titles")?.clone()).ok())
                .unwrap_or_default())
        },
    )
    .unwrap_or_else(|e| match e {})
}

/// The cascade's databases through `provider`: `shikimori/search`,
/// `anilist/by_mal`, `anilist|kitsu|jikan/search` (`query`) answer with
/// the providers' own JSON; a missing answer is nothing found.
struct EvalSources<'a, 'p> {
    provider: &'a RefCell<&'p mut dyn Provider>,
    titles: Option<&'a pa_catalog::AnimeTitles>,
    mappings: Option<&'a MappingIndex>,
}

impl EvalSources<'_, '_> {
    fn call(&self, provider: &str, endpoint: &str, key: &str, value: String) -> Option<Value> {
        let request = ProviderRequest::new(provider, endpoint).param(key, value);
        self.provider.borrow_mut().call(&request).ok()
    }
}

impl CascadeSources for EvalSources<'_, '_> {
    fn tmdb(&mut self, work: &WorkQuery) -> SearchDecision {
        tmdb_decision(work, self.provider)
    }

    fn local(&self, title: &str) -> Vec<AnimeHit> {
        self.titles
            .map(|t| t.by_cyrillic_title(title).map(AnimeHit::from).collect())
            .unwrap_or_default()
    }

    fn shikimori(&mut self, query: &str) -> Vec<AnimeShort> {
        self.call("shikimori", "search", "query", query.to_owned())
            .and_then(|v| serde_json::from_value(v).ok())
            .unwrap_or_default()
    }

    fn anilist_by_mal(&mut self, mal: u64) -> Option<AnimeHit> {
        let v = self.call("anilist", "by_mal", "mal", mal.to_string())?;
        let m: Media = serde_json::from_value(v).ok()?;
        Some(AnimeHit::from(&m))
    }

    fn anime_search(&mut self, db: AnimeSource, query: &str) -> Vec<AnimeHit> {
        let Some(v) = self.call(db.name(), "search", "query", query.to_owned()) else {
            return Vec::new();
        };
        fn hits<T: serde::de::DeserializeOwned>(v: Value) -> Vec<T> {
            serde_json::from_value(v).unwrap_or_default()
        }
        match db {
            AnimeSource::AniList => hits::<Media>(v).iter().map(AnimeHit::from).collect(),
            AnimeSource::Kitsu => hits::<kitsu::Anime>(v).iter().map(AnimeHit::from).collect(),
            AnimeSource::Jikan => hits::<jikan::Anime>(v).iter().map(AnimeHit::from).collect(),
        }
    }

    fn tmdb_of_mal(&self, mal: u64) -> Option<(MediaKind, u64)> {
        pa_catalog::metadata::tmdb_of_mal(self.mappings?, mal)
    }

    fn mal_of_kitsu(&self, kitsu: u64) -> Option<u64> {
        pa_catalog::metadata::mal_of_kitsu(self.mappings?, kitsu)
    }

    fn translate(&self, title: &str) -> Vec<String> {
        self.call("translator", "titles", "title", title.to_owned())
            .and_then(|v| serde_json::from_value(v).ok())
            .unwrap_or_default()
    }
}

/// Facts of a `tmdb/details` response (the TMDB `/movie/{id}` or
/// `/tv/{id}` body, live or synthetic); `None` if it does not parse.
fn result_facts(v: &Value) -> Option<ResultFacts> {
    let d: Details = serde_json::from_value(v.clone()).ok()?;
    Some(ResultFacts::of_details(&d))
}

/// What the files of each work say (META-014 pair features): written
/// `SxxEyy`, durations of main files and parts, audio languages.
fn evidence(
    case: &CaseInput,
    videos: &[&str],
    plans: &[Option<FilePlan>],
    of: &[Option<usize>],
    works: usize,
) -> Vec<WorkEvidence> {
    let mut out = vec![WorkEvidence::default(); works];
    let input: HashMap<&str, &crate::corpus::InputFile> =
        case.files.iter().map(|f| (f.path.as_str(), f)).collect();
    for (i, path) in videos.iter().enumerate() {
        let (Some(plan), Some(w)) = (&plans[i], of[i]) else {
            continue;
        };
        if plan.role == PlanRole::Extra {
            continue;
        }
        let ev = &mut out[w];
        let n = |v: Option<i64>| v.and_then(|v| u32::try_from(v).ok());
        for e in &plan.episodes {
            if let (Some(s), Some(x)) = (n(e.season), n(e.episode)) {
                ev.episodes.push((s, x));
            }
        }
        if let Some(f) = input.get(path) {
            if let Some(d) = f.duration_ms {
                // A file with several episodes, per episode (as the library).
                ev.durations_ms.push(d / plan.episodes.len().max(1) as u64);
            }
            for l in &f.audio_langs {
                if !ev.audio_langs.contains(l) {
                    ev.audio_langs.push(l.clone());
                }
            }
        }
    }
    out
}

/// The first season counts from the first episode, so `1x16` is also the
/// 16th episode of the series; the corpus labels some long series by the
/// running count alone.
fn absolute(season: u32, episode: u32) -> Option<u32> {
    (season == 1).then_some(episode)
}

fn numbering(plan: &FilePlan) -> Vec<Numbering> {
    let n = |v: Option<i64>| v.and_then(|v| u32::try_from(v).ok());
    plan.episodes
        .iter()
        .filter_map(|e| match (n(e.season), n(e.episode), n(e.absolute)) {
            (Some(season), Some(episode), _) => Some(Numbering {
                tmdb: Some(SeasonEpisode { season, episode }),
                tvdb_absolute: absolute(season, episode),
                ..Default::default()
            }),
            (_, None, Some(absolute)) => Some(Numbering {
                tvdb_absolute: Some(absolute),
                ..Default::default()
            }),
            _ => None,
        })
        .collect()
}

impl Recognizer for Tmdb {
    fn name(&self) -> &str {
        "tmdb-v0"
    }

    fn recognize(&mut self, case: &CaseInput, provider: &mut dyn Provider) -> Vec<FilePrediction> {
        let listed: Vec<ListedFile> = case
            .files
            .iter()
            .map(|f| ListedFile {
                path: f.path.clone(),
                size: f.size.unwrap_or(0),
                duration_ms: f.duration_ms,
            })
            .collect();
        let groups = analyze(&listed, &StructureOptions::default());
        let roles: HashMap<&str, Role> = groups
            .iter()
            .flat_map(|g| &g.entries)
            .map(|e| (e.path.as_str(), e.role))
            .collect();
        // Videos the library recognizes: group videos (disc images and
        // streams included) and loose video files.
        let videos: Vec<&str> = case
            .files
            .iter()
            .map(|f| f.path.as_str())
            .filter(|p| match roles.get(p) {
                Some(role) => matches!(
                    role,
                    Role::Main | Role::Part | Role::Extra | Role::Sample | Role::Ignore
                ),
                None => pa_scanner::media_kind(p) == Some(pa_scanner::MediaKind::Video),
            })
            .collect();
        let plans = plan_files(&videos, &groups);
        let (works, of) = group_works(&plans);
        let evidence = evidence(case, &videos, &plans, &of, works.len());
        let matched: Vec<Option<(Ids, f64, Option<u32>)>> = works
            .iter()
            .zip(evidence)
            .enumerate()
            .map(|(i, (w, ev))| {
                // The file the metadata run would name: a main file of the work.
                let sample = videos.iter().enumerate().find_map(|(v, p)| {
                    (of[v] == Some(i)
                        && plans[v].as_ref().is_some_and(|p| p.role != PlanRole::Extra))
                    .then_some(*p)
                });
                match_work(
                    w,
                    ev,
                    provider,
                    (self.anime.as_ref(), self.mappings.as_ref()),
                    self.ai.as_ref().zip(sample),
                    self.cascade,
                )
            })
            .collect();

        // Anime works in TMDB numbering (META-015).
        let mut renumbered: HashMap<String, Vec<Numbering>> = HashMap::new();
        let mut unplaced: HashSet<String> = HashSet::new();
        for (w, work) in works.iter().enumerate() {
            let Some((ids, _, anidb)) = &matched[w] else {
                continue;
            };
            let Some(tmdb) = ids.tmdb.as_deref() else {
                continue;
            };
            // A show the list knows is anime too (BUG-414).
            let listed = tmdb
                .strip_prefix("tv:")
                .and_then(|id| id.parse().ok())
                .zip(self.mappings.as_ref())
                .is_some_and(|(id, m)| {
                    m.get(pa_anime_mappings::IdRef::TmdbTv(id))
                        .any(|r| r.anime_list.is_some())
                });
            if work.kind != "anime" && !(work.kind == "show" && listed) {
                continue;
            }
            let paths: Vec<&str> = videos
                .iter()
                .enumerate()
                .filter(|&(i, _)| {
                    of[i] == Some(w)
                        && plans[i]
                            .as_ref()
                            .is_some_and(|p| p.role != PlanRole::Extra && !p.episodes.is_empty())
                })
                .map(|(_, p)| *p)
                .collect();
            let titles: Vec<String> = std::iter::once(&work.title)
                .chain(&work.alt_titles)
                .cloned()
                .collect();
            let (numbered, asked) = renumber(
                tmdb,
                &paths,
                &titles,
                (self.mappings.as_ref(), self.anime.as_ref(), *anidb),
                provider,
            );
            renumbered.extend(numbered);
            unplaced.extend(asked);
        }
        let at: HashMap<&str, usize> = videos.iter().enumerate().map(|(i, p)| (*p, i)).collect();
        case.files
            .iter()
            .map(|f| {
                let mut p = FilePrediction {
                    path: f.path.clone(),
                    parse: Some(from_product_parse(
                        &pa_recognition::parse::parse(&f.path).best().parsed,
                    )),
                    ..Default::default()
                };
                let Some(&i) = at.get(f.path.as_str()) else {
                    return p;
                };
                let (Some(plan), Some(w)) = (&plans[i], of[i]) else {
                    return p;
                };
                if let Some((ids, confidence, _)) = &matched[w] {
                    p.work = Some(WorkGuess {
                        kind: Some(works[w].kind.to_owned()),
                        ids: ids.clone(),
                    });
                    p.confidence = if unplaced.contains(&f.path) {
                        confidence.min(pa_catalog::metadata::REVIEW)
                    } else {
                        *confidence
                    };
                    if plan.role != PlanRole::Extra {
                        p.episodes = renumbered
                            .get(&f.path)
                            .cloned()
                            .unwrap_or_else(|| numbering(plan));
                        // A work known by its AniDB entry alone counts in it.
                        if let (None, Some(entry)) = (&ids.tmdb, ids.anidb) {
                            for n in &mut p.episodes {
                                n.anidb = n.tvdb_absolute.map(|number| AnidbEpisode {
                                    kind: "regular".to_owned(),
                                    number,
                                    entry: Some(entry),
                                });
                                n.tmdb = None;
                                n.tvdb_absolute = None;
                            }
                        }
                    }
                }
                p
            })
            .collect()
    }
}

/// Lowercase words of a title, accents folded (TMDB search ignores case
/// and accents).
fn words(title: &str) -> Vec<String> {
    fold(title)
        .split(|c: char| !c.is_alphanumeric())
        .filter(|w| !w.is_empty())
        .map(str::to_owned)
        .collect()
}

#[derive(Debug, Clone)]
struct Entry {
    /// `movie` or `tv`.
    kind: &'static str,
    /// `movie:603`.
    tmdb: String,
    year: Option<u16>,
    titles: Vec<String>,
    words: Vec<HashSet<String>>,
    compact: Vec<String>,
    /// What a details response adds (catalogue `runtime_min`, `seasons`,
    /// `original_language`).
    details: Value,
}

/// A TMDB-shaped `/movie/{id}` or `/tv/{id}` body with what the catalogue
/// record knows: runtime (episode runtime for series), seasons and their
/// episode counts, original language.
fn details_json(r: &TitleRecord, tmdb: &str) -> Value {
    let id: u64 = tmdb
        .split_once(':')
        .and_then(|(_, id)| id.parse().ok())
        .unwrap_or(0);
    let seasons: Vec<Value> = r
        .seasons
        .iter()
        .map(|(s, n)| json!({ "season_number": s, "episode_count": n }))
        .collect();
    if r.kind == WorkKind::Movie {
        json!({ "id": id, "runtime": r.runtime_min, "original_language": r.original_language })
    } else {
        json!({
            "id": id,
            "episode_run_time": r.runtime_min.into_iter().collect::<Vec<_>>(),
            "seasons": seasons,
            "original_language": r.original_language,
        })
    }
}

/// A stand-in for TMDB search over a local catalog of title records
/// (`baselines/v0/title-catalog.jsonl`): **not TMDB data**, only the corpus
/// works with their ids, original/English and Russian titles and years.
///
/// It answers neutral `tmdb/search` requests the way TMDB search behaves
/// for the matcher: a record is found when every word of the query is a
/// word of one of its titles (or the titles are equal without spaces and
/// punctuation), case and accents ignored; `year` keeps only records of
/// that year; results are newest first (a crude stand-in for popularity),
/// at most 20, with the main title as `original_title` and the Russian one
/// as `title` (the app searches in `ru-RU`). `tmdb/details` answers what
/// the record knows and `tmdb/titles` all its titles (META-033); other
/// endpoints are [`ProviderError::NotFound`]. Remakes and same-named works compete as
/// they would on TMDB; works TMDB knows and the catalog does not (and
/// transliterated or alternative titles TMDB would also match) do not, so
/// numbers on it are an optimistic estimate.
#[derive(Debug, Clone, Default)]
pub struct SyntheticTmdb {
    entries: Vec<Entry>,
}

impl SyntheticTmdb {
    /// Builds the search from records with a TMDB id. Records sharing a
    /// TMDB id (the same work in two catalogues) become one search result:
    /// titles of all of them, the earliest year, the earliest record's
    /// main title first.
    #[must_use]
    pub fn new(records: &[TitleRecord]) -> Self {
        let mut order: Vec<String> = Vec::new();
        let mut merged: HashMap<String, TitleRecord> = HashMap::new();
        let mut sorted: Vec<&TitleRecord> = records.iter().collect();
        sorted.sort_by_key(|r| r.year.unwrap_or(u16::MAX));
        for r in sorted {
            let Some(tmdb) = r.ids.get("tmdb") else {
                continue;
            };
            match merged.get_mut(tmdb) {
                Some(m) => {
                    for t in &r.titles {
                        if !m.titles.contains(t) {
                            m.titles.push(t.clone());
                        }
                    }
                }
                None => {
                    order.push(tmdb.clone());
                    let mut m = r.clone();
                    // A movie and a series sharing an id is a data error;
                    // the id's namespace decides the kind.
                    if tmdb.starts_with("tv:") && m.kind == WorkKind::Movie {
                        m.kind = WorkKind::Series;
                    } else if tmdb.starts_with("movie:") {
                        m.kind = WorkKind::Movie;
                    }
                    merged.insert(tmdb.clone(), m);
                }
            }
        }
        let records: Vec<TitleRecord> = order.iter().filter_map(|k| merged.remove(k)).collect();
        let entries = records
            .iter()
            .filter_map(|r| {
                let tmdb = r.ids.get("tmdb")?;
                let kind = match tmdb.split_once(':')?.0 {
                    "movie" => "movie",
                    "tv" => "tv",
                    _ => return None,
                };
                if (kind == "movie") != (r.kind == WorkKind::Movie) || r.titles.is_empty() {
                    return None;
                }
                Some(Entry {
                    kind,
                    tmdb: tmdb.clone(),
                    year: r.year,
                    titles: r.titles.clone(),
                    words: r
                        .titles
                        .iter()
                        .map(|t| words(t).into_iter().collect())
                        .collect(),
                    compact: r.titles.iter().map(|t| words(t).concat()).collect(),
                    details: details_json(r, tmdb),
                })
            })
            .collect();
        Self { entries }
    }

    /// Number of searchable records.
    #[must_use]
    pub fn len(&self) -> usize {
        self.entries.len()
    }

    /// `true` without records.
    #[must_use]
    pub fn is_empty(&self) -> bool {
        self.entries.is_empty()
    }

    fn search(&self, kind: &str, query: &str, year: Option<u16>) -> Value {
        let q = words(query);
        let compact = q.concat();
        let mut found: Vec<&Entry> = if q.is_empty() {
            Vec::new()
        } else {
            self.entries
                .iter()
                .filter(|e| e.kind == kind)
                .filter(|e| year.is_none() || e.year == year)
                .filter(|e| {
                    e.words.iter().any(|w| q.iter().all(|x| w.contains(x)))
                        || e.compact.contains(&compact)
                })
                .collect()
        };
        found.sort_by(|a, b| b.year.cmp(&a.year).then(a.tmdb.cmp(&b.tmdb)));
        found.truncate(20);
        let results: Vec<Value> = found
            .iter()
            .map(|e| {
                json!({
                    "kind": if e.kind == "movie" { "movie" } else { "show" },
                    "title": e.titles.get(1).unwrap_or(&e.titles[0]),
                    "original_title": e.titles[0],
                    "year": e.year,
                    "popularity": 0.0,
                    "original_language": e.details.get("original_language"),
                    "ids": { "tmdb": e.tmdb },
                })
            })
            .collect();
        json!({ "results": results })
    }
}

impl Provider for SyntheticTmdb {
    fn call(&mut self, request: &ProviderRequest) -> Result<Value, ProviderError> {
        let get = |k: &str| request.params.get(k).map(String::as_str);
        // `tmdb/details` (`kind`, `id`): what the catalogue knows beyond the
        // search result, as a details response would (META-014 pair
        // features: runtime, season list).
        if request.provider == "tmdb" && request.endpoint == "details" {
            let key = format!(
                "{}:{}",
                get("kind").unwrap_or_default(),
                get("id").unwrap_or_default()
            );
            return self
                .entries
                .iter()
                .find(|e| e.tmdb == key)
                .map(|e| e.details.clone())
                .ok_or_else(|| ProviderError::NotFound(request.key()));
        }
        // `tmdb/titles` (`kind`, `id`): every title the catalogue knows,
        // as TMDB's translations and alternative titles would (META-033).
        if request.provider == "tmdb" && request.endpoint == "titles" {
            let key = format!(
                "{}:{}",
                get("kind").unwrap_or_default(),
                get("id").unwrap_or_default()
            );
            return self
                .entries
                .iter()
                .find(|e| e.tmdb == key)
                .map(|e| json!({ "titles": e.titles }))
                .ok_or_else(|| ProviderError::NotFound(request.key()));
        }
        if request.provider != "tmdb" || request.endpoint != "search" {
            return Err(ProviderError::NotFound(request.key()));
        }
        let kind = match get("kind") {
            Some("movie") => "movie",
            Some("tv") => "tv",
            other => {
                return Err(ProviderError::BadRequest(format!(
                    "synthetic tmdb/search needs kind movie|tv, got {other:?}"
                )));
            }
        };
        let query = get("query").unwrap_or_default();
        let year = match get("year") {
            Some(y) => Some(
                y.parse()
                    .map_err(|_| ProviderError::BadRequest(format!("bad year {y:?}")))?,
            ),
            None => None,
        };
        Ok(self.search(kind, query, year))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn record(tmdb: &str, kind: WorkKind, year: u16, titles: &[&str]) -> TitleRecord {
        TitleRecord {
            ids: [("tmdb".to_owned(), tmdb.to_owned())].into(),
            kind,
            year: Some(year),
            titles: titles.iter().map(|t| (*t).to_owned()).collect(),
            ..Default::default()
        }
    }

    fn synthetic() -> SyntheticTmdb {
        SyntheticTmdb::new(&[
            record("movie:841", WorkKind::Movie, 1984, &["Dune", "Дюна"]),
            record("movie:438631", WorkKind::Movie, 2021, &["Dune", "Дюна"]),
            record(
                "movie:101",
                WorkKind::Movie,
                1994,
                &["Léon: The Professional", "Леон"],
            ),
            record("tv:70523", WorkKind::Series, 2017, &["Dark", "Тьма"]),
        ])
    }

    fn ids(v: &Value) -> Vec<&str> {
        v["results"]
            .as_array()
            .unwrap()
            .iter()
            .map(|r| r["ids"]["tmdb"].as_str().unwrap())
            .collect()
    }

    #[test]
    fn the_first_season_is_also_the_running_count() {
        assert_eq!(absolute(1, 16), Some(16));
        assert_eq!(
            absolute(2, 4),
            None,
            "the size of season 1 is not known here"
        );
        assert_eq!(absolute(0, 1), None, "a special");
    }

    #[test]
    fn synthetic_search_matches_words_kind_and_year() {
        let s = synthetic();
        assert_eq!(
            ids(&s.search("movie", "dune", None)),
            ["movie:438631", "movie:841"]
        );
        assert_eq!(ids(&s.search("movie", "Dune", Some(1984))), ["movie:841"]);
        assert_eq!(ids(&s.search("movie", "Leon", None)), ["movie:101"]);
        assert_eq!(ids(&s.search("movie", "Дюна", None)).len(), 2);
        assert!(ids(&s.search("movie", "Dark", None)).is_empty());
        assert_eq!(ids(&s.search("tv", "Тьма", None)), ["tv:70523"]);
        assert!(ids(&s.search("movie", "", None)).is_empty());
    }

    #[test]
    fn the_matcher_picks_the_year_and_groups_the_folder() {
        let mut s = synthetic();
        let case = CaseInput {
            files: [
                "Movies/Dune (2021)/Dune.2021.2160p.mkv",
                "Movies/Dune (2021)/Dune (2021)-trailer.mkv",
                "Movies/Dune (2021)/sample.mkv",
                "Shows/Dark/Season 1/Dark.S01E02.mkv",
            ]
            .iter()
            .map(|p| crate::corpus::InputFile {
                path: (*p).to_owned(),
                ..Default::default()
            })
            .collect(),
        };
        let out = Tmdb::default().recognize(&case, &mut s);
        let tmdb = |i: usize| {
            out[i]
                .work
                .as_ref()
                .and_then(|w| w.ids.tmdb.clone())
                .unwrap_or_default()
        };
        assert_eq!(tmdb(0), "movie:438631");
        assert_eq!(tmdb(1), "movie:438631", "the trailer is the movie's");
        assert_eq!(tmdb(2), "movie:438631", "the sample is the movie's");
        assert!(out[1].episodes.is_empty());
        assert_eq!(tmdb(3), "tv:70523");
        assert_eq!(
            out[3].episodes[0].tmdb,
            Some(SeasonEpisode {
                season: 1,
                episode: 2
            })
        );
        assert!(out[0].confidence >= 0.92, "{}", out[0].confidence);
    }
}
