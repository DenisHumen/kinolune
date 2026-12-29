// SPDX-License-Identifier: MPL-2.0

//! Shikimori as the last search when TMDB knows no title of a work
//! (BUG-086, ADR-0227).
//!
//! Russian fan releases name files by the Russian titles of Shikimori,
//! which TMDB often lacks. A Shikimori result whose Russian title is the
//! work's title gives the MAL id; the Anime-Lists mapping turns it into a
//! TMDB id. The found record decides the kind (ADR-0227): an OVA filed as a
//! film is an episode of its series (TMDB season 0), an anthology filed as
//! `S01E01…` is a film, and a special the mapping does not know is filed
//! under the series of its parent entry.

use pa_anime_mappings::anime_lists::SeasonRef;
use pa_anime_mappings::{IdRef, MappingIndex, Record};
use pa_metadata::shikimori::{AnimeShort, Related};
use pa_metadata::tmdb::MediaKind;

/// Lowercase words of `s`: punctuation is a space, spaces are single. A
/// word that names specials (`Спешл`, `Спецвыпуск`, `Specials`) is one
/// word whatever its form: releases and Shikimori write it differently.
fn words(s: &str) -> Vec<String> {
    s.to_lowercase()
        .split(|c: char| !c.is_alphanumeric())
        .filter(|w| !w.is_empty())
        .map(|w| if is_specials_word(w) { "special" } else { w }.to_owned())
        .collect()
}

/// A word, lowercase, that names the specials of a series.
fn is_specials_word(w: &str) -> bool {
    matches!(
        w,
        "special"
            | "specials"
            | "sp"
            | "спешл"
            | "спешлы"
            | "спецвыпуск"
            | "спецвыпуски"
            | "спецвипуск"
            | "спецвипуски"
    )
}

/// Whether `title` is written in Cyrillic (Shikimori's Russian titles).
pub(crate) fn is_cyrillic(title: &str) -> bool {
    title.chars().any(|c| matches!(c, '\u{0400}'..='\u{04FF}'))
}

/// The result whose Russian title is `title`, punctuation aside. A long
/// title cut short (file names end at 255 bytes) matches a Russian title
/// that starts with its whole words. More than one such result is no
/// answer: the choice is left to the user.
#[cfg(test)]
fn pick<'a>(title: &str, results: &'a [AnimeShort]) -> Option<&'a AnimeShort> {
    pick_exact(title, results).map(|(r, _)| r)
}

/// The result of `title` (see `pick` in the tests) and whether the title
/// matched whole (not cut short).
pub(crate) fn pick_exact<'a>(
    title: &str,
    results: &'a [AnimeShort],
) -> Option<(&'a AnimeShort, bool)> {
    let want = words(title);
    if want.is_empty() {
        return None;
    }
    let russian = |r: &AnimeShort| r.russian.as_deref().map(words).unwrap_or_default();
    let exact: Vec<&AnimeShort> = results.iter().filter(|r| russian(r) == want).collect();
    if !exact.is_empty() {
        return (exact.len() == 1).then(|| (exact[0], true));
    }
    // A part tag written another way (`2` for `S`, `II` for `2`): one short
    // word differs, all others match in place.
    let tag = |w: &str| w.chars().count() <= 2;
    let tagged: Vec<&AnimeShort> = results
        .iter()
        .filter(|r| {
            let ru = russian(r);
            ru.len() == want.len()
                && want.len() >= 3
                && want
                    .iter()
                    .zip(&ru)
                    .filter(|(a, b)| a != b)
                    .map(|(a, b)| tag(a) && tag(b))
                    .collect::<Vec<_>>()
                    == [true]
        })
        .collect();
    if !tagged.is_empty() {
        return (tagged.len() == 1).then(|| (tagged[0], false));
    }
    // The last word of a cut title may be cut too.
    let (_, whole) = want.split_last()?;
    if whole.len() < 6 {
        return None;
    }
    let cut: Vec<&AnimeShort> = results
        .iter()
        .filter(|r| {
            let ru = russian(r);
            ru.len() > whole.len() && ru[..whole.len()] == *whole
        })
        .collect();
    (cut.len() == 1).then(|| (cut[0], false))
}

/// The TMDB work a mapping record names in a regular numbering: a film, or
/// a series whose entry starts a regular season. Specials (season 0) and
/// absolute numbering are not decided here.
pub(crate) fn tmdb_of(record: &Record) -> Option<(MediaKind, u64)> {
    let entry = record.anime_list.as_ref()?;
    if let Some(&movie) = entry.tmdb_movie.first() {
        return Some((MediaKind::Movie, u64::from(movie)));
    }
    match (entry.tmdb_tv, entry.tmdb_season) {
        (Some(tv), Some(SeasonRef::Season(s))) if s >= 1 => Some((MediaKind::Tv, u64::from(tv))),
        _ => None,
    }
}

/// What Shikimori and the mapping found for a title.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Found {
    /// The kind of the TMDB work: the record's, not the file's (ADR-0227).
    pub kind: MediaKind,
    /// TMDB id, of a film or a series; `None` for a film known by its
    /// IMDb id only.
    pub tmdb: Option<u64>,
    /// IMDb id of a film TMDB is asked by.
    pub imdb: Option<String>,
    pub mal: u64,
    /// The AniDB entry when it is TMDB specials (season 0) of the series
    /// `tmdb`: the file is laid out by that entry, and the work becomes the
    /// series (ADR-0227).
    pub specials: Option<u32>,
    /// The whole title matched; a cut one is left for review.
    pub exact: bool,
    /// First air date (`YYYY-MM-DD`): which special of the series it is
    /// (BUG-414).
    pub aired: Option<String>,
}

/// The TMDB work of `title` by way of Shikimori and the mapping, of the
/// record's kind (ADR-0227): a film, a regular season of a series, or TMDB
/// specials of a series, whatever the file said.
pub(crate) fn tmdb_by_russian(
    title: &str,
    results: &[AnimeShort],
    mappings: &MappingIndex,
) -> Option<Found> {
    let (found, exact) = pick_exact(title, results)?;
    let mal = u32::try_from(found.id).ok()?;
    let record = mappings.find(IdRef::Mal(mal))?;
    if let Some((kind, tmdb)) = tmdb_of(record) {
        return Some(Found {
            kind,
            tmdb: Some(tmdb),
            imdb: None,
            mal: found.id,
            specials: None,
            exact,
            aired: found.aired_on.clone(),
        });
    }
    let entry = record.anime_list.as_ref()?;
    // A feature film stays a film even where Anime-Lists files it among
    // the series' specials (ADR-0227, the owner's default); TMDB knows it
    // by its IMDb id.
    if found.kind.as_deref() == Some("movie") {
        let imdb = entry.imdb.first()?;
        return Some(Found {
            kind: MediaKind::Movie,
            tmdb: None,
            imdb: Some(imdb.clone()),
            mal: found.id,
            specials: None,
            exact,
            aired: found.aired_on.clone(),
        });
    }
    match (entry.tmdb_tv, entry.tmdb_season, record.ids.anidb) {
        (Some(tv), Some(SeasonRef::Season(0)), Some(anidb)) => Some(Found {
            kind: MediaKind::Tv,
            tmdb: Some(u64::from(tv)),
            imdb: None,
            mal: found.id,
            specials: Some(anidb),
            exact,
            aired: found.aired_on.clone(),
        }),
        _ => None,
    }
}

/// Which special of TMDB's season 0 the entry `anidb` of the series `tv`
/// is, and whether that is sure (BUG-414). `aired` is its first air date,
/// `season` TMDB's season 0 as `(number, air date)`.
///
/// The one TMDB special of that day is it. Otherwise the list's number
/// counts, unless something speaks against it: another entry is put on the
/// same number, the list moves the episode elsewhere in TVDB's specials
/// while its TMDB offset is not filled in, or TMDB's special of that number
/// aired another month. A wrong special is worse than a question.
pub(crate) fn special_number(
    mappings: &MappingIndex,
    tv: u32,
    anidb: u32,
    aired: Option<&str>,
    season: &[(u32, Option<String>)],
) -> Option<(u32, bool)> {
    if let Some(day) = aired.and_then(day_number) {
        let mut same = season.iter().filter(|(_, d)| {
            d.as_deref()
                .and_then(day_number)
                .is_some_and(|d| d.abs_diff(day) <= 1)
        });
        if let (Some((n, _)), None) = (same.next(), same.next()) {
            return Some((*n, true));
        }
    }
    let listed = |r: &Record| {
        let entry = r.anime_list.as_ref()?;
        (entry.tmdb_tv == Some(tv) && entry.tmdb_season == Some(SeasonRef::Season(0)))
            .then_some(entry.tmdb_offset)
    };
    let record = mappings.find(IdRef::AniDb(anidb))?;
    let offset = listed(record)?;
    let number = u32::try_from(offset + 1).ok()?;
    let shared = mappings
        .get(IdRef::TmdbTv(tv))
        .any(|r| r.ids.anidb != Some(anidb) && listed(r) == Some(offset));
    let moved = offset == 0
        && record.anime_list.as_ref().is_some_and(|e| {
            e.mappings
                .iter()
                .filter(|m| m.anidb_season == 1 && m.tvdb_season == 0)
                .flat_map(|m| &m.explicit)
                .any(|(from, to)| *from == 1 && *to != [number])
        });
    let other_day = season
        .iter()
        .find(|(n, _)| *n == number)
        .and_then(|(_, d)| day_number(d.as_deref()?))
        .zip(aired.and_then(day_number))
        .is_some_and(|(a, b)| a.abs_diff(b) > 31);
    Some((number, !(shared || moved || other_day)))
}

/// Days of `YYYY-MM-DD` on one scale, for the distance of two dates.
fn day_number(date: &str) -> Option<i64> {
    let mut parts = date.get(..10)?.split('-').map(str::parse::<i64>);
    let (y, m, d) = (
        parts.next()?.ok()?,
        parts.next()?.ok()?,
        parts.next()?.ok()?,
    );
    if !(1..=12).contains(&m) || !(1..=31).contains(&d) {
        return None;
    }
    // Days from civil, years beginning in March.
    let y = if m <= 2 { y - 1 } else { y };
    let of_year = (153 * ((m + 9) % 12) + 2) / 5 + d - 1;
    Some(365 * y + y.div_euclid(4) - y.div_euclid(100) + y.div_euclid(400) + of_year)
}

/// The Shikimori entry of `title` when it is a special or an OVA the
/// mapping does not know: its series is found through its parent
/// ([`parent_series`]).
pub(crate) fn unmapped_special<'a>(
    title: &str,
    results: &'a [AnimeShort],
    mappings: &MappingIndex,
) -> Option<&'a AnimeShort> {
    let (found, _) = pick_exact(title, results)?;
    let side = matches!(
        found.kind.as_deref(),
        Some("special" | "tv_special" | "ova" | "ona")
    );
    let known = u32::try_from(found.id)
        .ok()
        .and_then(|mal| mappings.find(IdRef::Mal(mal)))
        .is_some_and(|r| r.anime_list.is_some());
    (side && !known).then_some(found)
}

/// The TMDB series of a special's parent (`Parent story`, then
/// `Prequel`): the series the mapping files that entry under, in any
/// season. A special without a mapping of its own is filed there, for the
/// user to confirm (ADR-0227).
pub(crate) fn parent_series(related: &[Related], mappings: &MappingIndex) -> Option<u64> {
    ["parent story", "prequel"].iter().find_map(|relation| {
        related
            .iter()
            .filter(|r| {
                r.relation
                    .as_deref()
                    .is_some_and(|x| x.eq_ignore_ascii_case(relation))
            })
            .filter_map(|r| r.anime.as_ref())
            .find_map(|a| {
                let mal = u32::try_from(a.id).ok()?;
                let entry = mappings.find(IdRef::Mal(mal))?.anime_list.as_ref()?;
                entry.tmdb_tv.map(u64::from)
            })
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn result(id: u64, russian: &str) -> AnimeShort {
        serde_json::from_value(serde_json::json!({
            "id": id, "name": "Romaji", "russian": russian,
        }))
        .expect("AnimeShort")
    }

    #[test]
    fn picks_the_same_russian_title_without_punctuation() {
        let rs = [
            result(1, "Тестовый сериал"),
            result(2, "Тестовый сериал: Фильм"),
        ];
        assert_eq!(pick("Тестовый сериал Фильм", &rs).map(|r| r.id), Some(2));
        assert_eq!(pick("тестовый  сериал", &rs).map(|r| r.id), Some(1));
    }

    #[test]
    fn two_equal_titles_are_no_answer() {
        let rs = [result(1, "Тестовый сериал"), result(2, "Тестовый сериал")];
        assert!(pick("Тестовый сериал", &rs).is_none());
    }

    #[test]
    fn a_part_tag_written_otherwise_matches_for_review() {
        let rs = [result(9, "Тестовый сериал S: Подзаголовок части")];
        let got = pick_exact("Тестовый сериал 2 Подзаголовок части", &rs);
        assert_eq!(got.map(|(r, exact)| (r.id, exact)), Some((9, false)));
        // A different word that is not a short tag does not match.
        assert!(pick_exact("Тестовый сериал другой Подзаголовок части", &rs).is_none());
    }

    #[test]
    fn a_cut_long_title_matches_its_start() {
        let rs = [result(
            7,
            "Очень длинное название одного ранобэ про вторую жизнь героя",
        )];
        let cut = "Очень длинное название одного ранобэ про вто";
        assert_eq!(pick(cut, &rs).map(|r| r.id), Some(7));
        // A short title is not taken for a cut one.
        assert!(pick("Очень длинное", &rs).is_none());
    }

    fn record(movie: Option<u32>, tv: Option<u32>, season: Option<SeasonRef>) -> Record {
        Record {
            anime_list: Some(pa_anime_mappings::anime_lists::AnimeListEntry {
                tmdb_movie: movie.into_iter().collect(),
                tmdb_tv: tv,
                tmdb_season: season,
                ..Default::default()
            }),
            ..Default::default()
        }
    }

    #[test]
    fn mapping_names_films_and_regular_seasons_only() {
        let film = record(Some(10), None, None);
        assert_eq!(tmdb_of(&film), Some((MediaKind::Movie, 10)));
        let series = record(None, Some(20), Some(SeasonRef::Season(1)));
        assert_eq!(tmdb_of(&series), Some((MediaKind::Tv, 20)));
        // Specials and absolute numbering wait for the layout of ADR-0227.
        assert_eq!(
            tmdb_of(&record(None, Some(20), Some(SeasonRef::Season(0)))),
            None
        );
        assert_eq!(
            tmdb_of(&record(None, Some(20), Some(SeasonRef::Absolute))),
            None
        );
        assert_eq!(tmdb_of(&Record::default()), None);
    }

    fn index() -> MappingIndex {
        let list = r#"<anime-list>
  <anime anidbid="100" tvdbid="1" defaulttvdbseason="1" tmdbtv="7" tmdbseason="1"><name>Test Show</name></anime>
  <anime anidbid="101" tvdbid="1" defaulttvdbseason="0" tmdbtv="7" tmdbseason="0" tmdboffset="2"><name>Test Show OVA</name></anime>
  <anime anidbid="102" tvdbid="1" defaulttvdbseason="0" tmdbtv="7" tmdbseason="0" tmdboffset="3" imdbid="tt0000001"><name>Test Show Movie</name></anime>
</anime-list>"#;
        let offline: Vec<pa_anime_mappings::offline_db::OfflineEntry> =
            serde_json::from_value(serde_json::json!([
                {"anidb": 100, "mal": 500, "title": "Test Show", "type": "TV"},
                {"anidb": 101, "mal": 501, "title": "Test Show OVA", "type": "OVA"},
                {"anidb": 102, "mal": 502, "title": "Test Show Movie", "type": "MOVIE"},
            ]))
            .expect("offline entries");
        let mut index = MappingIndex::new();
        index.add_offline(offline);
        index.add_anime_lists(pa_anime_mappings::anime_lists::parse(list).expect("list"));
        index
    }

    #[test]
    fn the_record_decides_the_kind() {
        let idx = index();
        let rs = [
            result(500, "Тестовый сериал"),
            result(501, "Тестовый сериал: Подзаголовок"),
        ];
        let series = tmdb_by_russian("Тестовый сериал", &rs, &idx);
        assert_eq!(
            series.map(|f| (f.kind, f.tmdb, f.specials)),
            Some((MediaKind::Tv, Some(7), None))
        );
        // TMDB specials, whatever the file said (ADR-0227).
        let ova = tmdb_by_russian("Тестовый сериал Подзаголовок", &rs, &idx);
        assert_eq!(
            ova.map(|f| (f.kind, f.tmdb, f.specials, f.exact)),
            Some((MediaKind::Tv, Some(7), Some(101), true))
        );
        // A feature film is not made a special of the series.
        let mut film = result(501, "Тестовый сериал: Подзаголовок");
        film.kind = Some("movie".to_owned());
        // Without an IMDb id the film is not found here...
        assert!(tmdb_by_russian("Тестовый сериал Подзаголовок", &[film], &idx).is_none());
        // ...with one, TMDB is asked for the film by it.
        let mut film = result(502, "Тестовый сериал: Фильм");
        film.kind = Some("movie".to_owned());
        let found = tmdb_by_russian("Тестовый сериал Фильм", &[film], &idx);
        assert_eq!(
            found.map(|f| (f.kind, f.tmdb, f.imdb)),
            Some((MediaKind::Movie, None, Some("tt0000001".to_owned())))
        );
    }

    /// BUG-414: the air date names the special; the list's number counts only
    /// where nothing speaks against it.
    #[test]
    fn a_special_is_found_by_its_day() {
        let list = r#"<anime-list>
  <anime anidbid="201" tvdbid="1" defaulttvdbseason="0" tmdbtv="7" tmdbseason="0" tmdboffset="2"><name>Sure</name></anime>
  <anime anidbid="202" tvdbid="1" defaulttvdbseason="0" tmdbtv="7" tmdbseason="0"><name>Moved</name><mapping-list><mapping anidbseason="1" tvdbseason="0">;1-9;</mapping></mapping-list></anime>
  <anime anidbid="203" tvdbid="1" defaulttvdbseason="0" tmdbtv="7" tmdbseason="0" tmdboffset="5"><name>Twin A</name></anime>
  <anime anidbid="204" tvdbid="1" defaulttvdbseason="0" tmdbtv="7" tmdbseason="0" tmdboffset="5"><name>Twin B</name></anime>
</anime-list>"#;
        let mut index = MappingIndex::new();
        index.add_anime_lists(pa_anime_mappings::anime_lists::parse(list).expect("list"));
        let dated: Vec<(u32, Option<String>)> = [
            (1, "2009-12-25"),
            (3, "2010-07-24"),
            (8, "2013-07-26"),
            (9, "2014-03-27"),
        ]
        .into_iter()
        .map(|(n, d)| (n, Some(d.to_owned())))
        .collect();
        let of = |anidb, aired, season: &[_]| special_number(&index, 7, anidb, aired, season);
        // Its own day, whatever the list says; a day apart is a time zone.
        assert_eq!(of(202, Some("2014-03-27"), &dated), Some((9, true)));
        assert_eq!(of(202, Some("2014-03-28"), &dated), Some((9, true)));
        // Without a date: the list, if it does not contradict itself.
        assert_eq!(of(201, None, &[]), Some((3, true)));
        assert_eq!(of(202, None, &[]), Some((1, false)));
        assert_eq!(of(203, None, &[]), Some((6, false)));
        // TMDB's third special aired in another year.
        assert_eq!(of(201, Some("2016-01-01"), &dated), Some((3, false)));
        assert_eq!(of(999, None, &[]), None);
        assert_eq!(
            day_number("2012-03-01").unwrap() - day_number("2012-02-28").unwrap(),
            2
        );
    }

    #[test]
    fn specials_words_match_in_any_form() {
        let rs = [result(9, "Тестовый фильм — Спецвыпуск")];
        assert_eq!(pick("Тестовый фильм - Спешл", &rs).map(|r| r.id), Some(9));
        assert!(pick("Тестовый фильм", &rs).is_none());
    }

    #[test]
    fn an_unmapped_special_is_filed_under_its_parents_series() {
        let idx = index();
        let mut special = result(900, "Тестовый сериал: Спецвыпуск");
        special.kind = Some("special".to_owned());
        let rs = [special];
        let found = unmapped_special("Тестовый сериал Спешл", &rs, &idx).map(|r| r.id);
        assert_eq!(found, Some(900));
        // A mapped entry is not one.
        let mut ova = result(501, "Тестовый сериал: Подзаголовок");
        ova.kind = Some("ova".to_owned());
        assert!(unmapped_special("Тестовый сериал Подзаголовок", &[ova], &idx).is_none());
        let related: Vec<Related> = serde_json::from_value(serde_json::json!([
            {"relation": "Adaptation", "anime": null},
            {"relation": "Parent story", "anime": {"id": 502, "name": "Test Show Movie"}},
        ]))
        .expect("related");
        // The parent, a film filed among the specials of series 7.
        assert_eq!(parent_series(&related, &idx), Some(7));
        assert_eq!(parent_series(&[], &idx), None);
    }

    #[test]
    fn cyrillic_titles_only() {
        assert!(is_cyrillic("Тестовый сериал"));
        assert!(!is_cyrillic("Test Show"));
    }
}
