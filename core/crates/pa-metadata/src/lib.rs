// SPDX-License-Identifier: MPL-2.0
//! Metadata provider clients of Kinolune — the network layer *outside* the
//! sans-IO recognition core (research 03 §7.2, META-009).
//!
//! The core (`pa-recognition`) asks for provider data through
//! [`pa_recognition::provider::Provider`]; this crate implements it for live
//! providers. Building blocks shared by all providers:
//!
//! - [`http`]: `GET`-only [`HttpTransport`](http::HttpTransport), live
//!   implementation on `ureq` + rustls (feature `http`, on by default);
//! - [`replay`]: HTTP cassettes for tests and offline tools — tests never
//!   touch the network;
//! - [`rate`]: token-bucket rate limiter and 429/5xx retry backoff;
//! - [`cache`]: `ProviderCache` with TTL, stale fallback and the six-month
//!   hard limit from TMDB's terms; in-memory and SQLite implementations;
//! - [`key`]: project key from the build plus the user's own key;
//! - [`key_source`]: `ApiKeySource`, the one order user → our service →
//!   build and one code for key and quota failures (SUB-003);
//! - [`proxy`]: requests through our service for Kinolune+ (SUB-014);
//! - [`clock`]: injectable time;
//! - [`attribution`]: what the Credits screen (UI-016) must show.
//!
//! Providers: [`tmdb`] (search, details, translations, alternative titles,
//! external ids, images, collections, seasons, episode groups, `/find`);
//! [`anilist`] (GraphQL: anime search, titles and synonyms, MAL ids,
//! relations; adaptive 30–90 req/min) and [`shikimori`] (REST: Russian
//! titles and synopses by MAL id; 5 req/s, 90 req/min), both keyless and
//! built on the shared [`fetch`] pipeline (META-010). Music (META-021):
//! [`musicbrainz`] (releases, release groups, artists; one request per
//! second) and [`coverart`] (Cover Art Archive image index), keyless too.
//! [`acoustid`] (MUS-017): the recordings and releases an audio
//! fingerprint belongs to, only after the user's consent and with a key.
//! [`openlibrary`] (MUS-019): audiobook descriptions and covers, keyless.
//! [`tracemoe`] (META-031): which anime and episode a video frame is from,
//! only after the user's consent. [`opensubtitles`] (PLAY-008): subtitles
//! by moviehash and IMDb/TMDB id, the download quota and the download,
//! and the movie or episode a moviehash belongs to (META-012);
//! [`subdl`] (PLAY-016): the second subtitle source, by IMDb/TMDB id or
//! title, ZIP archives unpacked by [`zip_archive`].
//! META-012 adds [`tvmaze`] (daily shows by air date, keyless, CC BY-SA),
//! [`tvdb`] (TheTVDB v4, only with the user's own key) and [`fanart`]
//! (clear logos and clear art; project key plus personal key).
//!
//! ```
//! use std::sync::Arc;
//! use pa_metadata::{cache::MemoryCache, clock::ManualClock, key::Keys};
//! use pa_metadata::http::HttpResponse;
//! use pa_metadata::replay::ReplayTransport;
//! use pa_metadata::tmdb::{MediaKind, TmdbClient, TmdbConfig};
//!
//! let transport = ReplayTransport::default();
//! transport.push(
//!     "/movie/1?append_to_response=images&include_image_language=null&language=ru-RU",
//!     HttpResponse { status: 200, headers: vec![], body: r#"{"id":1,"title":"Пример"}"#.into() },
//! );
//! let client = TmdbClient::new(
//!     TmdbConfig::default(),
//!     Keys::none().with_user_key(Some("test-key")),
//!     Arc::new(transport),
//!     Arc::new(MemoryCache::default()),
//!     Arc::new(ManualClock::at_unix(1_700_000_000)),
//! );
//! let movie = client.details(MediaKind::Movie, 1).unwrap();
//! assert_eq!(movie.title.as_deref(), Some("Пример"));
//! ```

#![forbid(unsafe_code)]
#![warn(missing_docs)]

pub mod acoustid;
pub mod anidb;
pub mod anilist;
pub mod attribution;
pub mod cache;
pub mod clock;
pub mod coverart;
pub mod fanart;
pub mod fetch;
mod flight;
pub mod http;
pub mod jikan;
pub mod key;
pub mod key_source;
pub mod kitsu;
pub mod musicbrainz;
pub mod openlibrary;
pub mod opensubtitles;
pub mod proxy;
pub mod rate;
pub mod replay;
pub mod shared;
pub mod shikimori;
pub mod subdl;
pub mod tmdb;
pub mod tracemoe;
pub mod tvdb;
pub mod tvmaze;
pub mod wikimedia;
pub mod zip_archive;

/// `User-Agent` of live clients: the app name (also the name of the
/// project's Shikimori OAuth application), version and project URL. Never
/// a browser string.
pub const USER_AGENT: &str = concat!(
    "Kinolune/",
    env!("CARGO_PKG_VERSION"),
    " (+https://github.com/DenisHumen/kinolune)"
);
