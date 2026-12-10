// SPDX-License-Identifier: MPL-2.0
//! The title cascade of META-041: Russian and Ukrainian titles that no
//! database knows as written.
//!
//! The TMDB search by the work's titles and their variants (cleaned of
//! service words, transliterated — [`super::with_variants`]) runs first.
//! When it finds nothing, or a match below [`AUTO`], the cascade asks the
//! databases that know the title in the file's language:
//!
//! 1. Shikimori by the Russian title without service words (Russian
//!    titles; ADR-0142 allows Shikimori): the result whose Russian title
//!    is that title gives the MAL id and the romaji name;
//! 2. AniList: by that MAL id, or — an anime work Shikimori does not know —
//!    by the transliterated title, ranked against the work's titles; it
//!    gives the English and romaji names;
//! 3. TMDB by those names, ranked against them.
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
//! Only works with a Cyrillic title, or anime, enter the cascade: a Latin
//! film or series sends no request here. Every request goes through the
//! provider clients, which keep their rate limits and caches; a failed
//! request ends the cascade, and the work stays as it was (offline the
//! TMDB search fails first and the cascade does not run at all).

use pa_anime_mappings::{IdRef, MappingIndex};
use pa_metadata::anilist::{AniListClient, Media};
use pa_metadata::fetch::FetchError;
use pa_metadata::shikimori::{AnimeShort, ShikimoriClient};
use pa_metadata::tmdb::{MediaKind, TmdbClient};
use pa_recognition::title::variants::{VariantKind, clean_query, is_cyrillic, search_variants};
use serde_json::json;

use super::{
    ACCEPT, AUTO, Failure, SearchDecision, WorkQuery, anilist_record, fetch_failure, rank, round3,
    tmdb_kind,
};

/// Confidence of a work found through one database's names that a second
/// database does not confirm: below [`AUTO`], so it is `auto_review`.
const CHAIN: f64 = 0.9;

/// What the cascade asks the providers.
pub(super) trait Sources {
    /// TMDB search and ranking of `work` (its titles are the queries).
    fn tmdb(&mut self, work: &WorkQuery) -> Result<SearchDecision, Failure>;
    /// Shikimori search; no client: no results.
    fn shikimori(&mut self, query: &str) -> Result<Vec<AnimeShort>, Failure>;
    /// AniList entry by MAL id; no client or no entry: `None`.
    fn anilist_by_mal(&mut self, mal: u64) -> Result<Option<Media>, Failure>;
    /// AniList search; no client: no results.
    fn anilist_search(&mut self, query: &str) -> Result<Vec<Media>, Failure>;
    /// The TMDB work the Anime-Lists mapping gives a MAL id, if any.
    fn tmdb_of_mal(&self, mal: u64) -> Option<(MediaKind, u64)>;
}

/// The provider clients of a metadata run.
pub(super) struct Live<'a> {
    pub tmdb: &'a TmdbClient,
    pub shikimori: Option<&'a ShikimoriClient>,
    pub anilist: Option<&'a AniListClient>,
    pub mappings: Option<&'a MappingIndex>,
}

impl Sources for Live<'_> {
    fn tmdb(&mut self, work: &WorkQuery) -> Result<SearchDecision, Failure> {
        super::tmdb_search(self.tmdb, work)
    }

    fn shikimori(&mut self, query: &str) -> Result<Vec<AnimeShort>, Failure> {
        match self.shikimori {
            Some(s) => s.search(query).map_err(fetch_failure),
            None => Ok(Vec::new()),
        }
    }

    fn anilist_by_mal(&mut self, mal: u64) -> Result<Option<Media>, Failure> {
        match self.anilist.map(|a| a.media_by_mal(mal)) {
            None | Some(Err(FetchError::NotFound { .. })) => Ok(None),
            Some(Ok(m)) => Ok(Some(m)),
            Some(Err(e)) => Err(fetch_failure(e)),
        }
    }

    fn anilist_search(&mut self, query: &str) -> Result<Vec<Media>, Failure> {
        match self.anilist {
            Some(a) => a.search(query).map_err(fetch_failure),
            None => Ok(Vec::new()),
        }
    }

    fn tmdb_of_mal(&self, mal: u64) -> Option<(MediaKind, u64)> {
        let record = self.mappings?.find(IdRef::Mal(u32::try_from(mal).ok()?))?;
        crate::shikimori_fallback::tmdb_of(record)
    }
}

/// What the cascade decided.
#[derive(Debug, Clone, PartialEq)]
pub(super) struct Verdict {
    /// TMDB id of the work (of the work's TMDB kind).
    pub tmdb: u64,
    /// Match confidence: [`AUTO`] and above when two databases agree.
    pub confidence: f64,
    /// Databases that named the work, in the order asked.
    pub agreed: Vec<&'static str>,
    /// The query that found the TMDB work.
    pub query: String,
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
    // Databases that found the file's own title, and how sure they are.
    let mut found_by: Vec<&'static str> = Vec::new();
    let mut sure = false;
    let mut mal: Option<u64> = None;
    let mut names: Vec<String> = Vec::new();

    // 1. Shikimori by the Russian title (and without its part tag).
    if cyrillic {
        let mut queries = vec![clean.title.clone()];
        if let Some(head) = clean
            .features
            .marker
            .as_deref()
            .and_then(|m| clean.title.strip_suffix(m))
        {
            queries.push(head.trim().to_owned());
        }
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

    // 2. AniList: by the MAL id, or an anime by its transliterated title.
    let mut media = None;
    if let Some(m) = mal {
        media = src.anilist_by_mal(m)?;
    } else if work.kind == "anime" {
        for (variant, vkind) in search_variants(main) {
            if vkind != VariantKind::Transliterated || is_cyrillic(&variant) {
                continue;
            }
            let found = src.anilist_search(&variant)?;
            let mut q = work.clone();
            q.titles.push(variant.clone());
            let records = found.iter().map(anilist_record).collect();
            if let Some((i, score, _)) = rank(&q, records) {
                let m = found[i].clone();
                trace["anilist"] = json!({
                    "query": variant, "id": m.id, "score": round3(score),
                });
                mal = m.id_mal;
                sure = score >= AUTO;
                found_by.push("anilist");
                media = Some(m);
                break;
            }
        }
    }
    // A film is not the TV series of its franchise (BUG-087).
    if let Some(m) = media.as_ref().filter(|m| !(film && super::is_tv_format(m))) {
        let t = &m.title;
        for n in [&t.english, &t.romaji].into_iter().flatten() {
            names.push(n.clone());
        }
        if !found_by.contains(&"anilist") {
            trace["anilist"] = json!({"id": m.id, "via": "mal"});
        }
    }
    if found_by.is_empty() {
        return Ok(None);
    }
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
        }));
    }

    // TMDB did not find the title: the other database's names.
    let chosen = by_names(work, &names, src)?;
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
                }
            } else {
                let agree = m.score >= AUTO && (sure || mapped == Some(id));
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
        },
        (None, None) => return Ok(None),
    };
    trace["decision"] = json!({
        "tmdb": verdict.tmdb,
        "confidence": round3(verdict.confidence),
        "agreed": verdict.agreed,
    });
    Ok(Some(verdict))
}

/// Names of the work in other databases tried on TMDB.
const MAX_NAMES: usize = 3;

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
        mapping: HashMap<u64, (MediaKind, u64)>,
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

        fn shikimori(&mut self, query: &str) -> Result<Vec<AnimeShort>, Failure> {
            self.requests.push(format!("shikimori {query}"));
            if self.offline {
                return Err(Failure::Transient("offline".into()));
            }
            Ok(self.shikimori.get(query).cloned().unwrap_or_default())
        }

        fn anilist_by_mal(&mut self, mal: u64) -> Result<Option<Media>, Failure> {
            self.requests.push(format!("anilist mal {mal}"));
            Ok(self.anilist_mal.get(&mal).cloned())
        }

        fn anilist_search(&mut self, query: &str) -> Result<Vec<Media>, Failure> {
            self.requests.push(format!("anilist {query}"));
            Ok(self.anilist.get(query).cloned().unwrap_or_default())
        }

        fn tmdb_of_mal(&self, mal: u64) -> Option<(MediaKind, u64)> {
            self.mapping.get(&mal).copied()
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
}
