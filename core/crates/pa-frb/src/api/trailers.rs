// SPDX-License-Identifier: MPL-2.0
//! The trailer of a movie or show page (UI-036, ADR-0100) for Dart.
//!
//! [`CoreLibrary::trailer`] picks it with `pa-trailers`: the user's own
//! trailer file, else the media server's trailer (Dart asks
//! `CoreJellyfin::server_trailer` and passes the URL in), else — with
//! internet trailers on — a TMDB video (YouTube or Vimeo) for the official
//! embedded player. TMDB is asked only when it is the last resort; the
//! pick is stored in the library (UI-074) and goes with the title.

use std::path::PathBuf;
use std::sync::Arc;

use pa_catalog as c;
use pa_catalog::pa_metadata as m;

use crate::api::details::{CoreExtra, CoreFileRef};
use crate::api::library::{CoreLibrary, LibraryError, item_ref};

type Result<T> = std::result::Result<T, LibraryError>;

/// What [`CoreLibrary::trailer`] needs besides the item.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreTrailerRequest {
    /// UI language (`ru`, `en-US`): the first language a video is wanted
    /// in; then the title's original language, then English.
    pub ui_language: String,
    /// DSN-019: the language the user chose for this title's trailer
    /// ([`CoreLibrary::trailer_languages`]); it goes before all others.
    pub language: Option<String>,
    /// Internet trailers (TMDB, YouTube, Vimeo) are allowed.
    pub internet: bool,
    /// The media server's trailer stream URL, if it has one
    /// (`CoreJellyfin::server_trailer`).
    pub server_url: Option<String>,
    /// The user's own TMDB key; `None` uses the key built into the app.
    pub tmdb_api_key: Option<String>,
    /// Directory of the provider response cache (as for metadata runs).
    pub cache_dir: String,
}

/// The trailer a page plays.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreTrailer {
    /// `file`, `server`, `youtube` or `vimeo`.
    pub source: String,
    /// `file`: the extra to play.
    pub extra: Option<CoreExtra>,
    /// `server`: the stream URL (contains a token: do not log it);
    /// `youtube`/`vimeo`: the page of the video at its site (opens the
    /// site's app where no embedded player is possible).
    pub url: Option<String>,
    /// `youtube`/`vimeo`: the validated video id for the embedded player.
    pub video_key: Option<String>,
    pub name: String,
    /// ISO 639-1, if known.
    pub language: Option<String>,
    /// `trailer`, `teaser` or `clip`.
    pub video_type: String,
}

impl CoreLibrary {
    /// The trailer of movie or show `item_id`, or `None` (then the page
    /// shows its slowly moving backdrop). Blocks on TMDB when it is asked;
    /// a TMDB failure is "no trailer", not an error.
    pub fn trailer(
        &self,
        item_id: String,
        request: CoreTrailerRequest,
    ) -> Result<Option<CoreTrailer>> {
        let item = item_ref(&item_id)?;
        let catalog = self.catalog();
        let details = catalog.details(item)?;
        let types: Vec<&str> = details
            .extras
            .iter()
            .map(|e| e.extra_type.as_str())
            .collect();
        let choice =
            pa_trailers::choose(&types, request.server_url.clone(), request.internet, || {
                online(&catalog, item, &details, &request)
            });
        Ok(choice.map(|choice| match choice {
            pa_trailers::Choice::Own(i) => {
                let e = details.extras[i].clone();
                CoreTrailer {
                    source: "file".into(),
                    name: e.title.clone(),
                    video_type: e.extra_type.clone(),
                    extra: Some(CoreExtra {
                        file: CoreFileRef::from(e.file),
                        extra_type: e.extra_type,
                        title: e.title,
                        size_bytes: e.size_bytes,
                        duration_ms: e.duration_ms,
                    }),
                    url: None,
                    video_key: None,
                    language: None,
                }
            }
            pa_trailers::Choice::Server(url) => CoreTrailer {
                source: "server".into(),
                extra: None,
                url: Some(url),
                video_key: None,
                name: String::new(),
                language: None,
                video_type: "trailer".into(),
            },
            pa_trailers::Choice::Online(t) => CoreTrailer {
                source: t.site.as_str().into(),
                extra: None,
                url: Some(t.watch_url()),
                video_key: Some(t.key),
                name: t.name,
                language: t.language,
                video_type: t.video_type.as_str().into(),
            },
        }))
    }
}

/// `item` at TMDB, if it has an id there.
fn due_of(
    catalog: &c::Catalog,
    item: c::ItemRef,
    details: &c::ItemDetails,
) -> Option<c::TrailerDue> {
    let id = details.external_ids.iter().find(|x| x.provider == "tmdb")?;
    Some(c::TrailerDue {
        item,
        tmdb_id: id.id.trim().parse().ok()?,
        kind: id.kind.clone(),
        original_language: catalog.original_language(item).ok().flatten(),
    })
}

/// The TMDB video of `item`, if it has a TMDB id: the stored pick (UI-074),
/// else TMDB's answer, which is stored.
fn online(
    catalog: &c::Catalog,
    item: c::ItemRef,
    details: &c::ItemDetails,
    request: &CoreTrailerRequest,
) -> Option<pa_trailers::OnlineTrailer> {
    let due = due_of(catalog, item, details)?;
    let usual =
        pa_trailers::preferred_languages(&request.ui_language, due.original_language.as_deref());
    let languages = pa_trailers::chosen_first(&usual, request.language.as_deref());
    if let Ok(Some(known)) = catalog.trailer_choice(item, &languages.join(","), due.tmdb_id) {
        // An old pick is good enough to show: `prepare_trailers` asks again.
        if known.trailer.is_some() || known.fresh {
            return known.trailer.and_then(from_stored);
        }
    }
    let client = client(request.tmdb_api_key.as_deref(), &request.cache_dir)?;
    ask(catalog, &client, &due, &usual, &languages)
        .ok()
        .flatten()
}

fn from_stored(t: c::StoredTrailer) -> Option<pa_trailers::OnlineTrailer> {
    pa_trailers::OnlineTrailer::restore(&t.site, &t.video_key, t.name, t.language, &t.video_type)
}

fn client(key: Option<&str>, cache_dir: &str) -> Option<m::tmdb::TmdbClient> {
    let cache_dir = PathBuf::from(cache_dir);
    std::fs::create_dir_all(&cache_dir).ok()?;
    let cache = m::cache::SqliteCache::open(&cache_dir.join("provider-cache.sqlite")).ok()?;
    let key = key.map(str::trim).filter(|k| !k.is_empty());
    Some(
        m::tmdb::TmdbClient::live(m::tmdb::TmdbConfig::default(), key, Arc::new(cache))
            .with_source(super::provider_proxy::key_source().clone()),
    )
}

/// The videos of a title at TMDB in the `usual` languages. The request is
/// the same whatever language was chosen, so the provider cache answers it.
fn videos(
    client: &m::tmdb::TmdbClient,
    due: &c::TrailerDue,
    usual: &[String],
) -> std::result::Result<Vec<pa_trailers::TmdbVideo>, ()> {
    let kind = match due.kind.as_str() {
        "movie" => m::tmdb::MediaKind::Movie,
        "tv" => m::tmdb::MediaKind::Tv,
        _ => return Ok(Vec::new()),
    };
    let body = client
        .videos(
            kind,
            due.tmdb_id,
            &pa_trailers::include_video_language(usual),
        )
        .map_err(|_| ())?;
    pa_trailers::parse_tmdb_videos(&body).map_err(|_| ())
}

/// Asks TMDB for the videos of a title, picks one by `languages` (the
/// `usual` ones, the chosen one first) and stores the pick. An error (no
/// key, offline, rate limited) stores nothing.
fn ask(
    catalog: &c::Catalog,
    client: &m::tmdb::TmdbClient,
    due: &c::TrailerDue,
    usual: &[String],
    languages: &[String],
) -> std::result::Result<Option<pa_trailers::OnlineTrailer>, ()> {
    if !matches!(due.kind.as_str(), "movie" | "tv") {
        return Ok(None);
    }
    let videos = videos(client, due, usual)?;
    let pick = pick(catalog, videos, languages);
    let stored = pick.as_ref().map(|t| c::StoredTrailer {
        site: t.site.as_str().into(),
        video_key: t.key.clone(),
        name: t.name.clone(),
        language: t.language.clone(),
        video_type: t.video_type.as_str().into(),
    });
    let _ =
        catalog.save_trailer_choice(due.item, &languages.join(","), due.tmdb_id, stored.as_ref());
    Ok(pick)
}

/// The languages the trailer of a title can be chosen in, without the
/// videos their site does not play here.
fn languages_of(
    catalog: &c::Catalog,
    mut videos: Vec<pa_trailers::TmdbVideo>,
    usual: &[String],
) -> Vec<String> {
    videos.retain(|v| {
        !catalog
            .is_trailer_refused(&v.site.trim().to_ascii_lowercase(), v.key.trim())
            .unwrap_or(false)
    });
    pa_trailers::online_languages(&videos, usual)
}

/// The best video that was not refused by its site (UI-036).
fn pick(
    catalog: &c::Catalog,
    mut videos: Vec<pa_trailers::TmdbVideo>,
    languages: &[String],
) -> Option<pa_trailers::OnlineTrailer> {
    loop {
        let best = pa_trailers::pick_online(&videos, languages)?;
        if !catalog
            .is_trailer_refused(best.site.as_str(), &best.key)
            .unwrap_or(false)
        {
            return Some(best);
        }
        videos.retain(|v| v.key.trim() != best.key);
    }
}

/// Errors in a row after which a batch gives up (offline, no key).
const MAX_FAILURES: u32 = 3;

impl CoreLibrary {
    /// DSN-019: the languages (ISO 639-1) the internet trailer of movie or
    /// show `item_id` can be chosen in ([`CoreTrailerRequest::language`]),
    /// the one that plays without a choice first. Empty when the title has
    /// a trailer of its own, internet trailers are off or TMDB does not
    /// answer. Blocks on TMDB unless its answer is cached.
    pub fn trailer_languages(
        &self,
        item_id: String,
        request: CoreTrailerRequest,
    ) -> Result<Vec<String>> {
        if !request.internet || request.server_url.is_some() {
            return Ok(Vec::new());
        }
        let item = item_ref(&item_id)?;
        let catalog = self.catalog();
        let details = catalog.details(item)?;
        let types: Vec<&str> = details
            .extras
            .iter()
            .map(|e| e.extra_type.as_str())
            .collect();
        if pa_trailers::pick_own(&types).is_some() {
            return Ok(Vec::new());
        }
        let Some(due) = due_of(&catalog, item, &details) else {
            return Ok(Vec::new());
        };
        let Some(client) = client(request.tmdb_api_key.as_deref(), &request.cache_dir) else {
            return Ok(Vec::new());
        };
        let usual = pa_trailers::preferred_languages(
            &request.ui_language,
            due.original_language.as_deref(),
        );
        Ok(videos(&client, &due, &usual)
            .map(|v| languages_of(&catalog, v, &usual))
            .unwrap_or_default())
    }

    /// UI-036: `source` (`youtube` or `vimeo`) does not play `video_key` in
    /// its embedded player: [`CoreLibrary::trailer`] picks the next video of
    /// the title from now on, or none.
    pub fn refuse_trailer(&self, source: String, video_key: String) -> Result<()> {
        Ok(self.catalog().refuse_trailer(&source, &video_key)?)
    }

    /// UI-074: picks the internet trailers of up to `limit` titles that
    /// have none stored yet (or an old one), so their pages show them at
    /// once. Returns how many were answered: 0 means nothing is left or
    /// TMDB does not answer. Asks TMDB only; never YouTube or Vimeo.
    pub fn prepare_trailers(
        &self,
        ui_language: String,
        tmdb_api_key: Option<String>,
        cache_dir: String,
        limit: u32,
    ) -> Result<u32> {
        let catalog = self.catalog();
        let languages =
            |original: Option<&str>| pa_trailers::preferred_languages(&ui_language, original);
        let due = catalog.trailers_due(|o| languages(o).join(","), limit as usize)?;
        if due.is_empty() {
            return Ok(0);
        }
        let Some(client) = client(tmdb_api_key.as_deref(), &cache_dir) else {
            return Ok(0);
        };
        let (mut done, mut failures) = (0, 0);
        for d in due {
            let usual = languages(d.original_language.as_deref());
            match ask(&catalog, &client, &d, &usual, &usual) {
                Ok(_) => {
                    done += 1;
                    failures = 0;
                }
                Err(()) => {
                    failures += 1;
                    if failures >= MAX_FAILURES {
                        break;
                    }
                }
            }
        }
        Ok(done)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn media(root: &std::path::Path, rel: &str, seed: u8) {
        let path = root.join(rel);
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        let data: Vec<u8> = (0..150_000u32)
            .map(|i| (i as u8).wrapping_mul(31).wrapping_add(seed))
            .collect();
        std::fs::write(path, data).unwrap();
    }

    fn request(dir: &std::path::Path, server: Option<&str>) -> CoreTrailerRequest {
        CoreTrailerRequest {
            ui_language: "ru-RU".into(),
            language: None,
            internet: true,
            server_url: server.map(str::to_owned),
            tmdb_api_key: None,
            cache_dir: dir.join("cache").to_string_lossy().into(),
        }
    }

    /// UI-036: a video its site does not embed gives way to the next one.
    #[test]
    fn a_refused_video_gives_way_to_the_next() {
        let dir = tempfile::tempdir().unwrap();
        let lib = CoreLibrary::open(dir.path().join("l.db").to_string_lossy().into()).unwrap();
        let video = |lang: &str, key: &str| pa_trailers::TmdbVideo {
            iso_639_1: Some(lang.into()),
            key: key.into(),
            site: "YouTube".into(),
            video_type: "Trailer".into(),
            ..Default::default()
        };
        let videos = vec![video("en", "enTrailer01"), video("ru", "ruTrailer01")];
        let languages = pa_trailers::preferred_languages("ru-RU", None);
        let next = || pick(&lib.catalog(), videos.clone(), &languages).map(|t| t.key);
        let offered = || languages_of(&lib.catalog(), videos.clone(), &languages);
        assert_eq!(next().as_deref(), Some("ruTrailer01"));
        assert_eq!(offered(), ["ru", "en"]);
        // DSN-019: the chosen language wins over the one of the interface.
        let english = pa_trailers::chosen_first(&languages, Some("en"));
        assert_eq!(
            pick(&lib.catalog(), videos.clone(), &english).map(|t| t.key),
            Some("enTrailer01".into())
        );
        lib.refuse_trailer("youtube".into(), "ruTrailer01".into())
            .unwrap();
        assert_eq!(next().as_deref(), Some("enTrailer01"));
        assert_eq!(offered(), ["en"], "a refused one is not offered");
        lib.refuse_trailer("youtube".into(), "enTrailer01".into())
            .unwrap();
        assert_eq!(next(), None);
    }

    /// Own file first, then the server; without a TMDB id nothing is
    /// fetched (no network in this test).
    #[test]
    fn own_trailer_file_then_server_trailer() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join("media");
        media(&root, "Movies/Arrival (2016)/Arrival.2016.mkv", 1);
        media(
            &root,
            "Movies/Arrival (2016)/Trailers/Arrival Trailer.mkv",
            2,
        );
        media(&root, "Movies/Dune (2021)/Dune.2021.mkv", 3);
        let lib = CoreLibrary::open(dir.path().join("l.db").to_string_lossy().into()).unwrap();
        let catalog = lib.catalog();
        catalog
            .add_source(None, "local", "Media", root.to_str().unwrap(), None)
            .unwrap();
        catalog
            .scan(None, &c::CancelToken::new(), &mut |_| {})
            .unwrap();
        let movies = catalog.movies().unwrap();
        let id = |title: &str| {
            movies
                .iter()
                .find(|m| m.title == title)
                .unwrap_or_else(|| panic!("{title} in {movies:?}"))
                .id
                .to_string()
        };

        let own = lib
            .trailer(id("Arrival"), request(dir.path(), Some("http://srv/t")))
            .unwrap()
            .expect("own trailer");
        assert_eq!(own.source, "file");
        let extra = own.extra.unwrap();
        assert_eq!(extra.title, "Arrival Trailer");
        assert_eq!(extra.extra_type, "trailer");
        assert!(
            extra
                .file
                .rel_path
                .ends_with("Trailers/Arrival Trailer.mkv")
        );

        let server = lib
            .trailer(id("Dune"), request(dir.path(), Some("http://srv/t")))
            .unwrap()
            .expect("server trailer");
        assert_eq!(server.source, "server");
        assert_eq!(server.url.as_deref(), Some("http://srv/t"));

        // No own file, no server, no TMDB id: none (and no request).
        assert_eq!(
            lib.trailer(id("Dune"), request(dir.path(), None)).unwrap(),
            None
        );
        // Nothing to choose a language for (and no request either).
        for (title, server) in [
            ("Arrival", None),
            ("Dune", Some("http://srv/t")),
            ("Dune", None),
        ] {
            assert!(
                lib.trailer_languages(id(title), request(dir.path(), server))
                    .unwrap()
                    .is_empty(),
                "{title}"
            );
        }
    }
}
