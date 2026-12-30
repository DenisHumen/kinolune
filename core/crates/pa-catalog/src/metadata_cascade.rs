// SPDX-License-Identifier: MPL-2.0
//! The title cascade of META-041: Russian and Ukrainian titles that no
//! database knows as written.
//!
//! The TMDB search by the work's titles and their variants (cleaned of
//! service words, transliterated — [`super::with_variants`]) runs first.
//! When it finds nothing, or a match below [`AUTO`], the cascade asks the
//! databases that know the title in the file's language:
//!
//! 0. the anime-offline-database on the device (no request): the one entry
//!    whose Russian or Ukrainian title is that title gives the MAL id and
//!    the names. It is sure of an anime work, or of a film of the same
//!    year; otherwise Shikimori is asked too;
//! 1. Shikimori by the Russian title without service words (Russian
//!    titles; ADR-0142 allows Shikimori): the result whose Russian title
//!    is that title gives the MAL id and the romaji name;
//! 2. AniList: by that MAL id, or — an anime work Shikimori does not know —
//!    by the transliterated title, ranked against the work's titles; then,
//!    while no database is sure, Kitsu and MyAnimeList (through Jikan) by
//!    the same title: a second database naming the same entry (MAL id, or a
//!    shared title) makes the cascade sure, one naming another entry ends it;
//! 3. TMDB by the names those databases give — English, romaji and the
//!    Japanese title, then synonyms (at most [`MAX_NAMES`]) — ranked
//!    against them.
//!
//! The decision: the file's own title found in one database and the same
//! work named by a second one is **agreement**, an automatic decision
//! ([`AUTO`]). A match TMDB found by the title itself (below [`AUTO`]) is
//! confirmed when the Anime-Lists mapping of the MAL id, or the TMDB search
//! by the other database's names, names the same TMDB work. A work TMDB did
//! not find gets the TMDB work found by the other database's names: `auto`
//! when the Russian title is Shikimori's whole title (or AniList ranked the
//! transliteration [`AUTO`]) and TMDB ranks those names [`AUTO`], otherwise
//! `auto_review` with what was found. Databases that disagree confirm
//! nothing: the work stays as the first search left it.
//!
//! A Cyrillic title nobody above knows is translated to English on the
//! device ([`crate::TitleTranslator`], ADR-0238) and searched on TMDB. A
//! translation alone is a guess, so such a work is `auto_review` unless
//! something else speaks for it: the year of the file with a title of two
//! words or a work made in Russian or Ukrainian, or AniList naming the same
//! TMDB work of an anime.
//!
//! Only works with a Cyrillic title, or anime, enter the cascade: a Latin
//! film or series sends no request here. Every request goes through the
//! provider clients, which keep their rate limits and caches; a failed
//! request ends the cascade, and the work stays as it was (offline the
//! TMDB search fails first and the cascade does not run at all).

use pa_anime_mappings::offline_db::OfflineEntry;
use pa_anime_mappings::{IdRef, MappingIndex};
use pa_metadata::anilist::{AniListClient, Media};
use pa_metadata::fetch::FetchError;
use pa_metadata::jikan::{self, JikanClient};
use pa_metadata::kitsu::{self, KitsuClient};
use pa_metadata::shikimori::{AnimeShort, ShikimoriClient};
use pa_metadata::tmdb::{MediaKind, TmdbClient};
use pa_recognition::title::variants::{VariantKind, clean_query, is_cyrillic, search_variants};
use serde_json::json;

use super::{
    ACCEPT, AUTO, Failure, SearchDecision, TitleRecord, WorkKind, WorkQuery, fetch_failure, rank,
    round3, tmdb_kind,
};

/// Confidence of a work found through one database's names that a second
/// database does not confirm: below [`AUTO`], so it is `auto_review`.
const CHAIN: f64 = 0.9;

/// What the cascade asks the providers.
pub(super) trait Sources {
    /// TMDB search and ranking of `work` (its titles are the queries).
    fn tmdb(&mut self, work: &WorkQuery) -> Result<SearchDecision, Failure>;
    /// Entries of the local anime database with this Russian or Ukrainian
    /// title; no database: none.
    fn local(&self, title: &str) -> Vec<AnimeHit>;
    /// Shikimori search; no client: no results.
    fn shikimori(&mut self, query: &str) -> Result<Vec<AnimeShort>, Failure>;
    /// AniList entry by MAL id; no client or no entry: `None`.
    fn anilist_by_mal(&mut self, mal: u64) -> Result<Option<AnimeHit>, Failure>;
    /// Search of an anime database; no client: no results.
    fn anime_search(&mut self, db: AnimeSource, query: &str) -> Result<Vec<AnimeHit>, Failure>;
    /// The TMDB work the Anime-Lists mapping gives a MAL id, if any.
    fn tmdb_of_mal(&self, mal: u64) -> Option<(MediaKind, u64)>;
    /// The MAL id the mapping gives a Kitsu id, if any.
    fn mal_of_kitsu(&self, kitsu: u64) -> Option<u64>;
    /// English translations of a Russian or Ukrainian title, the surest
    /// first; no translator: none.
    fn translate(&self, _title: &str) -> Vec<String> {
        Vec::new()
    }
}

/// An anime database the cascade searches by a transliterated title, in
/// the order asked.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum AnimeSource {
    /// AniList.
    AniList,
    /// Kitsu.
    Kitsu,
    /// MyAnimeList through Jikan.
    Jikan,
}

impl AnimeSource {
    /// Every database, in the order asked.
    pub const ALL: [AnimeSource; 3] =
        [AnimeSource::AniList, AnimeSource::Kitsu, AnimeSource::Jikan];

    /// Provider id (`anilist`, `kitsu`, `jikan`).
    pub fn name(self) -> &'static str {
        match self {
            AnimeSource::AniList => "anilist",
            AnimeSource::Kitsu => "kitsu",
            AnimeSource::Jikan => "jikan",
        }
    }
}

/// An anime entry of any of the [`AnimeSource`]s, as the cascade needs it.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct AnimeHit {
    /// Id in its own database.
    pub id: u64,
    /// MyAnimeList id, if known.
    pub mal: Option<u64>,
    /// Kitsu id, if known.
    pub kitsu: Option<u64>,
    /// A film.
    pub movie: bool,
    /// A TV series (`TV`, `TV_SHORT`).
    pub tv: bool,
    /// Year of the first air date.
    pub year: Option<u32>,
    /// English, romaji, Japanese, then other names; each once.
    pub titles: Vec<String>,
}

impl AnimeHit {
    fn record(&self) -> TitleRecord {
        TitleRecord {
            kind: if self.movie {
                WorkKind::Movie
            } else {
                WorkKind::Series
            },
            anime: true,
            year: self.year.and_then(|y| u16::try_from(y).ok()),
            titles: self.titles.clone(),
            ..Default::default()
        }
    }

    /// The same entry: the same MAL id, or (without both ids) a shared
    /// title.
    fn same(&self, other: &AnimeHit) -> bool {
        if let (Some(a), Some(b)) = (self.mal, other.mal) {
            return a == b;
        }
        let key = |t: &String| t.trim().to_lowercase();
        self.titles
            .iter()
            .any(|a| other.titles.iter().any(|b| key(a) == key(b)))
    }
}

/// Titles best first, each once, empty ones dropped.
fn titles<'a>(names: impl IntoIterator<Item = &'a str>) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for t in names {
        let t = t.trim();
        if !t.is_empty() && !out.iter().any(|o| o == t) {
            out.push(t.to_owned());
        }
    }
    out
}

impl From<&Media> for AnimeHit {
    fn from(m: &Media) -> Self {
        let t = &m.title;
        let main = [&t.english, &t.romaji, &t.native].into_iter().flatten();
        AnimeHit {
            id: m.id,
            mal: m.id_mal,
            kitsu: None,
            movie: m.is_movie(),
            tv: super::is_tv_format(m),
            year: m.year(),
            titles: titles(main.chain(m.synonyms.iter()).map(String::as_str)),
        }
    }
}

impl From<&OfflineEntry> for AnimeHit {
    fn from(e: &OfflineEntry) -> Self {
        // The main title first; the Russian and Ukrainian ones are the
        // file's own and find nothing new. Short synonyms (`AoT`) name
        // other works too.
        let names = e.synonyms.iter().map(String::as_str);
        let names = names.filter(|t| !is_cyrillic(t) && t.chars().count() > 4);
        AnimeHit {
            id: e.ids.anidb.map_or(0, u64::from),
            mal: e.ids.mal.map(u64::from),
            kitsu: e.ids.kitsu.map(u64::from),
            movie: e.kind == "MOVIE",
            tv: e.kind == "TV",
            year: e.year.map(u32::from),
            titles: titles(std::iter::once(e.title.as_str()).chain(names)),
        }
    }
}

impl From<&kitsu::Anime> for AnimeHit {
    fn from(a: &kitsu::Anime) -> Self {
        let id = a.kitsu_id().unwrap_or_default();
        AnimeHit {
            id,
            mal: None,
            kitsu: Some(id),
            movie: a.is_movie(),
            tv: a.attributes.subtype.as_deref() == Some("TV"),
            year: a.year(),
            titles: titles(a.all_titles()),
        }
    }
}

impl From<&jikan::Anime> for AnimeHit {
    fn from(a: &jikan::Anime) -> Self {
        AnimeHit {
            id: a.mal_id,
            mal: Some(a.mal_id),
            kitsu: None,
            movie: a.is_movie(),
            tv: a.kind.as_deref() == Some("TV"),
            year: a.first_year(),
            titles: titles(a.all_titles()),
        }
    }
}

/// The provider clients of a metadata run.
pub(super) struct Live<'a> {
    pub tmdb: &'a TmdbClient,
    pub shikimori: Option<&'a ShikimoriClient>,
    pub anilist: Option<&'a AniListClient>,
    pub kitsu: Option<&'a KitsuClient>,
    pub jikan: Option<&'a JikanClient>,
    pub mappings: Option<&'a MappingIndex>,
    pub titles: Option<&'a crate::AnimeTitles>,
    /// The entry the local database already recognised the work as.
    pub known: Option<AnimeHit>,
    pub translator: Option<&'a dyn crate::TitleTranslator>,
}

impl Sources for Live<'_> {
    fn tmdb(&mut self, work: &WorkQuery) -> Result<SearchDecision, Failure> {
        super::tmdb_search(self.tmdb, work)
    }

    fn local(&self, title: &str) -> Vec<AnimeHit> {
        match &self.known {
            Some(k) => vec![k.clone()],
            None => self
                .titles
                .map(|t| t.by_cyrillic_title(title).map(AnimeHit::from).collect())
                .unwrap_or_default(),
        }
    }

    fn shikimori(&mut self, query: &str) -> Result<Vec<AnimeShort>, Failure> {
        match self.shikimori {
            Some(s) => s.search(query).map_err(fetch_failure),
            None => Ok(Vec::new()),
        }
    }

    fn anilist_by_mal(&mut self, mal: u64) -> Result<Option<AnimeHit>, Failure> {
        match self.anilist.map(|a| a.media_by_mal(mal)) {
            None | Some(Err(FetchError::NotFound { .. })) => Ok(None),
            Some(Ok(m)) => Ok(Some(AnimeHit::from(&m))),
            Some(Err(e)) => Err(fetch_failure(e)),
        }
    }

    fn anime_search(&mut self, db: AnimeSource, query: &str) -> Result<Vec<AnimeHit>, Failure> {
        fn hits<T>(found: Vec<T>) -> Vec<AnimeHit>
        where
            for<'x> AnimeHit: From<&'x T>,
        {
            found.iter().map(AnimeHit::from).collect()
        }
        let found = match db {
            AnimeSource::AniList => self.anilist.map(|a| a.search(query).map(hits)),
            AnimeSource::Kitsu => self.kitsu.map(|k| k.search(query).map(hits)),
            AnimeSource::Jikan => self.jikan.map(|j| j.search(query).map(hits)),
        };
        found.unwrap_or(Ok(Vec::new())).map_err(fetch_failure)
    }

    fn tmdb_of_mal(&self, mal: u64) -> Option<(MediaKind, u64)> {
        tmdb_of_mal(self.mappings?, mal)
    }

    fn mal_of_kitsu(&self, kitsu: u64) -> Option<u64> {
        mal_of_kitsu(self.mappings?, kitsu)
    }

    fn translate(&self, title: &str) -> Vec<String> {
        self.translator
            .map(|t| t.translate(title))
            .unwrap_or_default()
    }
}

/// The TMDB work the Anime-Lists mapping gives a MAL id, if any.
pub fn tmdb_of_mal(mappings: &MappingIndex, mal: u64) -> Option<(MediaKind, u64)> {
    let record = mappings.find(IdRef::Mal(u32::try_from(mal).ok()?))?;
    crate::shikimori_fallback::tmdb_of(record)
}

/// The MAL id the mapping gives a Kitsu id, if any.
pub fn mal_of_kitsu(mappings: &MappingIndex, kitsu: u64) -> Option<u64> {
    let record = mappings.find(IdRef::Kitsu(u32::try_from(kitsu).ok()?))?;
    record.ids.mal.map(u64::from)
}

/// What the cascade decided.
#[derive(Debug, Clone, PartialEq)]
pub struct Verdict {
    /// TMDB id of the work (of the work's TMDB kind).
    pub tmdb: u64,
    /// Match confidence: [`AUTO`] and above when two databases agree.
    pub confidence: f64,
    /// Databases that named the work, in the order asked.
    pub agreed: Vec<&'static str>,
    /// The query that found the TMDB work.
    pub query: String,
    /// The query is a translation of the title.
    pub translated: bool,
}

/// What the cascade asks, for runs outside the library (`pa-eval` on
/// recorded or synthetic answers): no failures — a missing answer is
/// "nothing found".
pub trait CascadeSources {
    /// TMDB search and ranking of `work` (its titles are the queries).
    fn tmdb(&mut self, work: &WorkQuery) -> SearchDecision;
    /// Entries of the local anime database with this Russian or Ukrainian
    /// title.
    fn local(&self, title: &str) -> Vec<AnimeHit>;
    /// Shikimori search.
    fn shikimori(&mut self, query: &str) -> Vec<AnimeShort>;
    /// AniList entry by MAL id.
    fn anilist_by_mal(&mut self, mal: u64) -> Option<AnimeHit>;
    /// Search of an anime database.
    fn anime_search(&mut self, db: AnimeSource, query: &str) -> Vec<AnimeHit>;
    /// The TMDB work the Anime-Lists mapping gives a MAL id.
    fn tmdb_of_mal(&self, mal: u64) -> Option<(MediaKind, u64)>;
    /// The MAL id the mapping gives a Kitsu id.
    fn mal_of_kitsu(&self, kitsu: u64) -> Option<u64>;
    /// English translations of a Russian or Ukrainian title.
    fn translate(&self, _title: &str) -> Vec<String> {
        Vec::new()
    }
}

struct Infallible<'a>(&'a mut dyn CascadeSources);

impl Sources for Infallible<'_> {
    fn tmdb(&mut self, work: &WorkQuery) -> Result<SearchDecision, Failure> {
        Ok(self.0.tmdb(work))
    }
    fn local(&self, title: &str) -> Vec<AnimeHit> {
        self.0.local(title)
    }
    fn shikimori(&mut self, query: &str) -> Result<Vec<AnimeShort>, Failure> {
        Ok(self.0.shikimori(query))
    }
    fn anilist_by_mal(&mut self, mal: u64) -> Result<Option<AnimeHit>, Failure> {
        Ok(self.0.anilist_by_mal(mal))
    }
    fn anime_search(&mut self, db: AnimeSource, query: &str) -> Result<Vec<AnimeHit>, Failure> {
        Ok(self.0.anime_search(db, query))
    }
    fn tmdb_of_mal(&self, mal: u64) -> Option<(MediaKind, u64)> {
        self.0.tmdb_of_mal(mal)
    }
    fn mal_of_kitsu(&self, kitsu: u64) -> Option<u64> {
        self.0.mal_of_kitsu(kitsu)
    }
    fn translate(&self, title: &str) -> Vec<String> {
        self.0.translate(title)
    }
}

/// The title cascade of the metadata run (META-041) on
/// `sources`: for `work`, whose TMDB search by its own titles gave `first`
/// (TMDB id and score, below [`AUTO`]) or nothing.
pub fn title_cascade(
    work: &WorkQuery,
    first: Option<(u64, f64)>,
    sources: &mut dyn CascadeSources,
    trace: &mut serde_json::Value,
) -> Option<Verdict> {
    run(work, first, &mut Infallible(sources), trace)
        .ok()
        .flatten()
}

/// The cascade for `work`, whose TMDB search by its own titles gave
/// `first` (TMDB id and score, below [`AUTO`]) or nothing. `trace` gets
/// what was asked and found, for the match explanation.
pub(super) fn run(
    work: &WorkQuery,
    first: Option<(u64, f64)>,
    src: &mut dyn Sources,
    trace: &mut serde_json::Value,
) -> Result<Option<Verdict>, Failure> {
    let Some(main) = work.titles.first() else {
        return Ok(None);
    };
    let clean = clean_query(main);
    let cyrillic = is_cyrillic(&clean.title);
    if !cyrillic && work.kind != "anime" {
        return Ok(None);
    }
    let kind = tmdb_kind(work);
    let film = work.kind == "movie";
    // The title, and without its part tag.
    let mut queries = vec![clean.title.clone()];
    if let Some(head) = clean
        .features
        .marker
        .as_deref()
        .and_then(|m| clean.title.strip_suffix(m))
    {
        queries.push(head.trim().to_owned());
    }
    // Databases that found the file's own title, and how sure they are.
    let mut found_by: Vec<&'static str> = Vec::new();
    let mut sure = false;
    let mut mal: Option<u64> = None;
    let mut names: Vec<String> = Vec::new();

    // 0. The database on the device.
    let local = queries
        .iter()
        .find_map(|q| pick_local(work, src.local(q)).map(|h| (q, h)));
    let mut other_names: Vec<String> = Vec::new();
    if let Some((q, (hit, certain))) = local {
        trace["local_titles"] = json!({"query": q, "anidb": hit.id, "mal": hit.mal,
            "name": hit.titles.first(), "sure": certain});
        // Not sure (a film without a year may be a live-action one): only
        // together with Shikimori.
        if certain {
            sure = true;
            mal = hit.mal;
            found_by.push("anime_offline_database");
            let mut titles = hit.titles.into_iter();
            names.extend(titles.next());
            other_names.extend(titles);
        }
    }

    // 1. Shikimori by the Russian title (and without its part tag).
    if cyrillic && !sure {
        for q in queries {
            let results = src.shikimori(&q)?;
            let Some((r, exact)) = crate::shikimori_fallback::pick_exact(&q, &results) else {
                continue;
            };
            // A film is not the TV series of its franchise (BUG-087).
            if film && r.kind.as_deref() == Some("tv") {
                continue;
            }
            trace["shikimori"] = json!({"query": q, "mal": r.id, "name": r.name, "exact": exact});
            mal = Some(r.id);
            sure = exact;
            names.push(r.name.clone());
            found_by.push("shikimori");
            break;
        }
    }

    // 2. AniList by the MAL id; or an anime by its transliterated title in
    //    AniList, then Kitsu and Jikan while no database is sure.
    let mut media: Option<AnimeHit> = None;
    if let Some(m) = mal {
        media = src.anilist_by_mal(m)?;
    } else if work.kind == "anime" && !sure {
        let variants: Vec<String> = search_variants(main)
            .into_iter()
            .filter(|(v, k)| *k == VariantKind::Transliterated && !is_cyrillic(v))
            .map(|(v, _)| v)
            .collect();
        for db in AnimeSource::ALL {
            if sure {
                break;
            }
            for variant in &variants {
                let found = src.anime_search(db, variant)?;
                let mut q = work.clone();
                q.titles.push(variant.clone());
                let records = found.iter().map(AnimeHit::record).collect();
                let Some((i, score, _)) = rank(&q, records) else {
                    continue;
                };
                let mut hit = found[i].clone();
                if hit.mal.is_none() {
                    hit.mal = hit.kitsu.and_then(|k| src.mal_of_kitsu(k));
                }
                trace[db.name()] = json!({
                    "query": variant, "id": hit.id, "mal": hit.mal, "score": round3(score),
                });
                match media.as_mut() {
                    None => {
                        mal = hit.mal;
                        sure = score >= AUTO;
                        found_by.push(db.name());
                        media = Some(hit);
                    }
                    Some(first) if first.same(&hit) => {
                        // A second database names the same entry.
                        sure = true;
                        found_by.push(db.name());
                        mal = mal.or(hit.mal);
                        for t in hit.titles {
                            if !first.titles.contains(&t) {
                                first.titles.push(t);
                            }
                        }
                    }
                    Some(_) => {
                        // Two databases name different entries: their names
                        // decide nothing.
                        trace["anime_conflict"] = json!([found_by, db.name()]);
                        return Ok(None);
                    }
                }
                break;
            }
        }
    }
    // A film is not the TV series of its franchise (BUG-087).
    if let Some(m) = media.as_ref().filter(|m| !(film && m.tv)) {
        names.extend(m.titles.iter().cloned());
        if !found_by
            .iter()
            .any(|d| AnimeSource::ALL.iter().any(|a| a.name() == *d))
        {
            trace["anilist"] = json!({"id": m.id, "via": "mal"});
        }
    }
    if found_by.is_empty() {
        return if first.is_none() && cyrillic {
            by_translation(work, &clean.title, src, trace)
        } else {
            Ok(None)
        };
    }
    names.extend(other_names);
    let mut seen = std::collections::HashSet::new();
    names.retain(|n| {
        let k = n.trim().to_lowercase();
        !k.is_empty() && !work.titles.iter().any(|t| t.to_lowercase() == k) && seen.insert(k)
    });
    let mapped = mal
        .and_then(|m| src.tmdb_of_mal(m))
        .filter(|(k, _)| *k == kind)
        .map(|(_, id)| id);
    if let Some(id) = mapped {
        trace["mapping"] = json!({"mal": mal, "tmdb": id});
    }

    // A match TMDB found by the title itself: confirmed or left alone.
    if let Some((id, score)) = first {
        let confirmed =
            mapped == Some(id) || by_names(work, &names, src)?.is_some_and(|m| m.result.id == id);
        trace["confirmed"] = json!(confirmed);
        if !confirmed {
            return Ok(None);
        }
        let mut agreed = vec!["tmdb"];
        agreed.extend(found_by);
        return Ok(Some(Verdict {
            tmdb: id,
            confidence: score.max(AUTO),
            agreed,
            query: main.clone(),
            translated: false,
        }));
    }

    // TMDB did not find the title: the other database's names.
    let chosen = by_names(work, &names, src)?;
    // A film those names find is of another year than the entry: another
    // special or a remake under the same Japanese name (BUG-414).
    let other_year = film
        && media.as_ref().and_then(|m| m.year).is_some_and(|y| {
            let found = chosen.as_ref().and_then(|m| m.result.year());
            found.is_some_and(|f| f.abs_diff(y) > 1)
        });
    if other_year {
        trace["other_year"] = json!(true);
    }
    let verdict = match (chosen, mapped) {
        (Some(m), mapped) => {
            let id = m.result.id;
            if mapped.is_some_and(|x| x != id) {
                // The mapping names another work: the user decides.
                trace["conflict"] = json!({"search": id, "mapping": mapped});
                Verdict {
                    tmdb: id,
                    confidence: super::REVIEW,
                    agreed: vec![],
                    query: m.query,
                    translated: false,
                }
            } else {
                let agree = m.score >= AUTO && ((sure && !other_year) || mapped == Some(id));
                let mut agreed = found_by.clone();
                agreed.push("tmdb");
                Verdict {
                    tmdb: id,
                    confidence: if agree {
                        AUTO.max(m.score)
                    } else {
                        m.score.min(CHAIN)
                    },
                    agreed: if agree { agreed } else { vec![] },
                    query: m.query,
                    translated: false,
                }
            }
        }
        // TMDB does not know the names either; the mapping does.
        (None, Some(id)) => Verdict {
            tmdb: id,
            confidence: if sure { AUTO } else { CHAIN },
            agreed: if sure {
                let mut a = found_by.clone();
                a.push("anime_lists");
                a
            } else {
                vec![]
            },
            query: clean.title.clone(),
            translated: false,
        },
        (None, None) if cyrillic => return by_translation(work, &clean.title, src, trace),
        (None, None) => return Ok(None),
    };
    trace["decision"] = json!({
        "tmdb": verdict.tmdb,
        "confidence": round3(verdict.confidence),
        "agreed": verdict.agreed,
    });
    Ok(Some(verdict))
}

/// The TMDB work found by an English translation of `title`, made on the
/// device.
fn by_translation(
    work: &WorkQuery,
    title: &str,
    src: &mut dyn Sources,
    trace: &mut serde_json::Value,
) -> Result<Option<Verdict>, Failure> {
    let known = |t: &String| work.titles.iter().any(|w| w.eq_ignore_ascii_case(t));
    let mut names = src.translate(title);
    names.retain(|n| !is_cyrillic(n) && !known(n));
    if names.is_empty() {
        return Ok(None);
    }
    trace["translation"] = json!({"of": title, "names": names});
    let Some(m) = by_names(work, &names, src)? else {
        return Ok(None);
    };
    let year = m.result.year().map(i64::from);
    let same_year = work.year.is_some() && work.year == year;
    let mut agreed = Vec::new();
    if m.score >= AUTO {
        if same_year && (telling(&m.query) || made_in_cyrillic(&m)) {
            agreed = vec!["translation", "tmdb"];
        } else if work.kind == "anime" && anilist_names(work, &m, src)? {
            agreed = vec!["translation", "anilist", "tmdb"];
        }
    }
    let verdict = Verdict {
        tmdb: m.result.id,
        confidence: if agreed.is_empty() {
            m.score.min(CHAIN)
        } else {
            m.score
        },
        agreed,
        query: m.query,
        translated: true,
    };
    trace["decision"] = json!({
        "tmdb": verdict.tmdb,
        "confidence": round3(verdict.confidence),
        "agreed": verdict.agreed,
    });
    Ok(Some(verdict))
}

/// Two words or more: another work of the same year is unlikely to have the
/// same title, as it may with `Debt`.
fn telling(title: &str) -> bool {
    title
        .split(|c: char| !c.is_alphanumeric())
        .filter(|w| !w.is_empty() && !matches!(w.to_lowercase().as_str(), "the" | "a" | "an"))
        .count()
        > 1
}

/// The work's own title is Russian or Ukrainian: the file has that title and
/// TMDB another spelling or none.
fn made_in_cyrillic(m: &super::SearchMatch) -> bool {
    matches!(m.result.original_language.as_deref(), Some("ru" | "uk"))
}

/// AniList finds an anime by the same translation, and the mapping says it
/// is the same TMDB work.
fn anilist_names(
    work: &WorkQuery,
    m: &super::SearchMatch,
    src: &mut dyn Sources,
) -> Result<bool, Failure> {
    let found = src.anime_search(AnimeSource::AniList, &m.query)?;
    let query = WorkQuery {
        titles: vec![m.query.clone()],
        ..work.clone()
    };
    let records = found.iter().map(AnimeHit::record).collect();
    let Some((i, score, _)) = rank(&query, records) else {
        return Ok(false);
    };
    let mapped = found[i].mal.and_then(|mal| src.tmdb_of_mal(mal));
    Ok(score >= AUTO && mapped == Some((tmdb_kind(work), m.result.id)))
}

/// The entry of the local database `work` is, among those with its title,
/// and whether that is certain. A film is a film entry of its year, a
/// series is not a film; of a series and its specials of one name the
/// series is meant. More than one left: nothing is decided.
fn pick_local(work: &WorkQuery, mut hits: Vec<AnimeHit>) -> Option<(AnimeHit, bool)> {
    let film = work.kind == "movie";
    let near = |h: &AnimeHit| {
        let (Some(a), Some(b)) = (work.year, h.year) else {
            return None;
        };
        Some((a - i64::from(b)).abs() <= 1)
    };
    hits.retain(|h| h.movie == film && !(film && near(h) == Some(false)));
    if hits.len() > 1 && hits.iter().any(|h| h.tv) {
        hits.retain(|h| h.tv);
    }
    if hits.len() > 1 && hits.iter().any(|h| near(h) == Some(true)) {
        hits.retain(|h| near(h) == Some(true));
    }
    let [hit] = hits.as_slice() else {
        return None;
    };
    let certain = work.kind == "anime" || near(hit) == Some(true);
    Some((hit.clone(), certain))
}

/// Names of the work in other databases tried on TMDB: Shikimori's romaji
/// name, then English, romaji, Japanese and other names.
const MAX_NAMES: usize = 4;

/// The TMDB work found by another database's names of the work: each name
/// is searched and ranked as the work's own title (at most [`MAX_NAMES`]),
/// the best result from [`ACCEPT`] on wins, [`AUTO`] stops the search.
fn by_names(
    work: &WorkQuery,
    names: &[String],
    src: &mut dyn Sources,
) -> Result<Option<super::SearchMatch>, Failure> {
    let mut best: Option<super::SearchMatch> = None;
    for name in names.iter().take(MAX_NAMES) {
        let query = WorkQuery {
            kind: work.kind.clone(),
            year: work.year,
            titles: vec![name.clone()],
            evidence: work.evidence.clone(),
        };
        let Some(m) = src.tmdb(&query)?.chosen.filter(|m| m.score >= ACCEPT) else {
            continue;
        };
        let done = m.score >= AUTO;
        if best.as_ref().is_none_or(|b| b.score < m.score) {
            best = Some(m);
        }
        if done {
            break;
        }
    }
    Ok(best)
}

#[cfg(test)]
mod tests {
    use std::collections::HashMap;

    use pa_metadata::tmdb::SearchResult;

    use super::super::{WorkEvidence, search_ranked};
    use super::*;

    /// Recorded answers: TMDB search pages by query, Shikimori and AniList
    /// answers, the mapping; every request is counted.
    #[derive(Default)]
    struct Fake {
        tmdb: HashMap<String, Vec<SearchResult>>,
        shikimori: HashMap<String, Vec<AnimeShort>>,
        anilist_mal: HashMap<u64, Media>,
        anilist: HashMap<String, Vec<Media>>,
        kitsu: HashMap<String, Vec<kitsu::Anime>>,
        jikan: HashMap<String, Vec<jikan::Anime>>,
        mapping: HashMap<u64, (MediaKind, u64)>,
        kitsu_mal: HashMap<u64, u64>,
        translations: HashMap<String, Vec<String>>,
        entries: Vec<OfflineEntry>,
        offline: bool,
        requests: Vec<String>,
    }

    impl Sources for Fake {
        fn tmdb(&mut self, work: &WorkQuery) -> Result<SearchDecision, Failure> {
            let pages = self.tmdb.clone();
            let offline = self.offline;
            let requests = &mut self.requests;
            search_ranked(
                work,
                &mut |_, q, _| {
                    requests.push(format!("tmdb {q}"));
                    if offline {
                        return Err(Failure::Transient("offline".into()));
                    }
                    Ok(pages.get(q).cloned().unwrap_or_default())
                },
                &mut |_, _| Ok(None),
                &mut |_, _| Ok(Vec::new()),
            )
        }

        fn local(&self, title: &str) -> Vec<AnimeHit> {
            let db = crate::AnimeTitles::new(self.entries.clone());
            db.by_cyrillic_title(title).map(AnimeHit::from).collect()
        }

        fn shikimori(&mut self, query: &str) -> Result<Vec<AnimeShort>, Failure> {
            self.requests.push(format!("shikimori {query}"));
            if self.offline {
                return Err(Failure::Transient("offline".into()));
            }
            Ok(self.shikimori.get(query).cloned().unwrap_or_default())
        }

        fn anilist_by_mal(&mut self, mal: u64) -> Result<Option<AnimeHit>, Failure> {
            self.requests.push(format!("anilist mal {mal}"));
            Ok(self.anilist_mal.get(&mal).map(AnimeHit::from))
        }

        fn anime_search(&mut self, db: AnimeSource, query: &str) -> Result<Vec<AnimeHit>, Failure> {
            self.requests.push(format!("{} {query}", db.name()));
            Ok(match db {
                AnimeSource::AniList => self
                    .anilist
                    .get(query)
                    .map(|v| v.iter().map(AnimeHit::from).collect()),
                AnimeSource::Kitsu => self
                    .kitsu
                    .get(query)
                    .map(|v| v.iter().map(AnimeHit::from).collect()),
                AnimeSource::Jikan => self
                    .jikan
                    .get(query)
                    .map(|v| v.iter().map(AnimeHit::from).collect()),
            }
            .unwrap_or_default())
        }

        fn tmdb_of_mal(&self, mal: u64) -> Option<(MediaKind, u64)> {
            self.mapping.get(&mal).copied()
        }

        fn mal_of_kitsu(&self, kitsu: u64) -> Option<u64> {
            self.kitsu_mal.get(&kitsu).copied()
        }

        fn translate(&self, title: &str) -> Vec<String> {
            self.translations.get(title).cloned().unwrap_or_default()
        }
    }

    fn tv(id: u64, name: &str, original: &str, date: &str) -> SearchResult {
        serde_json::from_value(json!({
            "id": id, "name": name, "original_name": original,
            "first_air_date": date, "original_language": "ja",
        }))
        .expect("tv result")
    }

    fn shiki(id: u64, name: &str, russian: &str, kind: &str) -> AnimeShort {
        serde_json::from_value(json!({
            "id": id, "name": name, "russian": russian, "kind": kind,
        }))
        .expect("shikimori result")
    }

    fn media(id: u64, mal: u64, romaji: &str, english: &str, year: u32) -> Media {
        serde_json::from_value(json!({
            "id": id, "idMal": mal, "format": "TV",
            "title": {"romaji": romaji, "english": english},
            "startDate": {"year": year},
        }))
        .expect("AniList media")
    }

    fn work(kind: &str, title: &str, year: Option<i64>) -> WorkQuery {
        WorkQuery {
            kind: kind.to_owned(),
            year,
            titles: vec![title.to_owned()],
            evidence: WorkEvidence::default(),
        }
    }

    /// A Russian specials folder of a series TMDB knows only in English:
    /// Shikimori knows the Russian title, AniList the English one, TMDB
    /// finds it by that.
    fn railgun() -> Fake {
        let mut f = Fake::default();
        f.shikimori.insert(
            "Тестовый научный Рельсотрон".into(),
            vec![
                shiki(
                    900,
                    "Toaru Test no Railgun",
                    "Тестовый научный Рельсотрон",
                    "tv",
                ),
                shiki(
                    901,
                    "Toaru Test no Railgun S",
                    "Тестовый научный Рельсотрон 2",
                    "tv",
                ),
            ],
        );
        f.anilist_mal.insert(
            900,
            media(
                7900,
                900,
                "Toaru Test no Railgun",
                "A Certain Test Railgun",
                2009,
            ),
        );
        f.tmdb.insert(
            "A Certain Test Railgun".into(),
            vec![tv(
                777,
                "A Certain Test Railgun",
                "とある試験の超電磁砲",
                "2009-10-03",
            )],
        );
        f
    }

    #[test]
    fn a_russian_title_is_found_by_the_names_of_another_database() {
        let mut f = railgun();
        let w = work(
            "anime",
            "Тестовый научный Рельсотрон T Спецвыпуски",
            Some(2009),
        );
        let mut trace = json!({});
        let v = run(&w, None, &mut f, &mut trace).unwrap().expect("found");
        assert_eq!(v.tmdb, 777);
        assert!(v.confidence >= AUTO, "{v:?}");
        assert_eq!(v.agreed, ["shikimori", "tmdb"]);
        assert_eq!(v.query, "A Certain Test Railgun");
        // The part tag was searched with the title first, then without it.
        assert_eq!(
            &f.requests[..2],
            [
                "shikimori Тестовый научный Рельсотрон T",
                "shikimori Тестовый научный Рельсотрон"
            ]
        );
        assert_eq!(trace["shikimori"]["mal"], 900);
    }

    #[test]
    fn a_short_title_is_not_taken_for_a_cut_one() {
        let mut f = railgun();
        f.shikimori.insert(
            "Тестовый научный".into(),
            vec![shiki(
                900,
                "Toaru Test no Railgun",
                "Тестовый научный Рельсотрон",
                "tv",
            )],
        );
        let w = work("anime", "Тестовый научный", Some(2009));
        let v = run(&w, None, &mut f, &mut json!({})).unwrap();
        // Only a long title is taken for a cut one (BUG-086).
        assert_eq!(v, None);
    }

    #[test]
    fn two_databases_confirm_a_match_tmdb_found_alone() {
        let mut f = railgun();
        f.mapping.insert(900, (MediaKind::Tv, 777));
        let w = work("anime", "Тестовый научный Рельсотрон", Some(2009));
        let v = run(&w, Some((777, 0.8)), &mut f, &mut json!({}))
            .unwrap()
            .expect("confirmed");
        assert_eq!(v.tmdb, 777);
        assert!((v.confidence - AUTO).abs() < 1e-9);
        assert_eq!(v.agreed, ["tmdb", "shikimori"]);
        // The mapping confirmed it: no second TMDB search.
        assert!(
            !f.requests.iter().any(|r| r.starts_with("tmdb")),
            "{:?}",
            f.requests
        );

        // Without the mapping, the TMDB search by the other names confirms.
        let mut f = railgun();
        let v = run(&w, Some((777, 0.8)), &mut f, &mut json!({}))
            .unwrap()
            .expect("confirmed by names");
        assert_eq!(v.agreed, ["tmdb", "shikimori"]);
    }

    #[test]
    fn disagreeing_databases_confirm_nothing() {
        let mut f = railgun();
        let w = work("anime", "Тестовый научный Рельсотрон", Some(2009));
        let mut trace = json!({});
        assert_eq!(run(&w, Some((555, 0.8)), &mut f, &mut trace).unwrap(), None);
        assert_eq!(trace["confirmed"], false);

        // The mapping names another work than the search by names.
        let mut f = railgun();
        f.mapping.insert(900, (MediaKind::Tv, 123));
        let v = run(&w, None, &mut f, &mut json!({}))
            .unwrap()
            .expect("found");
        assert_eq!(v.tmdb, 777);
        assert!(v.confidence < AUTO, "conflict goes to review: {v:?}");
        assert!(v.agreed.is_empty());
    }

    #[test]
    fn an_anime_is_found_on_anilist_by_its_transliteration() {
        let mut f = Fake::default();
        f.anilist.insert(
            "Naruko".into(),
            vec![media(8100, 8000, "Naruko", "Naruko Story", 2015)],
        );
        f.tmdb.insert(
            "Naruko Story".into(),
            vec![tv(888, "Naruko Story", "ナルコ", "2015-04-01")],
        );
        let w = work("anime", "Наруко", Some(2015));
        let v = run(&w, None, &mut f, &mut json!({}))
            .unwrap()
            .expect("found");
        assert_eq!(v.tmdb, 888);
        assert!(v.confidence >= AUTO, "{v:?}");
        assert_eq!(v.agreed, ["anilist", "tmdb"]);
    }

    #[test]
    fn one_database_alone_is_for_review() {
        // Shikimori knows the title, TMDB knows the romaji only roughly.
        let mut f = Fake::default();
        f.shikimori.insert(
            "Тихий тестовый город".into(),
            vec![shiki(
                910,
                "Shizuka na Test Machi",
                "Тихий тестовый город",
                "tv",
            )],
        );
        f.tmdb.insert(
            "Shizuka na Test Machi".into(),
            vec![tv(
                999,
                "Shizuka na Test Machi Gaiden",
                "静かな町外伝",
                "2012-01-01",
            )],
        );
        let w = work("show", "Тихий тестовый город", None);
        if let Some(v) = run(&w, None, &mut f, &mut json!({})).unwrap() {
            assert!(v.confidence < AUTO, "{v:?}");
            assert!(v.agreed.is_empty());
        }
    }

    #[test]
    fn latin_titles_of_films_and_series_send_nothing() {
        let mut f = railgun();
        for kind in ["movie", "show"] {
            let w = work(kind, "The Test Matrix", Some(1999));
            assert_eq!(run(&w, None, &mut f, &mut json!({})).unwrap(), None);
        }
        assert!(f.requests.is_empty(), "{:?}", f.requests);
    }

    fn film(id: u64, title: &str, language: &str, date: &str) -> SearchResult {
        serde_json::from_value(json!({
            "id": id, "title": title, "original_title": title,
            "release_date": date, "original_language": language,
        }))
        .expect("film result")
    }

    fn translated(of: &str, to: &str, found: SearchResult) -> Fake {
        let mut f = Fake::default();
        f.translations
            .insert(of.to_owned(), vec!["Nobody".to_owned(), to.to_owned()]);
        f.tmdb.insert(to.to_owned(), vec![found]);
        f
    }

    #[test]
    fn a_translated_title_of_the_same_year_is_found() {
        let of = "Тестовые тени забытых предков";
        let to = "Shadows of Test Ancestors";
        let mut f = translated(of, to, film(41, to, "en", "1965-09-04"));
        let mut trace = json!({});
        let v = run(&work("movie", of, Some(1965)), None, &mut f, &mut trace)
            .unwrap()
            .expect("found");
        assert_eq!((v.tmdb, v.translated), (41, true));
        assert!(v.confidence >= AUTO, "{v:?}");
        assert_eq!(v.agreed, ["translation", "tmdb"]);
        assert_eq!(v.query, to);
        assert_eq!(trace["translation"]["of"], of);

        // Without the year of the file it is only a guess.
        let mut f = translated(of, to, film(41, to, "en", "1965-09-04"));
        let v = run(&work("movie", of, None), None, &mut f, &mut json!({}))
            .unwrap()
            .expect("found");
        assert!(v.confidence < AUTO && v.agreed.is_empty(), "{v:?}");
    }

    #[test]
    fn a_translated_word_needs_a_work_made_in_that_language() {
        for (language, auto) in [("en", false), ("ja", false), ("uk", true), ("ru", true)] {
            let result = film(42, "The Debt", language, "2010-09-04");
            let mut f = translated("Долг", "The Debt", result);
            let w = work("movie", "Долг", Some(2010));
            let v = run(&w, None, &mut f, &mut json!({}))
                .unwrap()
                .expect("found");
            assert_eq!(v.confidence >= AUTO, auto, "{language}: {v:?}");
        }
    }

    #[test]
    fn anilist_confirms_a_translated_anime() {
        let of = "Тестова атака велетнів";
        let to = "Test Attack of Giants";
        let mut f = translated(of, to, tv(43, to, "試験", "2013-04-07"));
        let w = work("anime", of, None);
        let v = run(&w, None, &mut f, &mut json!({})).unwrap().unwrap();
        assert!(v.confidence < AUTO, "{v:?}");

        f.anilist
            .insert(to.to_owned(), vec![media(1, 430, "Shiken", to, 2013)]);
        f.mapping.insert(430, (MediaKind::Tv, 43));
        let v = run(&w, None, &mut f, &mut json!({})).unwrap().unwrap();
        assert!(v.confidence >= AUTO, "{v:?}");
        assert_eq!(v.agreed, ["translation", "anilist", "tmdb"]);

        // The mapping names another work: nothing is confirmed.
        f.mapping.insert(430, (MediaKind::Tv, 44));
        let v = run(&w, None, &mut f, &mut json!({})).unwrap().unwrap();
        assert!(v.confidence < AUTO, "{v:?}");
    }

    #[test]
    fn a_title_somebody_knows_is_not_translated() {
        let mut f = railgun();
        f.translations.insert(
            "Тестовый научный Рельсотрон".into(),
            vec!["Another Work".into()],
        );
        f.tmdb.insert(
            "Another Work".into(),
            vec![tv(5, "Another Work", "Another Work", "2009-01-01")],
        );
        let w = work("anime", "Тестовый научный Рельсотрон", Some(2009));
        let v = run(&w, None, &mut f, &mut json!({})).unwrap().unwrap();
        assert_eq!((v.tmdb, v.translated), (777, false));
        // A match TMDB found by the title itself is not replaced either.
        let mut f = translated("Долг", "The Debt", film(42, "The Debt", "uk", "2010-01-01"));
        let w = work("movie", "Долг", Some(2010));
        assert_eq!(
            run(&w, Some((7, 0.8)), &mut f, &mut json!({})).unwrap(),
            None
        );
    }

    /// BUG-414: a special of 2013 is not the TMDB film of 2008 its Japanese
    /// title finds.
    #[test]
    fn a_film_of_another_year_is_a_question() {
        let of = "Тестовый индекс Чудо Спешл";
        for (year, auto) in [("2013-02-23", true), ("2008-01-01", false)] {
            let mut f = Fake::default();
            f.shikimori.insert(
                of.into(),
                vec![shiki(
                    20035,
                    "Test Index-tan Movie",
                    "Тестовый индекс: Чудо — Спецвыпуск",
                    "special",
                )],
            );
            let mut m = media(20035, 20035, "Test Index-tan Movie", "Test Index-tan", 2013);
            m.format = Some("SPECIAL".into());
            f.anilist_mal.insert(20035, m);
            let found = film(672, "Test Index-tan Movie", "ja", year);
            f.tmdb.insert("Test Index-tan Movie".into(), vec![found]);
            let v = run(&work("movie", of, None), None, &mut f, &mut json!({}))
                .unwrap()
                .expect("found");
            assert_eq!(v.tmdb, 672);
            assert_eq!(v.confidence >= AUTO, auto, "{year}: {v:?}");
            assert_eq!(v.agreed.is_empty(), !auto, "{year}: {v:?}");
        }
    }

    #[test]
    fn a_failed_request_ends_the_cascade() {
        let mut f = railgun();
        f.offline = true;
        let w = work("anime", "Тестовый научный Рельсотрон", Some(2009));
        assert!(run(&w, None, &mut f, &mut json!({})).is_err());
    }

    #[test]
    fn a_film_is_not_the_series_of_its_franchise() {
        let mut f = railgun();
        let w = work("movie", "Тестовый научный Рельсотрон", Some(2009));
        assert_eq!(run(&w, None, &mut f, &mut json!({})).unwrap(), None);
    }

    fn kitsu_anime(id: u64, en: &str, romaji: &str, native: &str, date: &str) -> kitsu::Anime {
        serde_json::from_value(json!({
            "id": id.to_string(),
            "attributes": {
                "canonicalTitle": romaji,
                "titles": {"en": en, "en_jp": romaji, "ja_jp": native},
                "startDate": date, "subtype": "TV",
            }
        }))
        .expect("Kitsu anime")
    }

    fn jikan_anime(mal: u64, en: &str, romaji: &str, native: &str, year: u32) -> jikan::Anime {
        serde_json::from_value(json!({
            "mal_id": mal, "title": romaji, "title_english": en,
            "title_japanese": native, "type": "TV", "year": year,
        }))
        .expect("Jikan anime")
    }

    #[test]
    fn the_japanese_title_of_another_database_finds_the_work() {
        // TMDB knows neither the romaji nor the English name, only the
        // Japanese one (its original title).
        let mut f = railgun();
        f.tmdb.clear();
        let mut m = media(
            7900,
            900,
            "Toaru Test no Railgun",
            "A Certain Test Railgun",
            2009,
        );
        m.title.native = Some("とある試験の超電磁砲".into());
        f.anilist_mal.insert(900, m);
        // A TMDB search page: the Russian name and the Japanese original.
        let found: SearchResult = serde_json::from_value(json!({
            "id": 777, "media_type": "tv", "name": "Другое имя",
            "original_name": "とある試験の超電磁砲",
            "first_air_date": "2009-10-03", "original_language": "ja",
        }))
        .expect("tv result");
        f.tmdb.insert("とある試験の超電磁砲".into(), vec![found]);
        let w = work("anime", "Тестовый научный Рельсотрон", Some(2009));
        let mut trace = json!({});
        let v = run(&w, None, &mut f, &mut trace).unwrap();
        let v = v.unwrap_or_else(|| panic!("{trace} {:?}", f.requests));
        assert_eq!(
            f.requests.last().map(String::as_str),
            Some("tmdb とある試験の超電磁砲")
        );
        assert_eq!(v.tmdb, 777);
        assert_eq!(v.query, "とある試験の超電磁砲");
        assert!(v.confidence >= AUTO, "{v:?}");
    }

    #[test]
    fn kitsu_and_jikan_find_what_anilist_does_not() {
        let mut f = Fake::default();
        f.kitsu.insert(
            "Naruko".into(),
            vec![kitsu_anime(
                55,
                "Naruko Story",
                "Naruko",
                "ナルコ",
                "2015-04-01",
            )],
        );
        f.kitsu_mal.insert(55, 8000);
        f.mapping.insert(8000, (MediaKind::Tv, 888));
        f.tmdb.insert(
            "Naruko Story".into(),
            vec![tv(888, "Naruko Story", "ナルコ", "2015-04-01")],
        );
        let w = work("anime", "Наруко", Some(2015));
        let mut trace = json!({});
        let v = run(&w, None, &mut f, &mut trace).unwrap().expect("found");
        assert_eq!(v.tmdb, 888);
        assert!(v.confidence >= AUTO, "{v:?}");
        assert_eq!(v.agreed, ["kitsu", "tmdb"]);
        assert_eq!(trace["kitsu"]["mal"], 8000);
        // Kitsu was sure: Jikan was not asked.
        assert!(
            !f.requests.iter().any(|r| r.starts_with("jikan")),
            "{:?}",
            f.requests
        );

        // Only Jikan knows it.
        let mut f = Fake::default();
        f.jikan.insert(
            "Naruko".into(),
            vec![jikan_anime(8000, "Naruko Story", "Naruko", "ナルコ", 2015)],
        );
        f.tmdb.insert(
            "Naruko Story".into(),
            vec![tv(888, "Naruko Story", "ナルコ", "2015-04-01")],
        );
        let v = run(&w, None, &mut f, &mut json!({}))
            .unwrap()
            .expect("found by Jikan");
        assert_eq!(v.tmdb, 888);
        assert_eq!(v.agreed, ["jikan", "tmdb"]);
    }

    /// AniList knows the name, but as a film of other years, so it ranks it
    /// below [`AUTO`]; Kitsu and Jikan are asked to confirm.
    fn loose() -> (Fake, WorkQuery) {
        let mut f = Fake::default();
        let mut m = media(8100, 8000, "Naruko", "Naruko Side Story", 2001);
        m.format = Some("MOVIE".into());
        f.anilist.insert("Naruko".into(), vec![m]);
        f.tmdb.insert(
            "Naruko Side Story".into(),
            vec![tv(888, "Naruko Side Story", "ナルコ外伝", "2015-04-01")],
        );
        (f, work("anime", "Наруко", Some(2015)))
    }

    #[test]
    fn a_second_anime_database_confirms_the_first() {
        let (mut f, w) = loose();
        f.jikan.insert(
            "Naruko".into(),
            vec![jikan_anime(
                8000,
                "Naruko Side Story",
                "Naruko",
                "ナルコ外伝",
                2015,
            )],
        );
        let mut trace = json!({});
        let v = run(&w, None, &mut f, &mut trace).unwrap().expect("found");
        let anilist = trace["anilist"]["score"].as_f64().unwrap();
        assert!(
            anilist < AUTO,
            "the fixture needs a loose AniList match: {trace}"
        );
        assert_eq!(v.tmdb, 888);
        assert_eq!(v.agreed, ["anilist", "jikan", "tmdb"], "{trace}");
        assert!(v.confidence >= AUTO, "{v:?}");
    }

    #[test]
    fn anime_databases_that_disagree_decide_nothing() {
        let (mut f, w) = loose();
        f.jikan.insert(
            "Naruko".into(),
            vec![jikan_anime(9999, "Naruko", "Naruko", "鳴子", 2015)],
        );
        let mut trace = json!({});
        assert_eq!(run(&w, None, &mut f, &mut trace).unwrap(), None);
        assert!(trace.get("anime_conflict").is_some(), "{trace}");
    }

    fn entry(anidb: u32, mal: u32, kind: &str, year: u16, names: &[&str]) -> OfflineEntry {
        OfflineEntry {
            ids: pa_anime_mappings::AnimeIds {
                anidb: Some(anidb),
                mal: Some(mal),
                ..Default::default()
            },
            title: names[0].to_owned(),
            kind: kind.to_owned(),
            episodes: None,
            year: Some(year),
            synonyms: names[1..].iter().map(|s| (*s).to_owned()).collect(),
            ..Default::default()
        }
    }

    /// The entries of one Ukrainian name: a series, its specials and film.
    fn battle() -> Fake {
        let mut f = Fake {
            entries: vec![
                entry(
                    1,
                    901,
                    "TV",
                    2020,
                    &["Test Kaisen", "TK", "Test Battle", "Випробувальна битва"],
                ),
                entry(
                    2,
                    902,
                    "SPECIAL",
                    2021,
                    &["Test Kaisen SP", "Випробувальна битва"],
                ),
                entry(
                    3,
                    903,
                    "MOVIE",
                    2022,
                    &["Test Kaisen 0", "Випробувальна битва"],
                ),
            ],
            ..Default::default()
        };
        f.tmdb.insert(
            "Test Kaisen".into(),
            vec![tv(55, "Test Kaisen", "試験廻戦", "2020-10-03")],
        );
        f
    }

    #[test]
    fn a_ukrainian_title_is_found_in_the_local_database() {
        let mut f = battle();
        let w = work("anime", "Випробувальна битва", None);
        let mut trace = json!({});
        let v = run(&w, None, &mut f, &mut trace).unwrap().expect("found");
        assert_eq!((v.tmdb, v.query.as_str()), (55, "Test Kaisen"));
        assert!(v.confidence >= AUTO, "{v:?}");
        assert_eq!(v.agreed, ["anime_offline_database", "tmdb"]);
        assert_eq!(trace["local_titles"]["anidb"], 1);
        // No other database is searched by title.
        assert!(
            !f.requests.iter().any(|r| r.starts_with("shikimori")),
            "{:?}",
            f.requests
        );
    }

    #[test]
    fn a_film_in_the_local_database_needs_its_year() {
        let hits = |year| {
            let w = work("movie", "Випробувальна битва", year);
            pick_local(&w, battle().local("Випробувальна битва")).map(|(h, sure)| (h.id, sure))
        };
        assert_eq!(hits(Some(2022)), Some((3, true)));
        // Without a year it may be a live-action film; of another year it is.
        assert_eq!(hits(None), Some((3, false)));
        assert_eq!(hits(Some(1999)), None);
        // So alone it finds nothing.
        let w = work("movie", "Випробувальна битва", None);
        assert_eq!(run(&w, None, &mut battle(), &mut json!({})).unwrap(), None);
    }

    #[test]
    fn two_local_series_of_one_name_decide_nothing() {
        let mut f = battle();
        f.entries.push(entry(
            4,
            904,
            "TV",
            2023,
            &["Test Kaisen 2nd Season", "Випробувальна битва"],
        ));
        let w = work("anime", "Випробувальна битва", None);
        assert_eq!(run(&w, None, &mut f, &mut json!({})).unwrap(), None);
        // The year tells them apart.
        let w = work("anime", "Випробувальна битва", Some(2020));
        let v = run(&w, None, &mut f, &mut json!({}))
            .unwrap()
            .expect("found");
        assert_eq!(v.tmdb, 55);
    }
}
