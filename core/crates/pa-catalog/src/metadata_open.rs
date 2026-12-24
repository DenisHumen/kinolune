// SPDX-License-Identifier: MPL-2.0
//! Rare films and series (META-043, ADR-NNNN): what the open sources know
//! about a title TMDB has nothing or little about, and how one card is made
//! of several sources.
//!
//! - **A title TMDB does not find** is looked up on Wikidata by its names in
//!   any language. An entity that names a TMDB id is read from TMDB by it;
//!   one without becomes a card of its own ([`find`]). A series Wikidata
//!   does not know either is asked from TVmaze.
//! - **A TMDB card with gaps** (no description, no poster, no year or
//!   runtime) is completed by the entity with the same
//!   IMDb or TMDB id ([`fill`]).
//! - **Distillation** ([`distil`]): a value most sources agree on wins; when
//!   they all differ, the source of the highest priority; a lone source
//!   gives what it has. Each field remembers its source ([`Origin`]).
//!
//! Failures of these providers never fail a work: what they would add is
//! left out and asked again on a later run.

use std::collections::BTreeMap;

use pa_library::rusqlite::{Transaction, params};
use pa_metadata::fetch::FetchError;
use pa_metadata::tvmaze::{self, Lookup, TvMazeClient};
use pa_metadata::wikimedia::{
    Article, COMMONS, Entity, Picture, WIKIDATA, WIKIPEDIA, WikimediaClient, WorkId,
};
use pa_recognition::title::{TitleKey, TitleRecord, WorkKind};

use super::{ACCEPT, AUTO, MAX_QUERIES, MatchSignals, WorkInfo, YEAR_SLACK, rank_all, round3};
use crate::Error;

const T: &str = "pa_catalog::metadata";

/// Languages whose names a file may carry; the metadata language comes
/// first ([`languages`]).
const LANGUAGES: [&str; 16] = [
    "en", "ru", "uk", "fr", "es", "pt", "de", "it", "hi", "ta", "te", "ml", "bn", "ar", "yo", "ig",
];

/// Entities read for one search.
const MAX_ENTITIES: usize = 8;
/// Genres and people a card takes.
const MAX_GENRES: usize = 5;
const MAX_DIRECTORS: usize = 3;
const MAX_ACTORS: usize = 20;

/// Highest confidence of a match that rests on the name alone, without the
/// year or the running time of the file: the user is asked to look at it.
const NAME_ONLY: f64 = 0.85;

/// A gap of a card the open sources may fill.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub(crate) struct Gaps {
    pub overview: bool,
    pub poster: bool,
    pub year: bool,
    pub runtime: bool,
}

impl Gaps {
    /// Everything is missing: a card without TMDB.
    pub const ALL: Self = Self {
        overview: true,
        poster: true,
        year: true,
        runtime: true,
    };

    pub fn any(self) -> bool {
        self.overview || self.poster || self.year || self.runtime
    }
}

/// What the open sources said about a work.
#[derive(Debug, Clone, Default, PartialEq)]
pub(crate) struct OpenCard {
    pub entity: Option<Entity>,
    pub show: Option<tvmaze::Show>,
    pub article: Option<Article>,
    pub poster: Option<Picture>,
    pub backdrop: Option<Picture>,
    pub genres: Vec<String>,
    /// `(entity id, name)`.
    pub directors: Vec<(String, String)>,
    pub cast: Vec<(String, String)>,
}

impl OpenCard {
    pub fn is_empty(&self) -> bool {
        self.entity.is_none() && self.show.is_none()
    }

    /// Title in `lang`.
    pub fn label(&self, lang: &str) -> Option<&str> {
        self.entity.as_ref()?.labels.get(lang).map(String::as_str)
    }

    /// The best title for a card in `lang`, and its source.
    pub fn title(&self, lang: &str) -> Option<(&str, &'static str)> {
        let of_entity = self.entity.as_ref().and_then(|e| {
            self.label(lang)
                .or_else(|| self.label("en"))
                .or_else(|| self.label("mul"))
                .or(e.original_title.as_ref().map(|(_, t)| t.as_str()))
                .or(e.labels.values().next().map(String::as_str))
        });
        of_entity.map(|t| (t, WIKIDATA)).or_else(|| {
            let s = self.show.as_ref()?;
            (!s.name.trim().is_empty()).then_some((s.name.as_str(), tvmaze::PROVIDER))
        })
    }
}

/// Where a field came from.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Origin {
    pub field: &'static str,
    pub provider: &'static str,
    pub url: Option<String>,
    pub credit: Option<String>,
    pub agreed: usize,
}

impl Origin {
    pub fn new(field: &'static str, provider: &'static str, url: Option<String>) -> Self {
        Self {
            field,
            provider,
            url,
            credit: None,
            agreed: 1,
        }
    }
}

/// One value of several sources, `claims` in the order of their priority:
/// the value the most sources agree on ([`same`] value), a tie goes to the
/// higher priority. Returns the best source of that value, the value as it
/// gives it, and how many agree.
pub(crate) fn distil<S: Copy, V: Clone>(
    claims: &[(S, V)],
    same: impl Fn(&V, &V) -> bool,
) -> Option<(S, V, usize)> {
    let mut best: Option<(usize, usize)> = None;
    for (i, (_, value)) in claims.iter().enumerate() {
        let votes = claims.iter().filter(|(_, v)| same(value, v)).count();
        if best.is_none_or(|(_, most)| votes > most) {
            best = Some((i, votes));
        }
    }
    let (i, votes) = best?;
    Some((claims[i].0, claims[i].1.clone(), votes))
}

/// Two running times of the same film: three minutes or 5 % apart (credits
/// cut, PAL speed).
pub(crate) fn same_runtime(a: &u32, b: &u32) -> bool {
    let gap = a.abs_diff(*b);
    gap <= 3 || gap * 20 <= *a.max(b)
}

/// `lang` first, then [`LANGUAGES`].
fn languages(lang: &str) -> Vec<&str> {
    let mut out = vec![lang];
    out.extend(LANGUAGES.iter().filter(|l| **l != lang));
    out
}

/// Runs a request; a failure is logged and gives nothing.
fn quiet<R: Default>(work: &WorkInfo, what: &str, r: Result<R, FetchError>) -> R {
    r.unwrap_or_else(|e| {
        tracing::debug!(target: T, work = work.id, "{what}: {e}");
        R::default()
    })
}

/// As [`quiet`], for a search: remembers in `missed` that the source did not
/// answer, so that «not found» is not believed for a week.
fn heard<R: Default>(
    work: &WorkInfo,
    what: &str,
    r: Result<R, FetchError>,
    missed: &mut Option<String>,
) -> R {
    if let Err(e) = &r
        && !matches!(e, FetchError::NotFound { .. })
    {
        *missed = Some(format!("{what}: {e}"));
    }
    quiet(work, what, r)
}

fn record(e: &Entity) -> TitleRecord {
    TitleRecord {
        kind: if e.series {
            WorkKind::Series
        } else {
            WorkKind::Movie
        },
        year: e.year.and_then(|y| u16::try_from(y).ok()),
        runtime_min: e.runtime_min,
        titles: e.titles(),
        ..Default::default()
    }
}

/// A work the open sources recognised.
pub(crate) struct Found {
    pub card: OpenCard,
    /// `None` when the work was read by its known id.
    pub confidence: Option<f64>,
    pub signals: MatchSignals,
}

/// The film or series `work` is, by its known ids or its names: Wikidata,
/// then TVmaze for a series.
pub(crate) fn find(
    wikimedia: Option<&WikimediaClient>,
    tvmaze: Option<&TvMazeClient>,
    work: &WorkInfo,
    lang: &str,
    missed: &mut Option<String>,
) -> Option<Found> {
    let series = work.kind != "movie";
    if let Some(client) = wikimedia {
        let langs = languages(lang);
        let known = work
            .wikidata_id
            .clone()
            .filter(|_| !work.rescore)
            .or_else(|| {
                let imdb = work.imdb_id.as_deref()?;
                heard(
                    work,
                    "Wikidata by id",
                    client.find(WorkId::Imdb(imdb)),
                    missed,
                )
            });
        if let Some(id) = known {
            let entity = heard(work, "Wikidata", client.entities(&[id], &langs), missed)
                .into_iter()
                .find(|e| e.series == series);
            if let Some(e) = entity {
                let signals = signals(work, WIKIDATA, &e.titles(), e.year, 1.0, "id");
                return Some(Found {
                    card: OpenCard {
                        entity: Some(e),
                        ..Default::default()
                    },
                    confidence: None,
                    signals,
                });
            }
        }
        if let Some(found) = search(client, work, series, &langs, missed) {
            return Some(found);
        }
    }
    if series && let Some(client) = tvmaze {
        return search_tvmaze(client, work, missed);
    }
    None
}

fn signals(
    work: &WorkInfo,
    provider: &str,
    titles: &[String],
    year: Option<u32>,
    score: f64,
    tier: &str,
) -> MatchSignals {
    MatchSignals {
        provider: provider.to_owned(),
        title: round3(score),
        tier: tier.to_owned(),
        matched_title: titles.first().cloned(),
        file_year: work.year,
        year: year.map(i64::from),
        file_kind: work.kind.clone(),
        kind: if work.kind == "movie" { "movie" } else { "tv" }.to_owned(),
        ..Default::default()
    }
}

fn search(
    client: &WikimediaClient,
    work: &WorkInfo,
    series: bool,
    langs: &[&str],
    missed: &mut Option<String>,
) -> Option<Found> {
    let mut seen: Vec<String> = Vec::new();
    let mut entities: Vec<Entity> = Vec::new();
    let mut best: Option<Found> = None;
    for title in work.titles.iter().take(MAX_QUERIES) {
        let ids: Vec<String> = heard(
            work,
            "Wikidata search",
            client.search(title, series),
            missed,
        )
        .into_iter()
        .filter(|i| !seen.contains(i))
        .take(MAX_ENTITIES)
        .collect();
        if ids.is_empty() {
            continue;
        }
        seen.extend(ids.iter().cloned());
        entities.extend(
            heard(work, "Wikidata", client.entities(&ids, langs), missed)
                .into_iter()
                .filter(|e| e.series == series)
                // Another year is another film; nobody asks the user about
                // a remake here, TMDB's candidates are in the inbox.
                .filter(|e| {
                    series
                        || work
                            .year
                            .zip(e.year)
                            .is_none_or(|(a, b)| a.abs_diff(i64::from(b)) <= YEAR_SLACK)
                }),
        );
        // Those of the file's year first: an entry nobody dated would tie
        // with the film of the same name and the right year.
        let dated: Vec<&Entity> = entities
            .iter()
            .filter(|e| {
                work.year
                    .zip(e.year)
                    .is_some_and(|(a, b)| a.abs_diff(i64::from(b)) <= 1)
            })
            .collect();
        let rank = |of: Vec<&Entity>| {
            let records: Vec<TitleRecord> = of.iter().map(|e| record(e)).collect();
            rank_all(&work.query(), &records)
                .filter(|r| r.score >= ACCEPT)
                .map(|r| (of[r.best].clone(), r))
        };
        let Some((entity, ranked)) = rank(dated).or_else(|| rank(entities.iter().collect())) else {
            continue;
        };
        let mut signals = ranked.signals.into_iter().next().unwrap_or_default();
        signals.provider = WIKIDATA.to_owned();
        signals.query = Some(title.clone());
        let year = work
            .year
            .zip(entity.year)
            .is_some_and(|(a, b)| a.abs_diff(i64::from(b)) <= 1);
        let length = signals.duration_error.is_some_and(|e| e <= 0.05);
        let confidence = if year || length {
            ranked.score
        } else {
            ranked.score.min(NAME_ONLY)
        };
        let done = confidence >= AUTO;
        if best
            .as_ref()
            .and_then(|b| b.confidence)
            .is_none_or(|c| confidence > c)
        {
            best = Some(Found {
                card: OpenCard {
                    entity: Some(entity),
                    ..Default::default()
                },
                confidence: Some(confidence),
                signals,
            });
        }
        if done {
            break;
        }
    }
    best
}

fn key(title: &str) -> String {
    TitleKey::new(title).loose
}

/// The series TVmaze has under one of the work's names, if its year does
/// not speak against it.
fn search_tvmaze(
    client: &TvMazeClient,
    work: &WorkInfo,
    missed: &mut Option<String>,
) -> Option<Found> {
    let names: Vec<String> = work.titles.iter().map(|t| key(t)).collect();
    for title in work.titles.iter().take(MAX_QUERIES) {
        let mut hits: Vec<tvmaze::Show> =
            heard(work, "TVmaze search", client.search(title), missed)
                .into_iter()
                .map(|h| h.show)
                .filter(|s| {
                    let name = key(&s.name);
                    !name.is_empty() && names.contains(&name)
                })
                .filter(|s| {
                    work.year
                        .zip(s.year())
                        .is_none_or(|(a, b)| a.abs_diff(i64::from(b)) <= 1)
                })
                .collect();
        // Several series of one name and nothing to tell them apart.
        if hits.len() != 1 {
            continue;
        }
        let show = hits.remove(0);
        let confidence = if work.year.is_some() && show.year().is_some() {
            AUTO
        } else {
            NAME_ONLY
        };
        let signals = signals(
            work,
            tvmaze::PROVIDER,
            std::slice::from_ref(&show.name),
            show.year(),
            confidence,
            "exact",
        );
        return Some(Found {
            card: OpenCard {
                show: Some(show),
                ..Default::default()
            },
            confidence: Some(confidence),
            signals,
        });
    }
    None
}

/// The entity of a work TMDB matched: by its IMDb id, else its TMDB id.
pub(crate) fn of_tmdb(
    client: &WikimediaClient,
    work: &WorkInfo,
    imdb: Option<&str>,
    tmdb: WorkId<'_>,
    lang: &str,
) -> OpenCard {
    let id = imdb
        .and_then(|i| quiet(work, "Wikidata by id", client.find(WorkId::Imdb(i))))
        .or_else(|| quiet(work, "Wikidata by id", client.find(tmdb)));
    let entity = id.and_then(|id| {
        quiet(work, "Wikidata", client.entities(&[id], &languages(lang)))
            .into_iter()
            .next()
    });
    OpenCard {
        entity,
        ..Default::default()
    }
}

/// Fills `gaps` of a card: the description of the article in `lang`, else
/// in English, else in the original language; pictures of Commons; with
/// `people` also the genres and people by name. A series without a
/// description is asked from TVmaze.
pub(crate) fn fill(
    wikimedia: Option<&WikimediaClient>,
    tvmaze: Option<&TvMazeClient>,
    work: &WorkInfo,
    lang: &str,
    gaps: Gaps,
    people: bool,
    card: &mut OpenCard,
) {
    if let (Some(client), Some(e)) = (wikimedia, card.entity.clone()) {
        if gaps.overview {
            let original = e.original_title.as_ref().map(|(l, _)| l.as_str());
            let mut tried: Vec<&str> = Vec::new();
            for l in [Some(lang), Some("en"), original].into_iter().flatten() {
                if tried.contains(&l) {
                    continue;
                }
                tried.push(l);
                if let Some(title) = e.articles.get(l) {
                    card.article = quiet(work, "Wikipedia", client.article(l, title));
                }
                if card.article.is_some() {
                    break;
                }
            }
        }
        if gaps.poster {
            let picture = |f: &Option<String>| -> Option<Picture> {
                quiet(work, "Commons", client.picture(f.as_deref()?))
            };
            card.poster = picture(&e.poster);
            // The picture of a film may be a still or a premiere: a wide
            // one is a backdrop, not a poster.
            if let Some(p) = picture(&e.image) {
                if !p.is_portrait() {
                    card.backdrop = Some(p);
                } else if card.poster.is_none() {
                    card.poster = Some(p);
                }
            }
        }
        if people {
            let take = |ids: &[String], n: usize| ids.iter().take(n).cloned().collect::<Vec<_>>();
            let genres = take(&e.genres, MAX_GENRES);
            let directors = take(&e.directors, MAX_DIRECTORS);
            let cast = take(&e.cast, MAX_ACTORS);
            let all = [&genres[..], &directors[..], &cast[..]].concat();
            let names: BTreeMap<String, String> = quiet(
                work,
                "Wikidata names",
                client.labels(&all, &[lang, "en", "mul"]),
            );
            let named = |ids: Vec<String>| -> Vec<(String, String)> {
                ids.into_iter()
                    .filter_map(|id| {
                        let name = names.get(&id)?.clone();
                        Some((id, name))
                    })
                    .collect()
            };
            card.genres = named(genres).into_iter().map(|(_, g)| genre(&g)).collect();
            card.genres.dedup();
            card.directors = named(directors);
            card.cast = named(cast);
        }
    }
    if work.kind != "movie"
        && gaps.overview
        && card.article.is_none()
        && card.show.is_none()
        && let Some(client) = tvmaze
    {
        let imdb = card
            .entity
            .as_ref()
            .and_then(|e| e.imdb.clone())
            .or_else(|| work.imdb_id.clone());
        card.show = imdb
            .as_deref()
            .and_then(|i| quiet(work, "TVmaze by id", client.lookup(Lookup::Imdb(i))));
    }
}

/// `drama film` → `Drama`: Wikidata names the genres of films as kinds of
/// films, the other providers do not.
fn genre(name: &str) -> String {
    let name = name.trim();
    let name = ["television series", "film"]
        .iter()
        .find_map(|s| name.strip_suffix(s))
        .map(str::trim)
        .filter(|n| !n.is_empty())
        .unwrap_or(name);
    let mut chars = name.chars();
    match chars.next() {
        Some(c) if c.is_ascii() => c.to_uppercase().chain(chars).collect(),
        _ => name.to_owned(),
    }
}

/// Description of the card and its origin: the article, else TVmaze.
pub(crate) fn overview(card: &OpenCard) -> Option<(String, Origin)> {
    if let Some(a) = &card.article {
        let mut o = Origin::new("overview", WIKIPEDIA, Some(a.url.clone()));
        o.credit = Some("CC BY-SA 4.0".to_owned());
        return Some((a.text.clone(), o));
    }
    let show = card.show.as_ref()?;
    let text = tvmaze::plain_text(show.summary.as_deref()?);
    if text.is_empty() {
        return None;
    }
    let mut o = Origin::new("overview", tvmaze::PROVIDER, Some(show_url(show)));
    o.credit = Some("CC BY-SA 4.0".to_owned());
    Some((text, o))
}

pub(crate) fn show_url(show: &tvmaze::Show) -> String {
    format!("https://www.tvmaze.com/shows/{}", show.id)
}

pub(crate) fn picture_origin(field: &'static str, p: &Picture) -> Origin {
    Origin {
        credit: Some(p.credit()),
        ..Origin::new(field, COMMONS, Some(p.page.clone()))
    }
}

/// Rewrites the Wikidata people of a work.
pub(crate) fn set_people(
    tx: &Transaction<'_>,
    work: i64,
    directors: &[(String, String)],
    cast: &[(String, String)],
) -> Result<(), Error> {
    tx.execute(
        "DELETE FROM work_credits WHERE work_id = ?1 AND provider = 'wikidata'",
        [work],
    )?;
    let mut insert = tx.prepare(
        "INSERT OR IGNORE INTO work_credits
             (work_id, provider, role, position, person_ref, name, job)
         VALUES (?1, 'wikidata', ?2, ?3, ?4, ?5, ?6)",
    )?;
    for (role, job, people) in [("cast", None, cast), ("crew", Some("Director"), directors)] {
        for (i, (id, name)) in (0_i64..).zip(people) {
            insert.execute(params![work, role, i, id, name, job])?;
        }
    }
    Ok(())
}

/// Remembers where the fields of `work` came from; fields this run gave
/// nothing for keep what they had.
pub(crate) fn set_origins(
    tx: &Transaction<'_>,
    work: i64,
    origins: &[Origin],
) -> Result<(), Error> {
    for o in origins {
        tx.execute(
            "INSERT INTO work_field_sources (work_id, field, provider, url, credit, agreed)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6)
             ON CONFLICT (work_id, field) DO UPDATE SET provider = excluded.provider,
                 url = excluded.url, credit = excluded.credit, agreed = excluded.agreed",
            params![
                work,
                o.field,
                o.provider,
                o.url,
                o.credit,
                i64::try_from(o.agreed).unwrap_or(1)
            ],
        )?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sources_that_disagree_give_the_value_most_of_them_have() {
        let same = |a: &u32, b: &u32| a == b;
        // Two of three agree against the first one.
        assert_eq!(
            distil(
                &[("tmdb", 1959), ("wikidata", 1957), ("tvmaze", 1957)],
                same
            ),
            Some(("wikidata", 1957, 2))
        );
        // Nobody agrees: the order of priority decides.
        assert_eq!(
            distil(&[("tmdb", 1959), ("wikidata", 1957)], same),
            Some(("tmdb", 1959, 1))
        );
        // A lone source gives its value; no source gives none.
        assert_eq!(
            distil(&[("wikidata", 1973)], same),
            Some(("wikidata", 1973, 1))
        );
        assert_eq!(distil::<&str, u32>(&[], same), None);
    }

    #[test]
    fn close_running_times_are_one_value_of_the_best_source() {
        assert_eq!(
            distil(
                &[("tmdb", 60), ("wikidata", 89), ("file", 85)],
                same_runtime
            ),
            Some(("wikidata", 89, 2))
        );
        assert!(!same_runtime(&90, &110));
    }

    #[test]
    fn genres_of_wikidata_read_like_those_of_the_others() {
        assert_eq!(genre("drama film"), "Drama");
        assert_eq!(genre("comedy"), "Comedy");
        assert_eq!(genre("film"), "Film");
        assert_eq!(genre("драма"), "драма");
    }
}
