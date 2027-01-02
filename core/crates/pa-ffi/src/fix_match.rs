// SPDX-License-Identifier: MPL-2.0
//! «Fix match» on Apple TV (TV-026): the results the last search weighed, a
//! search by title, id or page link, and the answer of the person. The same
//! calls of `pa-catalog` as the phone app (`pa-frb`, UI-012) makes.

use pa_catalog as c;

use crate::library::{CoreLibraryBrowser, LibraryBrowseError};

/// A film or a show the files may be.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MatchOption {
    /// `tmdb` or `anilist`.
    pub provider: String,
    /// `movie` or `tv` of TMDB; empty for an anime entry.
    pub ext_kind: String,
    pub ext_id: String,
    pub title: String,
    pub original_title: Option<String>,
    pub year: Option<i32>,
    pub poster_url: Option<String>,
    pub overview: Option<String>,
    /// A series, not a film.
    pub series: bool,
    /// The library shows this one now.
    pub current: bool,
}

impl From<c::ReviewCandidate> for MatchOption {
    fn from(r: c::ReviewCandidate) -> Self {
        Self {
            series: r.ext_kind == "tv" || (r.ext_kind.is_empty() && r.signals.kind != "movie"),
            provider: r.provider,
            ext_kind: r.ext_kind,
            ext_id: r.ext_id,
            title: r.title,
            original_title: r.original_title,
            year: r.year.and_then(|y| i32::try_from(y).ok()),
            poster_url: r.poster_url,
            overview: r.overview,
            current: r.current,
        }
    }
}

/// `Title 2005` and `Title (2005)`: the year goes apart. A title that is a
/// year stays one.
fn title_and_year(text: &str) -> (&str, Option<i64>) {
    let text = text.trim();
    let bare = text.trim_end_matches(')');
    let Some((title, last)) = bare.rsplit_once([' ', '(']) else {
        return (text, None);
    };
    let title = title.trim_end_matches(['(', ' ']);
    let year = last.parse::<i64>().ok().filter(|y| {
        last.len() == 4 && last.bytes().all(|b| b.is_ascii_digit()) && (1880..=2100).contains(y)
    });
    match year {
        Some(y) if !title.is_empty() => (title, Some(y)),
        _ => (text, None),
    }
}

/// Once each, in the order they came.
fn once(options: Vec<c::ReviewCandidate>) -> Vec<MatchOption> {
    let mut out: Vec<MatchOption> = Vec::with_capacity(options.len());
    for o in options.into_iter().map(MatchOption::from) {
        let same = |x: &MatchOption| {
            x.provider == o.provider && x.ext_kind == o.ext_kind && x.ext_id == o.ext_id
        };
        if !out.iter().any(same) {
            out.push(o);
        }
    }
    out
}

/// What the person typed: a page link or an id says it itself; words are a
/// title, and of both kinds, as a show taken for a film is the usual mistake.
pub(crate) fn find(
    catalog: &c::Catalog,
    providers: &c::MetadataProviders,
    item: c::ItemRef,
    text: &str,
) -> Result<Vec<MatchOption>, c::Error> {
    let text = text.trim();
    let work = catalog.work_of_item(item)?;
    let digits = !text.is_empty() && text.bytes().all(|b| b.is_ascii_digit());
    if !digits {
        let named = catalog.review_lookup(providers, work, text)?;
        if named.source.is_some() {
            return Ok(once(named.candidates));
        }
    }
    let (title, year) = title_and_year(text);
    let mut found = catalog.review_search(providers, work, title, year)?;
    let other = if catalog.fix_report(work)?.kind == "movie" {
        "show"
    } else {
        "movie"
    };
    // The other kind is an extra: without it the first answer still stands.
    found.extend(
        catalog
            .guess_search(providers, other, title, year)
            .unwrap_or_default(),
    );
    if digits {
        // Also a title («300»), so it comes last.
        let named = catalog.review_lookup(providers, work, text);
        found.extend(named.map(|n| n.candidates).unwrap_or_default());
    }
    Ok(once(found))
}

/// Takes `option` for the title, for good; the id it has in the library now.
pub(crate) fn apply(
    catalog: &c::Catalog,
    item: c::ItemRef,
    option: &MatchOption,
) -> Result<String, c::Error> {
    let work = catalog.work_of_item(item)?;
    let report = if option.current {
        catalog.review_confirm(work)?;
        catalog.fix_report(work)?
    } else {
        catalog.review_apply(work, &option.provider, &option.ext_kind, &option.ext_id)?
    };
    Ok(if report.kind == "movie" {
        c::ItemRef::Movie(report.work_id)
    } else {
        c::ItemRef::Show(report.work_id)
    }
    .to_string())
}

#[uniffi::export]
impl CoreLibraryBrowser {
    /// What the title may be, the best first, from the last search. An
    /// episode stands for its show. No network.
    pub fn match_options(&self, item_id: String) -> Result<Vec<MatchOption>, LibraryBrowseError> {
        let item = crate::actions::item_ref(&item_id)?;
        Ok(once(self.catalog.match_candidates(item)?))
    }

    /// Searches films and shows by title (with a year or without), or by an
    /// id or a page link of TMDB, IMDb, TheTVDB, AniDB, AniList, MyAnimeList
    /// or Shikimori. Blocks on the network, changes nothing. After
    /// [`prepare_anime_data`](Self::prepare_anime_data).
    pub fn find_match(
        &self,
        item_id: String,
        text: String,
        language: String,
    ) -> Result<Vec<MatchOption>, LibraryBrowseError> {
        let item = crate::actions::item_ref(&item_id)?;
        let providers = self.match_providers(&language)?;
        Ok(find(&self.catalog, &providers, item, &text)?)
    }

    /// The files are `option` from now on, here and on the other devices of
    /// the family; no scan changes it. Returns the id of the title, which is
    /// another one when a film became a show. Its description comes with
    /// [`describe_match`](Self::describe_match).
    pub fn apply_match(
        &self,
        item_id: String,
        option: MatchOption,
    ) -> Result<String, LibraryBrowseError> {
        let item = crate::actions::item_ref(&item_id)?;
        let id = apply(&self.catalog, item, &option)?;
        self.tell_family();
        Ok(id)
    }

    /// Fetches the poster and the description after
    /// [`apply_match`](Self::apply_match). Blocks on the network; `false`: not
    /// everything came, the next [`describe_library`](Self::describe_library)
    /// asks again.
    pub fn describe_match(&self, language: String) -> Result<bool, LibraryBrowseError> {
        let dir = self.match_dir()?;
        let token = c::CancelToken::new();
        Ok(self
            .details(&dir, &language, &token, &mut |_, _| {})
            .is_ok())
    }
}

#[cfg(test)]
mod tests {
    use std::path::Path;
    use std::sync::Arc;

    use pa_library::rusqlite::{Connection, params};
    use pa_metadata::cache::MemoryCache;
    use pa_metadata::clock::ManualClock;
    use pa_metadata::http::{HttpRequest, HttpResponse, HttpTransport, TransportError};
    use pa_metadata::key::Keys;
    use pa_metadata::tmdb::{TmdbClient, TmdbConfig};

    use super::*;

    #[test]
    fn a_year_at_the_end_is_not_the_title() {
        for (text, title, year) in [
            ("Ash Hollow 2004", "Ash Hollow", Some(2004)),
            (" Ash Hollow (2004) ", "Ash Hollow", Some(2004)),
            ("Ash Hollow", "Ash Hollow", None),
            ("1917", "1917", None),
            ("Level 12345", "Level 12345", None),
            ("Rocket 7", "Rocket 7", None),
            ("", "", None),
        ] {
            assert_eq!(title_and_year(text), (title, year), "{text}");
        }
    }

    /// A film and a show of one name.
    struct Fake;

    impl HttpTransport for Fake {
        fn get(&self, r: &HttpRequest) -> Result<HttpResponse, TransportError> {
            let body = match r.path.as_str() {
                "/search/movie" => {
                    r#"{"page":1,"results":[{"id":700201,"title":"Night Teacher Mori",
                        "release_date":"2003-04-01"}]}"#
                }
                "/search/tv" => {
                    r#"{"page":1,"results":[{"id":700202,"name":"Night Teacher Mori",
                        "first_air_date":"1999-06-30"}]}"#
                }
                "/tv/700202" => {
                    r#"{"id":700202,"name":"Night Teacher Mori","original_language":"ja",
                        "first_air_date":"1999-06-30","seasons":[]}"#
                }
                _ => "",
            };
            Ok(HttpResponse {
                status: if body.is_empty() { 404 } else { 200 },
                headers: vec![],
                body: body.to_owned(),
            })
        }
    }

    fn providers() -> c::MetadataProviders {
        let mut config = TmdbConfig::default();
        config.retry.max_retries = 0;
        c::MetadataProviders {
            tmdb: Some(Arc::new(TmdbClient::new(
                config,
                Keys::none().with_user_key(Some("test-key")),
                Arc::new(Fake),
                Arc::new(MemoryCache::default()),
                Arc::new(ManualClock::at_unix(1_800_000_000)),
            ))),
            anilist: None,
            shikimori: None,
            anime_mappings: None,
            anime_titles: None,
            extra: Default::default(),
            ai: None,
            translator: None,
        }
    }

    fn library(dir: &Path) -> (c::Catalog, c::ItemRef) {
        let files = dir.join("media");
        std::fs::create_dir_all(&files).unwrap();
        std::fs::write(files.join("Mori Lesson One.mkv"), [7u8; 4096]).unwrap();
        let catalog = c::Catalog::open(dir.join("library.db")).unwrap();
        catalog
            .add_source(None, "local", "Media", files.to_str().unwrap(), None)
            .unwrap();
        catalog
            .scan(None, &c::CancelToken::new(), &mut |_| {})
            .unwrap();
        let work: i64 = Connection::open(catalog.path())
            .unwrap()
            .query_row("SELECT id FROM works", params![], |r| r.get(0))
            .unwrap();
        (catalog, c::ItemRef::Movie(work))
    }

    #[test]
    fn a_show_taken_for_a_film_is_found_and_becomes_a_show() {
        let dir = tempfile::tempdir().unwrap();
        let (catalog, item) = library(dir.path());
        let found = find(&catalog, &providers(), item, "Night Teacher Mori").unwrap();
        let ids: Vec<_> = found
            .iter()
            .map(|o| (o.ext_id.as_str(), o.series))
            .collect();
        assert_eq!(ids, [("700201", false), ("700202", true)]);

        let link = "https://www.themoviedb.org/tv/700202-night-teacher-mori";
        let named = find(&catalog, &providers(), item, link).unwrap();
        assert_eq!(named.len(), 1);
        assert_eq!(named[0].ext_id, "700202");

        let id = apply(&catalog, item, &found[1]).unwrap();
        assert!(id.starts_with('s'), "{id}");
        let show: c::ItemRef = id.parse().unwrap();
        let work = catalog.work_of_item(show).unwrap();
        assert_eq!(catalog.fix_report(work).unwrap().kind, "show");
    }
}
