// SPDX-License-Identifier: MPL-2.0
//! SRV-032: a library of 5000 files reaches the second device of the
//! household: how long it takes, what comes over the network, and that no
//! provider is asked. The network is a proxy that counts the questions to
//! the server and answers each a little later, as Wi-Fi does.

use std::io::{Read as _, Write as _};
use std::net::{Shutdown, SocketAddr, TcpListener, TcpStream};
use std::path::Path;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use pa_catalog::pa_metadata::cache::{MemoryCache, ProviderCache, SqliteCache};
use pa_catalog::pa_metadata::clock::ManualClock;
use pa_catalog::pa_metadata::http::{HttpRequest, HttpResponse, HttpTransport, TransportError};
use pa_catalog::pa_metadata::key::Keys;
use pa_catalog::pa_metadata::tmdb::{TmdbClient, TmdbConfig};
use pa_catalog::{Catalog, MetadataOptions, MetadataProviders};
use pa_scanner::CancelToken;
use pa_server::{Config, Server};
use tokio::sync::oneshot;

const FILMS: usize = 2_500;
const SHOWS: usize = 100;
const EPISODES: usize = 25;
/// Way there and back in a home network.
const WIFI: Duration = Duration::from_millis(5);

const SYLLABLES: [&str; 16] = [
    "ba", "ce", "di", "fo", "gu", "ha", "je", "ki", "lo", "mu", "na", "pe", "ri", "so", "tu", "va",
];

/// A title of its own for every number, and the number again.
fn title(n: usize) -> String {
    let word: String = [n >> 12, n >> 8, n >> 4, n]
        .iter()
        .map(|d| SYLLABLES[d & 15])
        .collect();
    word[..1].to_uppercase() + &word[1..]
}

fn number(title: &str) -> Option<usize> {
    let title = title.to_lowercase();
    if title.len() != 8 || !title.is_ascii() {
        return None;
    }
    (0..4).try_fold(0, |n, i| {
        let at = SYLLABLES
            .iter()
            .position(|s| *s == &title[i * 2..i * 2 + 2])?;
        Some(n << 4 | at)
    })
}

/// Answers like TMDB for the library above and writes down the questions.
#[derive(Default)]
struct Tmdb {
    asked: Mutex<Vec<String>>,
    silent: bool,
}

struct Asked(Arc<Tmdb>);

impl HttpTransport for Asked {
    fn get(&self, r: &HttpRequest) -> Result<HttpResponse, TransportError> {
        let question = format!("{} {:?}", r.path, r.query);
        self.0.asked.lock().unwrap().push(question);
        if self.0.silent {
            return Err(TransportError("not to be asked".into()));
        }
        let answer = |body: String| {
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body,
            })
        };
        let parts: Vec<&str> = r.path.trim_matches('/').split('/').collect();
        let id = parts.get(1).and_then(|p| p.parse::<usize>().ok());
        match (parts.as_slice(), id) {
            (["search", kind], _) => {
                let known = r
                    .query
                    .iter()
                    .find_map(|(k, v)| (k == "query").then(|| number(v)).flatten());
                let results = known.map_or(String::new(), |n| {
                    let t = title(n);
                    if *kind == "movie" {
                        format!(
                            r#"{{"id":{},"title":"{t}","original_title":"{t}","release_date":"2001-02-03","popularity":9}}"#,
                            n + 1
                        )
                    } else {
                        format!(
                            r#"{{"id":{},"name":"{t}","original_name":"{t}","first_air_date":"2001-02-03","popularity":9}}"#,
                            n + 1
                        )
                    }
                });
                answer(format!(
                    r#"{{"page":1,"results":[{results}],"total_pages":1,"total_results":1}}"#
                ))
            }
            (["movie", _], Some(id)) => {
                let t = title(id - 1);
                answer(format!(
                    r#"{{"id":{id},"title":"{t}","original_title":"{t}","original_language":"en",
                    "overview":"About {t}.","release_date":"2001-02-03","status":"Released",
                    "runtime":100,"poster_path":"/{id}.jpg","genres":[{{"id":18,"name":"драма"}}]}}"#
                ))
            }
            (["tv", _], Some(id)) => {
                let t = title(id - 1);
                answer(format!(
                    r#"{{"id":{id},"name":"{t}","original_name":"{t}","original_language":"en",
                    "overview":"About {t}.","first_air_date":"2001-02-03","status":"Ended",
                    "poster_path":"/{id}.jpg","number_of_seasons":1,"number_of_episodes":{EPISODES},
                    "seasons":[{{"id":{id},"season_number":1,"episode_count":{EPISODES},"name":"1"}}],
                    "genres":[{{"id":18,"name":"драма"}}]}}"#
                ))
            }
            (["tv", _, "season", "1"], Some(id)) => {
                let episodes: Vec<String> = (1..=EPISODES)
                    .map(|e| {
                        format!(
                            r#"{{"id":{},"name":"Part {e}","overview":"What happens in {e}.",
                            "season_number":1,"episode_number":{e},"air_date":"2001-02-03"}}"#,
                            id * 100 + e
                        )
                    })
                    .collect();
                answer(format!(
                    r#"{{"id":{id},"season_number":1,"name":"1","episodes":[{}]}}"#,
                    episodes.join(",")
                ))
            }
            (["movie" | "tv", _, _], Some(id)) => answer(format!(
                r#"{{"id":{id},"results":[],"translations":[],"titles":[],"cast":[],"crew":[]}}"#
            )),
            _ => Ok(HttpResponse {
                status: 404,
                headers: vec![],
                body: r#"{"status_message":"no such thing"}"#.into(),
            }),
        }
    }
}

fn providers(fake: &Arc<Tmdb>, cache: Arc<dyn ProviderCache>, now: u64) -> MetadataProviders {
    let mut config = TmdbConfig::default();
    config.retry.max_retries = 0;
    MetadataProviders {
        tmdb: Some(Arc::new(TmdbClient::new(
            config,
            Keys::none().with_user_key(Some("test-key")),
            Arc::new(Asked(Arc::clone(fake))),
            cache,
            Arc::new(ManualClock::at_unix(now)),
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

/// What went to the server.
#[derive(Default)]
struct Line {
    questions: AtomicU64,
    answers: AtomicU64,
    bytes: AtomicU64,
}

/// Passes connections on to `to`; every question waits for `WIFI`.
fn wifi(to: SocketAddr) -> (SocketAddr, Arc<Line>) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let addr = listener.local_addr().unwrap();
    let line = Arc::new(Line::default());
    let count = Arc::clone(&line);
    std::thread::spawn(move || {
        for app in listener.incoming().flatten() {
            let Ok(server) = TcpStream::connect(to) else {
                continue;
            };
            let pass = |mut from: TcpStream, mut to: TcpStream, up: bool, count: Arc<Line>| {
                std::thread::spawn(move || {
                    let mut buf = vec![0; 64 * 1024];
                    while let Ok(n) = from.read(&mut buf) {
                        if n == 0 {
                            break;
                        }
                        if up {
                            let head = &buf[..n.min(64)];
                            if head.starts_with(b"GET ") || head.starts_with(b"POST ") {
                                count.questions.fetch_add(1, Ordering::SeqCst);
                                std::thread::sleep(WIFI);
                            }
                            if head.windows(16).any(|w| w == b"metadata/answers") {
                                count.answers.fetch_add(1, Ordering::SeqCst);
                            }
                        } else {
                            count.bytes.fetch_add(n as u64, Ordering::SeqCst);
                        }
                        if to.write_all(&buf[..n]).is_err() {
                            break;
                        }
                    }
                    let _ = to.shutdown(Shutdown::Write);
                })
            };
            let (a, s) = (app.try_clone().unwrap(), server.try_clone().unwrap());
            pass(a, s, true, Arc::clone(&count));
            pass(server, app, false, Arc::clone(&count));
        }
    });
    (addr, line)
}

fn put(root: &Path, rel: &str, n: usize) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(path, format!("{n:>2000}")).unwrap();
}

async fn blocking<T: Send + 'static>(f: impl FnOnce() -> T + Send + 'static) -> T {
    tokio::task::spawn_blocking(f).await.unwrap()
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn five_thousand_files_reach_a_new_device() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    let data = tmp.path().join("data");
    std::fs::create_dir_all(&data).unwrap();
    for n in 0..FILMS {
        let t = title(n);
        put(&root, &format!("Films/{t} (2001)/{t}.2001.mkv"), n);
    }
    for s in FILMS..FILMS + SHOWS {
        let t = title(s);
        for e in 1..=EPISODES {
            let rel = format!("Shows/{t}/Season 01/{t}.S01E{e:02}.mkv");
            put(&root, &rel, s * 100 + e);
        }
    }
    let mut config = Config {
        listen: "127.0.0.1:0".parse().unwrap(),
        ..Config::default()
    };
    config.metadata.enabled = false;
    config.tls.enabled = false;
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_secs();
    let look = |cat: &Catalog, p: &MetadataProviders| {
        cat.fetch_metadata(
            p,
            &MetadataOptions::default(),
            &CancelToken::new(),
            &mut |_, _| {},
        )
        .unwrap()
    };

    let server = Server::bind(&config, &data).await.unwrap();
    let catalog = server.media().catalog().clone();
    let (at_server, late) = (catalog.clone(), root.clone());
    let (films, kept) = (root.clone(), data.join("cache/metadata"));
    let begun = Instant::now();
    let asked = blocking(move || {
        catalog
            .add_source(None, "local", "All", films.to_str().unwrap(), None)
            .unwrap();
        catalog
            .scan(None, &CancelToken::new(), &mut |_| {})
            .unwrap();
        std::fs::create_dir_all(&kept).unwrap();
        let cache = SqliteCache::open(&kept.join("provider-cache.sqlite")).unwrap();
        let fake = Arc::new(Tmdb::default());
        let report = look(&catalog, &providers(&fake, Arc::new(cache), now));
        assert_eq!(report.matched, FILMS + SHOWS, "{report:?}");
        fake.asked.lock().unwrap().len()
    })
    .await;
    println!(
        "server: {:?}, {asked} questions to the provider",
        begun.elapsed()
    );
    let addr = server.local_addr().unwrap();
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));

    let db = tmp.path().join("app/library.db");
    blocking(move || {
        let setup = r#"{"name":"Admin","password":"correct horse battery"}"#;
        let http = post(addr, "/api/v1/auth/setup", setup);
        assert!(http.contains(" 200 ") || http.contains(" 201 "), "{http}");
        std::fs::create_dir_all(db.parent().unwrap()).unwrap();
        let app = Catalog::open(&db).unwrap();
        let secrets = Arc::new(pa_secrets::MemoryStore::new());
        let manager = Arc::new(pa_sources::SourceManager::open(&db, secrets).unwrap());
        app.set_connector(Arc::new(pa_catalog::SourcesConnector::new(Arc::clone(
            &manager,
        ))));
        let (near, line) = wifi(addr);
        let password = pa_secrets::SecretString::new("correct horse battery");
        let account =
            pa_sources::kinolune_sign_in(&format!("http://{near}"), None, "Admin", &password)
                .unwrap();
        manager.create_kinolune(account, Some("Home")).unwrap();
        // How many questions went to the server.
        let part = |name: &str, begun: Instant| {
            let questions = line.questions.swap(0, Ordering::SeqCst);
            println!(
                "{name}: {:?}, {questions} questions, {} of them for answers, {} KiB",
                begun.elapsed(),
                line.answers.swap(0, Ordering::SeqCst),
                line.bytes.swap(0, Ordering::SeqCst) / 1024,
            );
            questions
        };
        // A film comes to the server while the list is on its way.
        let on_the_way = Arc::clone(&line);
        let film = std::thread::spawn(move || {
            while on_the_way.questions.load(Ordering::SeqCst) < 3 {
                std::thread::sleep(Duration::from_millis(1));
            }
            let t = title(FILMS + SHOWS);
            put(&late, &format!("Films/{t} (2001)/{t}.2001.mkv"), 1);
            at_server
                .scan(None, &CancelToken::new(), &mut |_| {})
                .unwrap();
        });
        let begun = Instant::now();
        app.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
        let questions = part("files", begun);
        assert!(questions < 40, "{questions}");

        let fake = Arc::new(Tmdb {
            silent: true,
            ..Tmdb::default()
        });
        let own = Arc::new(MemoryCache::default());
        let begun = Instant::now();
        let report = look(&app, &providers(&fake, app.shared_answers(own), now));
        let questions = part("titles", begun);
        // Of the late film, if it made it into the first list, the server
        // has not learned anything itself.
        let late = title(FILMS + SHOWS);
        let mut asked = fake.asked.lock().unwrap().clone();
        asked.retain(|q| !q.contains(&late));
        assert_eq!(asked, Vec::<String>::new());
        assert_eq!(report.matched, FILMS + SHOWS, "{report:?}");
        assert!(app.movies().unwrap().len() >= FILMS);
        assert_eq!(app.shows().unwrap().len(), SHOWS);

        // One for a title, and a few more for its seasons.
        let titles = (FILMS + SHOWS) as u64;
        assert!(questions < titles * 5 / 4, "{questions}");

        // Now the film is there too, and only its page came again.
        film.join().unwrap();
        let begun = Instant::now();
        app.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
        let questions = part("again", begun);
        assert!(questions < 40, "{questions}");
        assert_eq!(app.movies().unwrap().len(), FILMS + 1);
    })
    .await;
    let _ = stop.send(());
    task.await.unwrap().unwrap();
}

/// One plain request; the whole answer.
fn post(addr: SocketAddr, path: &str, body: &str) -> String {
    let mut s = TcpStream::connect(addr).unwrap();
    write!(
        s,
        "POST {path} HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
        body.len()
    )
    .unwrap();
    let mut out = String::new();
    s.read_to_string(&mut out).unwrap();
    out
}
