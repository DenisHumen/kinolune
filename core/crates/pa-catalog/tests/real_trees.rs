// SPDX-License-Identifier: MPL-2.0
//! META-040: a corpus of real library trees (public titles only, no user
//! paths) run through the whole pipeline — scan, then the metadata run on
//! recorded TMDB / Shikimori / Anime-Lists answers — and compared with the
//! expected layout by work, season and episode.
//!
//! One tree is one TOML file in `tests/real_trees/` (format and how to add
//! a tree: `tests/real_trees/README.md`). A tree that fails because of an
//! open task carries `known_failure = "<ID>: reason"`: it is run and its
//! difference printed, but it does not fail the test — and it does fail
//! once it starts passing, so the mark is taken off.
//!
//! `REAL_TREE=<substring>` runs only the trees whose file name contains it;
//! `cargo test -p pa-catalog --test real_trees -- --nocapture` prints the
//! report of every tree, known failures included.

use std::collections::{BTreeMap, BTreeSet};
use std::fmt::Write as _;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use pa_catalog::pa_anime_mappings::MappingIndex;
use pa_catalog::pa_anime_mappings::{anime_lists, offline_db::OfflineEntry};
use pa_catalog::pa_metadata::cache::MemoryCache;
use pa_catalog::pa_metadata::clock::ManualClock;
use pa_catalog::pa_metadata::http::{HttpRequest, HttpResponse, HttpTransport, TransportError};
use pa_catalog::pa_metadata::key::Keys;
use pa_catalog::pa_metadata::shikimori::{ShikimoriClient, ShikimoriConfig};
use pa_catalog::pa_metadata::tmdb::{TmdbClient, TmdbConfig};
use pa_catalog::{AnimeTitles, Catalog, MetadataOptions, MetadataProviders};
use pa_library::rusqlite::Connection;
use pa_scanner::CancelToken;
use serde::Deserialize;
use serde_json::{Value, json};

// ---------------------------------------------------------------- the format

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Tree {
    /// What the tree is, in a few words.
    title: String,
    /// Where it comes from (a research note, an issue, a report).
    source: String,
    /// `"<ID>: reason"` while an open task keeps the tree from passing.
    #[serde(default)]
    known_failure: Option<String>,
    /// The shows are anime (as AniList / Shikimori say in the app): turns
    /// the anime renumbering on.
    #[serde(default)]
    anime: bool,
    /// File paths relative to the source root; `{01..24}` expands to a
    /// range, zero-padded to the width of the first number.
    files: Vec<String>,
    /// Moves after the first scan and metadata run; then both run again.
    #[serde(default)]
    moves: Vec<Move>,
    #[serde(default)]
    tmdb: TmdbData,
    #[serde(default)]
    shikimori: Vec<Shiki>,
    #[serde(default)]
    offline: Vec<Offline>,
    /// `<anime …>` lines of the upstream `anime-list-master.xml`.
    #[serde(default)]
    anime_lists: Option<String>,
    expect: Vec<Expect>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Move {
    from: String,
    to: String,
}

#[derive(Deserialize, Default)]
#[serde(deny_unknown_fields)]
struct TmdbData {
    #[serde(default)]
    tv: Vec<Tv>,
    #[serde(default)]
    movie: Vec<Movie>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Tv {
    id: u64,
    /// The name in `ru-RU` (the language the test asks in).
    name: String,
    original: String,
    year: u32,
    /// Other names the search finds it by (English, romaji).
    #[serde(default)]
    aka: Vec<String>,
    /// Season number → episode count.
    seasons: BTreeMap<String, u32>,
    /// Season number → the year it began.
    #[serde(default)]
    season_years: BTreeMap<String, u32>,
    /// Episode groups: the seasons of each in TMDB episodes
    /// (`"1x1-1x25"`).
    #[serde(default)]
    groups: Vec<Vec<String>>,
    /// Not Japanese animation: an English series with actors.
    #[serde(default)]
    live_action: bool,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Movie {
    id: u64,
    title: String,
    original: String,
    year: u32,
    #[serde(default)]
    imdb: Option<String>,
    #[serde(default)]
    aka: Vec<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Shiki {
    /// The MAL id, as Shikimori uses it.
    id: u64,
    kind: String,
    russian: String,
    #[serde(default)]
    parent: Option<u64>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Offline {
    anidb: u32,
    mal: u32,
    #[serde(rename = "type")]
    kind: String,
    episodes: u32,
    /// The main title; without it the entry is only an id.
    #[serde(default)]
    title: Option<String>,
    /// Other titles (Russian, Japanese…).
    #[serde(default)]
    synonyms: Vec<String>,
    #[serde(default)]
    year: Option<u32>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Expect {
    /// `tv:<TMDB id>`, `movie:<TMDB id>`, `local:<work title>` (a work
    /// without a TMDB id) or `unmatched` (files without a match).
    work: String,
    /// Season → episodes (`"1-24"`, `"6-26"`, `"1-3, 5"`).
    #[serde(default)]
    seasons: BTreeMap<String, String>,
    /// Files of the work; for a show it defaults to one file per episode
    /// (no versions).
    #[serde(default)]
    files: Option<usize>,
    /// Every match of the work is in this state (`auto`, `auto_review`).
    #[serde(default)]
    state: Option<String>,
    /// Files of the work that ask the user (`auto_review`).
    #[serde(default)]
    review: Option<usize>,
}

// ---------------------------------------------------------------- helpers

/// `a{01..03}b` → `a01b`, `a02b`, `a03b`; one range per pattern.
fn expand(pattern: &str) -> Vec<String> {
    let Some(open) = pattern.find('{') else {
        return vec![pattern.to_owned()];
    };
    let close = open
        + pattern[open..]
            .find('}')
            .expect("unclosed `{` in a file pattern");
    let (from, to) = pattern[open + 1..close]
        .split_once("..")
        .expect("a range is `{from..to}`");
    let width = from.len();
    let (from, to): (u32, u32) = (from.parse().unwrap(), to.parse().unwrap());
    (from..=to)
        .map(|n| format!("{}{n:0width$}{}", &pattern[..open], &pattern[close + 1..]))
        .collect()
}

/// `"1-3, 5"` → {1, 2, 3, 5}.
fn parse_ranges(s: &str) -> BTreeSet<i64> {
    let mut out = BTreeSet::new();
    for part in s.split(',').map(str::trim).filter(|p| !p.is_empty()) {
        match part.split_once('-') {
            Some((a, b)) => {
                out.extend(a.trim().parse::<i64>().unwrap()..=b.trim().parse().unwrap())
            }
            None => {
                out.insert(part.parse().unwrap());
            }
        }
    }
    out
}

/// {1, 2, 3, 5} → `"1-3, 5"`.
fn ranges(set: &BTreeSet<i64>) -> String {
    let mut parts = Vec::new();
    let mut it = set.iter().copied().peekable();
    while let Some(start) = it.next() {
        let mut end = start;
        while it.peek() == Some(&(end + 1)) {
            end = it.next().unwrap();
        }
        parts.push(if start == end {
            start.to_string()
        } else {
            format!("{start}-{end}")
        });
    }
    if parts.is_empty() {
        "—".to_owned()
    } else {
        parts.join(", ")
    }
}

fn media(root: &Path, rel: &str, seed: u32) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..150_000u32)
        .map(|i| (i.wrapping_mul(31).wrapping_add(seed.wrapping_mul(7919))) as u8)
        .collect();
    std::fs::write(path, data).unwrap();
}

fn words(s: &str) -> BTreeSet<String> {
    s.to_lowercase()
        .split(|c: char| !c.is_alphanumeric())
        .filter(|w| !w.is_empty())
        .map(str::to_owned)
        .collect()
}

/// TMDB's search, roughly: every word of the query is in the title, or
/// every word of the title is in the query.
fn found(query: &str, titles: &[&str]) -> bool {
    let q = words(query);
    !q.is_empty()
        && titles.iter().any(|t| {
            let t = words(t);
            !t.is_empty() && (q.is_subset(&t) || t.is_subset(&q))
        })
}

// ---------------------------------------------------------------- providers

fn ok(body: Value) -> HttpResponse {
    HttpResponse {
        status: 200,
        headers: vec![],
        body: body.to_string(),
    }
}

fn not_found(path: &str) -> HttpResponse {
    HttpResponse {
        status: 404,
        headers: vec![],
        body: json!({ "status_message": format!("no fixture for {path}") }).to_string(),
    }
}

/// TMDB and Shikimori answering from one tree's snapshot.
struct Fake(Arc<Tree>);

impl Tv {
    fn titles(&self) -> Vec<&str> {
        let mut t = vec![self.name.as_str(), self.original.as_str()];
        t.extend(self.aka.iter().map(String::as_str));
        t
    }

    fn hit(&self) -> Value {
        json!({
            "id": self.id, "media_type": "tv", "name": self.name,
            "original_name": self.original, "original_language": "ja",
            "genre_ids": [16], "first_air_date": format!("{}-04-01", self.year),
        })
    }
}

impl Movie {
    fn titles(&self) -> Vec<&str> {
        let mut t = vec![self.title.as_str(), self.original.as_str()];
        t.extend(self.aka.iter().map(String::as_str));
        t
    }

    fn hit(&self) -> Value {
        json!({
            "id": self.id, "media_type": "movie", "title": self.title,
            "original_title": self.original, "original_language": "ja",
            "genre_ids": [16], "release_date": format!("{}-06-01", self.year),
        })
    }
}

impl Fake {
    fn shiki_json(s: &Shiki) -> Value {
        json!({
            "id": s.id, "name": format!("Romaji {}", s.id), "russian": s.russian,
            "kind": s.kind, "status": "released", "episodes": 1,
        })
    }

    fn shikimori(&self, path: &str, search: Option<&str>) -> HttpResponse {
        let tree = &self.0;
        if path == "/animes" {
            let q = search.unwrap_or("").to_lowercase();
            let words: Vec<&str> = q
                .split_whitespace()
                .filter(|w| w.chars().count() > 4)
                .collect();
            let hits: Vec<Value> = tree
                .shikimori
                .iter()
                .filter(|s| {
                    let ru = s.russian.to_lowercase();
                    words.iter().any(|w| ru.contains(w))
                })
                .map(Self::shiki_json)
                .collect();
            return ok(Value::Array(hits));
        }
        if let Some(id) = path
            .strip_prefix("/animes/")
            .and_then(|r| r.strip_suffix("/related"))
            .and_then(|id| id.parse::<u64>().ok())
        {
            let parent = tree
                .shikimori
                .iter()
                .find(|s| s.id == id)
                .and_then(|s| s.parent)
                .and_then(|p| tree.shikimori.iter().find(|s| s.id == p));
            let related: Vec<Value> = parent
                .iter()
                .map(|p| {
                    json!({
                        "relation": "Parent story", "relation_russian": "Материнская история",
                        "anime": Self::shiki_json(p), "manga": null,
                    })
                })
                .collect();
            return ok(Value::Array(related));
        }
        not_found(path)
    }

    fn tmdb(&self, path: &str, query: &str) -> HttpResponse {
        let tmdb = &self.0.tmdb;
        let tv = || tmdb.tv.iter().filter(|t| found(query, &t.titles()));
        let movies = || tmdb.movie.iter().filter(|m| found(query, &m.titles()));
        let page = |results: Vec<Value>| ok(json!({ "page": 1, "results": results }));
        match path {
            "/search/tv" => return page(tv().map(Tv::hit).collect()),
            "/search/movie" => return page(movies().map(Movie::hit).collect()),
            "/search/multi" => {
                return page(tv().map(Tv::hit).chain(movies().map(Movie::hit)).collect());
            }
            _ => {}
        }
        if let Some(imdb) = path.strip_prefix("/find/") {
            let films: Vec<Value> = tmdb
                .movie
                .iter()
                .filter(|m| m.imdb.as_deref() == Some(imdb))
                .map(Movie::hit)
                .collect();
            return ok(json!({ "movie_results": films, "tv_results": [] }));
        }
        let parts: Vec<&str> = path.trim_start_matches('/').split('/').collect();
        let id = |s: &str| s.parse::<u64>().ok();
        match parts.as_slice() {
            ["tv", "episode_group", g] => {
                let group = tmdb.tv.iter().find_map(|t| {
                    let i = g.strip_prefix(&format!("{}g", t.id))?;
                    t.groups.get(i.parse::<usize>().ok()?)
                });
                let Some(group) = group else {
                    return not_found(path);
                };
                let parts: Vec<Value> = group
                    .iter()
                    .enumerate()
                    .map(|(i, range)| {
                        let (from, to) = range.split_once('-').expect("`1x1-1x25`");
                        let (season, first) = from.split_once('x').expect("`1x1`");
                        let last = to.split_once('x').expect("`1x25`").1;
                        let (first, last): (u32, u32) =
                            (first.parse().unwrap(), last.parse().unwrap());
                        let eps: Vec<Value> = (first..=last)
                            .enumerate()
                            .map(|(k, e)| {
                                json!({
                                    "id": e, "order": k, "episode_number": e,
                                    "season_number": season.parse::<u32>().unwrap(),
                                })
                            })
                            .collect();
                        json!({ "id": format!("p{i}"), "name": format!("Season {}", i + 1), "order": i + 1, "episodes": eps })
                    })
                    .collect();
                ok(json!({ "id": g, "name": "Seasons", "type": 6, "groups": parts }))
            }
            ["tv", n, rest @ ..] => {
                let Some(show) = id(n).and_then(|n| tmdb.tv.iter().find(|t| t.id == n)) else {
                    return not_found(path);
                };
                match rest {
                    [] => {
                        let seasons: Vec<Value> = show
                            .seasons
                            .iter()
                            .map(|(s, n)| json!({
                                "season_number": s.parse::<u32>().unwrap(), "episode_count": n,
                                "air_date": show.season_years.get(s).map(|y| format!("{y}-04-01")),
                            }))
                            .collect();
                        let (lang, genre) = if show.live_action {
                            ("en", json!([{ "id": 35, "name": "комедия" }]))
                        } else {
                            ("ja", json!([{ "id": 16, "name": "мультфильм" }]))
                        };
                        ok(json!({
                            "id": show.id, "name": show.name, "original_name": show.original,
                            "original_language": lang, "first_air_date": format!("{}-04-01", show.year),
                            "status": "Ended", "genres": genre,
                            "seasons": seasons,
                        }))
                    }
                    ["translations"] => ok(json!({ "id": show.id, "translations": [] })),
                    ["alternative_titles"] => {
                        let t: Vec<Value> = show
                            .aka
                            .iter()
                            .map(|a| json!({ "iso_3166_1": "US", "title": a }))
                            .collect();
                        ok(json!({ "id": show.id, "results": t }))
                    }
                    ["episode_groups"] => {
                        let list: Vec<Value> = show
                            .groups
                            .iter()
                            .enumerate()
                            .map(|(i, g)| {
                                json!({
                                    "id": format!("{}g{i}", show.id), "name": "Seasons",
                                    "type": 6, "group_count": g.len(), "episode_count": 0,
                                })
                            })
                            .collect();
                        ok(json!({ "id": show.id, "results": list }))
                    }
                    ["season", s] => {
                        let Some(count) = show.seasons.get(*s) else {
                            return not_found(path);
                        };
                        let s: u64 = s.parse().unwrap();
                        let eps: Vec<Value> = (1..=u64::from(*count))
                            .map(|e| {
                                json!({
                                    "id": show.id * 10_000 + s * 1000 + e,
                                    "season_number": s, "episode_number": e,
                                    "name": format!("S{s}E{e}"),
                                })
                            })
                            .collect();
                        ok(json!({ "season_number": s, "episodes": eps }))
                    }
                    _ => not_found(path),
                }
            }
            ["movie", n, rest @ ..] => {
                let Some(m) = id(n).and_then(|n| tmdb.movie.iter().find(|m| m.id == n)) else {
                    return not_found(path);
                };
                match rest {
                    [] => ok(json!({
                        "id": m.id, "title": m.title, "original_title": m.original,
                        "original_language": "ja", "release_date": format!("{}-06-01", m.year),
                        "status": "Released", "runtime": 100, "imdb_id": m.imdb,
                        "genres": [{ "id": 16, "name": "мультфильм" }],
                    })),
                    ["translations"] => ok(json!({ "id": m.id, "translations": [] })),
                    ["alternative_titles"] => {
                        let t: Vec<Value> = m
                            .aka
                            .iter()
                            .map(|a| json!({ "iso_3166_1": "US", "title": a }))
                            .collect();
                        ok(json!({ "id": m.id, "titles": t }))
                    }
                    _ => not_found(path),
                }
            }
            _ => not_found(path),
        }
    }
}

impl HttpTransport for Fake {
    fn get(&self, r: &HttpRequest) -> Result<HttpResponse, TransportError> {
        let get = |k: &str| {
            r.query
                .iter()
                .find(|(key, _)| key == k)
                .map(|(_, v)| v.as_str())
        };
        if r.url().contains("shikimori") {
            return Ok(self.shikimori(&r.path, get("search")));
        }
        Ok(self.tmdb(&r.path, get("query").unwrap_or("")))
    }

    fn post_json(&self, r: &HttpRequest, _body: &str) -> Result<HttpResponse, TransportError> {
        Ok(not_found(&r.path))
    }
}

fn offline(tree: &Tree) -> Vec<OfflineEntry> {
    tree.offline
        .iter()
        .map(|o| {
            serde_json::from_value(json!({
                "anidb": o.anidb, "mal": o.mal,
                "title": o.title.clone().unwrap_or_else(|| format!("Entry {}", o.mal)),
                "type": o.kind, "episodes": o.episodes, "year": o.year,
                "synonyms": o.synonyms,
            }))
            .unwrap()
        })
        .collect()
}

#[allow(clippy::needless_update)]
fn providers(tree: &Arc<Tree>) -> MetadataProviders {
    let transport: Arc<dyn HttpTransport> = Arc::new(Fake(tree.clone()));
    let cache = Arc::new(MemoryCache::default());
    let clock = Arc::new(ManualClock::at_unix(1_800_000_000));
    let mut tmdb_config = TmdbConfig {
        language: "ru-RU".to_owned(),
        ..Default::default()
    };
    tmdb_config.retry.max_retries = 0;
    let mut shiki_config = ShikimoriConfig::default();
    shiki_config.retry.max_retries = 0;
    // As on a device: the downloaded list alone. The run joins it with
    // anime-offline-database itself (BUG-414).
    let mut index = MappingIndex::new();
    if let Some(xml) = &tree.anime_lists {
        let xml = format!("<anime-list>{xml}</anime-list>");
        index.add_anime_lists(anime_lists::parse(&xml).unwrap());
    }
    MetadataProviders {
        tmdb: Some(Arc::new(TmdbClient::new(
            tmdb_config,
            Keys::none().with_user_key(Some("test-key")),
            transport.clone(),
            cache.clone(),
            clock.clone(),
        ))),
        anilist: None,
        shikimori: (!tree.shikimori.is_empty())
            .then(|| Arc::new(ShikimoriClient::new(shiki_config, transport, cache, clock))),
        anime_mappings: Some(Arc::new(index)),
        anime_titles: (!tree.offline.is_empty()).then(|| Arc::new(AnimeTitles::new(offline(tree)))),
        extra: Default::default(),
        // Fields added later (e.g. META-020's `ai`) stay at their defaults.
        ..Default::default()
    }
}

// ---------------------------------------------------------------- the run

/// What one work ended up with.
#[derive(Default, Debug)]
struct Got {
    /// Season → episodes.
    seasons: BTreeMap<i64, BTreeSet<i64>>,
    /// Files per season (versions count twice).
    season_files: BTreeMap<i64, BTreeSet<String>>,
    files: BTreeSet<String>,
    states: BTreeSet<String>,
    /// Files that wait for the user.
    review: BTreeSet<String>,
    /// A show's files matched without an episode.
    loose: BTreeSet<String>,
}

fn run(tree: &Arc<Tree>) -> BTreeMap<String, Got> {
    run_after(tree, None)
}

/// [`run`]; with `old`, the library is then put into the state an older
/// version left it in and the metadata run takes its decisions again.
fn run_after(tree: &Arc<Tree>, old: Option<&str>) -> BTreeMap<String, Got> {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("media");
    std::fs::create_dir_all(&root).unwrap();
    for (i, f) in tree.files.iter().flat_map(|p| expand(p)).enumerate() {
        media(&root, &f, i as u32);
    }
    let cat = Catalog::open(dir.path().join("library.db")).unwrap();
    cat.add_source(None, "local", "Медиатека", root.to_str().unwrap(), None)
        .unwrap();
    let providers = providers(tree);
    let pass = || {
        cat.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
        if tree.anime {
            Connection::open(cat.path())
                .unwrap()
                .execute("UPDATE works SET kind = 'anime' WHERE kind = 'show'", [])
                .unwrap();
        }
        cat.fetch_metadata(
            &providers,
            &MetadataOptions::default(),
            &CancelToken::new(),
            &mut |_, _| {},
        )
        .unwrap();
    };
    pass();
    if !tree.moves.is_empty() {
        for m in &tree.moves {
            let (from, to) = (expand(&m.from), expand(&m.to));
            assert_eq!(from.len(), to.len(), "a move pairs ranges of one length");
            for (f, t) in from.iter().zip(&to) {
                let t = root.join(t);
                std::fs::create_dir_all(t.parent().unwrap()).unwrap();
                std::fs::rename(root.join(f), t).unwrap();
            }
        }
        pass();
    }
    if let Some(sql) = old {
        Connection::open(cat.path())
            .unwrap()
            .execute_batch(sql)
            .unwrap();
        pass();
    }

    let conn = Connection::open(cat.path()).unwrap();
    let mut st = conn
        .prepare(
            "SELECT f.path, w.kind, w.title,
                    (SELECT x.ext_kind || ':' || x.ext_id FROM external_ids x
                     WHERE x.work_id = w.id AND x.provider = 'tmdb' LIMIT 1),
                    e.season_number, e.episode_number, m.state
             FROM files f
             LEFT JOIN matches m ON m.file_id = f.id AND m.state <> 'rejected'
             LEFT JOIN works w ON w.id = m.work_id
             LEFT JOIN match_episodes me ON me.match_id = m.id
             LEFT JOIN episodes e ON e.id = me.episode_id
             ORDER BY f.path",
        )
        .unwrap();
    type Row = (
        String,
        Option<String>,
        Option<String>,
        Option<String>,
        Option<i64>,
        Option<i64>,
        Option<String>,
    );
    let rows: Vec<Row> = st
        .query_map([], |r| {
            Ok((
                r.get(0)?,
                r.get(1)?,
                r.get(2)?,
                r.get(3)?,
                r.get(4)?,
                r.get(5)?,
                r.get(6)?,
            ))
        })
        .unwrap()
        .collect::<Result<_, _>>()
        .unwrap();
    let root = root.to_string_lossy().into_owned();
    let mut out: BTreeMap<String, Got> = BTreeMap::new();
    for (path, kind, title, tmdb, season, episode, state) in rows {
        let rel = path
            .strip_prefix(&root)
            .unwrap_or(&path)
            .trim_start_matches(['/', '\\'])
            .to_owned();
        let key = match (&state, tmdb, title) {
            (None, _, _) => "unmatched".to_owned(),
            (_, Some(t), _) => t,
            (_, None, Some(t)) => format!("local:{t}"),
            (_, None, None) => "unmatched".to_owned(),
        };
        let got = out.entry(key).or_default();
        got.files.insert(rel.clone());
        if let Some(s) = state {
            if s == "auto_review" {
                got.review.insert(rel.clone());
            }
            got.states.insert(s);
        }
        match (season, episode) {
            (Some(s), Some(e)) => {
                got.seasons.entry(s).or_default().insert(e);
                got.season_files.entry(s).or_default().insert(rel);
            }
            _ if kind.as_deref() != Some("movie") && kind.is_some() => {
                got.loose.insert(rel);
            }
            _ => {}
        }
    }
    out
}

/// The difference between the expected layout and what the run gave; empty
/// when they agree.
fn diff(tree: &Tree, got: &BTreeMap<String, Got>) -> Vec<String> {
    let mut out = Vec::new();
    let empty = Got::default();
    for want in &tree.expect {
        let g = got.get(&want.work).unwrap_or(&empty);
        let w = &want.work;
        if g.files.is_empty() {
            out.push(format!("{w}: ожидалось, получилось — нет ни одного файла"));
            continue;
        }
        let want_seasons: BTreeMap<i64, BTreeSet<i64>> = want
            .seasons
            .iter()
            .map(|(s, e)| (s.parse().expect("a season is a number"), parse_ranges(e)))
            .collect();
        let all: BTreeSet<i64> = want_seasons
            .keys()
            .chain(g.seasons.keys())
            .copied()
            .collect();
        for s in all {
            let we = want_seasons.get(&s).cloned().unwrap_or_default();
            let ge = g.seasons.get(&s).cloned().unwrap_or_default();
            let gf = g.season_files.get(&s).map_or(0, BTreeSet::len);
            if we != ge || (we.len() != gf && want.files.is_none()) {
                let missing: BTreeSet<i64> = we.difference(&ge).copied().collect();
                let extra: BTreeSet<i64> = ge.difference(&we).copied().collect();
                let mut line = format!(
                    "{w} сезон {s}: ожидалось {} ({} сер.), получилось {} ({} сер., {gf} файл.)",
                    ranges(&we),
                    we.len(),
                    ranges(&ge),
                    ge.len()
                );
                if !missing.is_empty() {
                    let _ = write!(line, "; нет серий {}", ranges(&missing));
                }
                if !extra.is_empty() {
                    let _ = write!(line, "; лишние серии {}", ranges(&extra));
                }
                if gf > ge.len() {
                    let _ = write!(line, "; версий сверх серий: {}", gf - ge.len());
                }
                out.push(line);
            }
        }
        let want_files = want
            .files
            .unwrap_or_else(|| want_seasons.values().map(BTreeSet::len).sum());
        if g.files.len() != want_files {
            out.push(format!(
                "{w}: ожидалось файлов {want_files}, получилось {}",
                g.files.len()
            ));
        }
        if !want_seasons.is_empty() && !g.loose.is_empty() {
            out.push(format!(
                "{w}: файлы без серии ({}): {}",
                g.loose.len(),
                g.loose
                    .iter()
                    .take(3)
                    .cloned()
                    .collect::<Vec<_>>()
                    .join(" | ")
            ));
        }
        if let Some(n) = want.review.filter(|&n| n != g.review.len()) {
            out.push(format!(
                "{w}: ожидалось на проверке {n} файл., получилось {}",
                g.review.len()
            ));
        }
        if let Some(state) = &want.state {
            let bad: Vec<&String> = g.states.iter().filter(|s| *s != state).collect();
            if !bad.is_empty() {
                out.push(format!("{w}: ожидалось состояние {state}, есть {bad:?}"));
            }
        }
    }
    for (key, g) in got {
        if tree.expect.iter().any(|w| &w.work == key) {
            continue;
        }
        let seasons: Vec<String> = g
            .seasons
            .iter()
            .map(|(s, e)| format!("сезон {s}: {}", ranges(e)))
            .collect();
        out.push(format!(
            "{key}: не ожидалось, получилось {} файл. [{}] {}; например: {}",
            g.files.len(),
            seasons.join("; "),
            g.states.iter().cloned().collect::<Vec<_>>().join("/"),
            g.files
                .iter()
                .take(2)
                .cloned()
                .collect::<Vec<_>>()
                .join(" | ")
        ));
    }
    out
}

enum Outcome {
    Pass,
    Fail(Vec<String>),
    Known(String, Vec<String>),
    FixedNow(String),
}

fn trees() -> Vec<(String, Arc<Tree>)> {
    let dir = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/real_trees");
    let only = std::env::var("REAL_TREE").ok();
    let mut out: Vec<(String, Arc<Tree>)> = std::fs::read_dir(&dir)
        .unwrap()
        .map(|e| e.unwrap().path())
        .filter(|p| p.extension().is_some_and(|e| e == "toml"))
        .map(|p| {
            let name = p.file_name().unwrap().to_string_lossy().into_owned();
            let text = std::fs::read_to_string(&p).unwrap();
            let tree: Tree = toml::from_str(&text).unwrap_or_else(|e| panic!("{name}: {e}"));
            (name, Arc::new(tree))
        })
        .filter(|(name, _)| only.as_deref().is_none_or(|o| name.contains(o)))
        .collect();
    out.sort_by(|a, b| a.0.cmp(&b.0));
    out
}

#[test]
fn file_patterns_expand_and_ranges_round_trip() {
    assert_eq!(
        expand("a - S01E{08..10}.mkv"),
        ["a - S01E08.mkv", "a - S01E09.mkv", "a - S01E10.mkv"]
    );
    assert_eq!(expand("s1e{9..10}"), ["s1e9", "s1e10"]);
    assert_eq!(expand("plain.mkv"), ["plain.mkv"]);
    let set = parse_ranges("1-3, 5, 7-8");
    assert_eq!(ranges(&set), "1-3, 5, 7-8");
    assert!(found("Некий научный Рейлган 2", &["Некий Научный Рейлган"]));
    assert!(!found("Индекс Волшебства", &["Некий Магический Индекс"]));
}

/// BUG-414: a library sorted by an older version, the sequel lying over
/// season 1, is sorted again by itself.
#[test]
fn an_old_library_gets_its_sequel_back() {
    let name = "sequel_subtitle_as_scanned.toml";
    // `REAL_TREE` may ask for others.
    let Some((_, tree)) = trees().into_iter().find(|(n, _)| n == name) else {
        return;
    };
    let got = run_after(
        &tree,
        Some(
            "UPDATE match_episodes SET episode_id = (
                 SELECT one.id FROM episodes two JOIN episodes one
                   ON one.work_id = two.work_id AND one.season_number = 1
                      AND one.episode_number = two.episode_number
                 WHERE two.id = match_episodes.episode_id)
             WHERE episode_id IN (SELECT id FROM episodes WHERE season_number = 2);
             DELETE FROM episodes WHERE season_number = 2;
             UPDATE works SET kind = 'anime';
             UPDATE matches SET model_version = 'scorer_v9';",
        ),
    );
    let d = diff(&tree, &got);
    assert!(d.is_empty(), "{}", d.join("\n"));
}

/// BUG-414: versions of an episode are about as long. Files of two folders
/// with different names that are not are a question, both of them.
#[test]
fn files_of_other_lengths_are_not_versions() {
    let name = "two_languages_are_versions.toml";
    let Some((_, tree)) = trees().into_iter().find(|(n, _)| n == name) else {
        return;
    };
    let review = |latin: i64| {
        let sql = format!(
            "UPDATE files SET duration_ms = 1440000;
             UPDATE files SET duration_ms = {latin}
             WHERE path LIKE '%Attack on Titan - S01E02.mkv';
             UPDATE matches SET model_version = 'scorer_v9';"
        );
        let got = run_after(&tree, Some(&sql));
        got["tv:1429"].review.iter().cloned().collect::<Vec<_>>()
    };
    // A cut without the credits is a version.
    assert!(review(1_340_000).is_empty());
    let asked = review(720_000);
    assert_eq!(asked.len(), 2, "{asked:?}");
    assert!(asked.iter().all(|f| f.ends_with("S01E02.mkv")), "{asked:?}");
}

/// BUG-414: a file of two episodes is as long as both; beside the same
/// episodes in single files it is a version, anime or not.
#[test]
fn a_file_of_two_episodes_is_a_version() {
    let name = "joined_episodes_are_versions.toml";
    let Some((_, tree)) = trees().into_iter().find(|(n, _)| n == name) else {
        return;
    };
    let got = run_after(
        &tree,
        Some(
            "UPDATE files SET duration_ms = CASE WHEN path LIKE '%E11-E12.mkv'
                                                 THEN 2880000 ELSE 1440000 END;
             UPDATE matches SET model_version = 'scorer_v9';",
        ),
    );
    let d = diff(&tree, &got);
    assert!(d.is_empty(), "{}", d.join("\n"));
}

#[test]
fn real_trees() {
    let trees = trees();
    assert!(
        !trees.is_empty(),
        "no trees in tests/real_trees (REAL_TREE filter?)"
    );
    let outcomes: Vec<(String, String, Outcome)> = std::thread::scope(|s| {
        let handles: Vec<_> = trees
            .iter()
            .map(|(name, tree)| {
                s.spawn(move || {
                    let got = run(tree);
                    let d = diff(tree, &got);
                    let outcome = match (&tree.known_failure, d.is_empty()) {
                        (None, true) => Outcome::Pass,
                        (None, false) => Outcome::Fail(d),
                        (Some(why), false) => Outcome::Known(why.clone(), d),
                        (Some(why), true) => Outcome::FixedNow(why.clone()),
                    };
                    (
                        name.clone(),
                        format!("{} ({})", tree.title, tree.source),
                        outcome,
                    )
                })
            })
            .collect();
        handles.into_iter().map(|h| h.join().unwrap()).collect()
    });

    let mut report = String::new();
    let mut failed = 0;
    for (name, title, outcome) in &outcomes {
        let _ = match outcome {
            Outcome::Pass => writeln!(report, "ok      {name} — {title}"),
            Outcome::Known(why, d) => writeln!(
                report,
                "known   {name} — {title}\n        known_failure: {why}\n        {}",
                d.join("\n        ")
            ),
            Outcome::Fail(d) => {
                failed += 1;
                writeln!(
                    report,
                    "FAIL    {name} — {title}\n        {}",
                    d.join("\n        ")
                )
            }
            Outcome::FixedNow(why) => {
                failed += 1;
                writeln!(
                    report,
                    "FIXED   {name} — {title}\n        дерево проходит: снимите known_failure ({why})"
                )
            }
        };
    }
    println!("{report}");
    assert!(
        failed == 0,
        "{failed} of {} trees failed:\n{report}",
        outcomes.len()
    );
}
