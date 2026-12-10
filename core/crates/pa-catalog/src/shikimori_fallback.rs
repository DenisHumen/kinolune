// SPDX-License-Identifier: MPL-2.0

//! Shikimori as the last search when TMDB knows no title of a work
//! (BUG-086, ADR-0227).
//!
//! Russian fan releases name files by the Russian titles of Shikimori,
//! which TMDB often lacks. A Shikimori result whose Russian title is the
//! work's title gives the MAL id; the Anime-Lists mapping turns it into a
//! TMDB id. Only a mapping of the work's own kind is taken here: a change of
//! kind (an OVA filed as a film, specials in season 0) needs the episode
//! layout of ADR-0227 and is left to it.

use pa_anime_mappings::anime_lists::SeasonRef;
use pa_anime_mappings::{IdRef, MappingIndex, Record};
use pa_metadata::shikimori::AnimeShort;
use pa_metadata::tmdb::MediaKind;

/// Lowercase words of `s`: punctuation is a space, spaces are single.
fn words(s: &str) -> Vec<String> {
    s.to_lowercase()
        .split(|c: char| !c.is_alphanumeric())
        .filter(|w| !w.is_empty())
        .map(str::to_owned)
        .collect()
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
}

/// The TMDB work of `title` by way of Shikimori and the mapping: a work of
/// `kind`, or TMDB specials of a series whatever the file's kind.
pub(crate) fn tmdb_by_russian(
    title: &str,
    kind: MediaKind,
    results: &[AnimeShort],
    mappings: &MappingIndex,
) -> Option<Found> {
    let (found, exact) = pick_exact(title, results)?;
    let mal = u32::try_from(found.id).ok()?;
    let record = mappings.find(IdRef::Mal(mal))?;
    if let Some((k, tmdb)) = tmdb_of(record) {
        return (k == kind).then_some(Found {
            tmdb: Some(tmdb),
            imdb: None,
            mal: found.id,
            specials: None,
            exact,
        });
    }
    let entry = record.anime_list.as_ref()?;
    // A feature film stays a film even where Anime-Lists files it among
    // the series' specials (ADR-0227, the owner's default); TMDB knows it
    // by its IMDb id.
    if found.kind.as_deref() == Some("movie") {
        let imdb = entry.imdb.first().filter(|_| kind == MediaKind::Movie)?;
        return Some(Found {
            tmdb: None,
            imdb: Some(imdb.clone()),
            mal: found.id,
            specials: None,
            exact,
        });
    }
    match (entry.tmdb_tv, entry.tmdb_season, record.ids.anidb) {
        (Some(tv), Some(SeasonRef::Season(0)), Some(anidb)) => Some(Found {
            tmdb: Some(u64::from(tv)),
            imdb: None,
            mal: found.id,
            specials: Some(anidb),
            exact,
        }),
        _ => None,
    }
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
    fn series_of_the_same_kind_and_specials_of_any_kind() {
        let idx = index();
        let rs = [
            result(500, "Тестовый сериал"),
            result(501, "Тестовый сериал: Подзаголовок"),
        ];
        let series = tmdb_by_russian("Тестовый сериал", MediaKind::Tv, &rs, &idx);
        assert_eq!(series.map(|f| (f.tmdb, f.specials)), Some((Some(7), None)));
        // A series is not taken for a work filed as a film...
        assert!(tmdb_by_russian("Тестовый сериал", MediaKind::Movie, &rs, &idx).is_none());
        // ...but TMDB specials are, whatever the file said (ADR-0227).
        let ova = tmdb_by_russian("Тестовый сериал Подзаголовок", MediaKind::Movie, &rs, &idx);
        assert_eq!(
            ova.map(|f| (f.tmdb, f.specials, f.exact)),
            Some((Some(7), Some(101), true))
        );
        // A feature film is not made a special of the series.
        let mut film = result(501, "Тестовый сериал: Подзаголовок");
        film.kind = Some("movie".to_owned());
        let film = tmdb_by_russian(
            "Тестовый сериал Подзаголовок",
            MediaKind::Movie,
            &[film],
            &idx,
        );
        // Without an IMDb id the film is not found here...
        assert!(film.is_none());
        // ...with one, TMDB is asked for the film by it.
        let mut film = result(502, "Тестовый сериал: Фильм");
        film.kind = Some("movie".to_owned());
        let found = tmdb_by_russian("Тестовый сериал Фильм", MediaKind::Movie, &[film], &idx);
        assert_eq!(
            found.map(|f| (f.tmdb, f.imdb)),
            Some((None, Some("tt0000001".to_owned())))
        );
    }

    #[test]
    fn cyrillic_titles_only() {
        assert!(is_cyrillic("Тестовый сериал"));
        assert!(!is_cyrillic("Test Show"));
    }
}
