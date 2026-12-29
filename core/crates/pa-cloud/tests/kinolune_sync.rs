// SPDX-License-Identifier: MPL-2.0
//! SUB-012: the cloud sync storage client against a small fake of the
//! backend's sync API (same semantics as kinolune-cloud `sync_api`): every
//! request carries the token and a proof over the exact path and body;
//! writes at offset 0 truncate, later offsets append; directories are
//! implicit.

use std::collections::BTreeMap;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpListener;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};

use pa_cloud::kinolune::{
    KinoluneSyncFs, ProxyHttp, RelayRefusal, RelaySession, RelayTraffic, SyncAuth, SyncCache,
    proxy_query,
};
use pa_vfs::{Vfs, VfsError, VfsPath};

#[derive(Debug)]
struct Auth;

impl SyncAuth for Auth {
    fn token(&self) -> Result<String, VfsError> {
        Ok("tok".into())
    }
    fn proof(&self, method: &str, pq: &str, body: &[u8], token: &str) -> Result<String, VfsError> {
        Ok(format!("{method} {pq} {} {token}", body.len()))
    }
}

fn decode(s: &str) -> String {
    let mut out = Vec::new();
    let b = s.as_bytes();
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'%' {
            out.push(u8::from_str_radix(&s[i + 1..i + 3], 16).unwrap());
            i += 3;
        } else {
            out.push(b[i]);
            i += 1;
        }
    }
    String::from_utf8(out).unwrap()
}

type Files = Arc<Mutex<BTreeMap<String, Vec<u8>>>>;
type Log = Arc<Mutex<Vec<String>>>;

/// Serves the sync API from memory; returns the base URL, the files and the
/// requests (`METHOD /path`).
fn fake() -> (String, Files, Log) {
    let files = Arc::new(Mutex::new(BTreeMap::<String, Vec<u8>>::new()));
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let base = format!("http://{}", l.local_addr().unwrap());
    let fs = Arc::clone(&files);
    let log = Log::default();
    let seen = Arc::clone(&log);
    std::thread::spawn(move || {
        for s in l.incoming() {
            let mut s = s.unwrap();
            let mut r = BufReader::new(s.try_clone().unwrap());
            let mut line = String::new();
            r.read_line(&mut line).unwrap();
            let mut parts = line.split_whitespace();
            let (method, target) = (
                parts.next().unwrap().to_owned(),
                parts.next().unwrap().to_owned(),
            );
            let (mut len, mut auth, mut proof) = (0usize, String::new(), String::new());
            loop {
                let mut h = String::new();
                r.read_line(&mut h).unwrap();
                let h = h.trim_end();
                if h.is_empty() {
                    break;
                }
                let (k, v) = h.split_once(':').unwrap();
                match k.to_ascii_lowercase().as_str() {
                    "content-length" => len = v.trim().parse().unwrap(),
                    "authorization" => auth = v.trim().to_owned(),
                    "kinolune-proof" => proof = v.trim().to_owned(),
                    _ => {}
                }
            }
            let mut body = vec![0; len];
            r.read_exact(&mut body).unwrap();
            let (path, query) = target.split_once('?').unwrap_or((&target, ""));
            seen.lock().unwrap().push(format!("{method} {path}"));
            let q: BTreeMap<String, String> = query
                .split('&')
                .filter_map(|kv| kv.split_once('='))
                .map(|(k, v)| (k.to_owned(), decode(v)))
                .collect();
            let (status, out): (u16, Vec<u8>) = if auth != "Bearer tok"
                || proof != format!("{method} {target} {} tok", body.len())
            {
                (401, b"{\"error\":\"proof\"}".to_vec())
            } else {
                let mut f = fs.lock().unwrap();
                let p = q.get("path").cloned().unwrap_or_default();
                match (method.as_str(), path) {
                    ("GET", "/v1/sync/files") => {
                        let dir = format!("{}/", q["dir"].trim_end_matches('/'));
                        let list: Vec<String> = f
                            .iter()
                            .filter(|(k, _)| k.starts_with(&dir) && !k[dir.len()..].contains('/'))
                            .map(|(k, v)| {
                                format!(
                                    "{{\"path\":\"{k}\",\"size\":{},\"updated_ms\":{}}}",
                                    v.len(),
                                    // Changes with the content, as a time does.
                                    v.iter().map(|b| u64::from(*b)).sum::<u64>()
                                )
                            })
                            .collect();
                        (
                            200,
                            format!("{{\"files\":[{}]}}", list.join(",")).into_bytes(),
                        )
                    }
                    ("GET", "/v1/sync/stat") => match f.get(&p) {
                        Some(v) => (
                            200,
                            format!("{{\"path\":\"{p}\",\"size\":{},\"updated_ms\":1}}", v.len())
                                .into_bytes(),
                        ),
                        None => (404, b"{\"error\":\"not_found\"}".to_vec()),
                    },
                    ("GET", "/v1/sync/file") => {
                        let v = f.get(&p).cloned().unwrap_or_default();
                        let a: usize = q["start"].parse().unwrap();
                        let n: usize = q["len"].parse().unwrap();
                        (200, v[a.min(v.len())..(a + n).min(v.len())].to_vec())
                    }
                    ("PUT", "/v1/sync/file") => {
                        let off: usize = q["offset"].parse().unwrap();
                        let e = f.entry(p).or_default();
                        if off == 0 {
                            e.clear();
                        }
                        if off > e.len() {
                            (416, b"{}".to_vec())
                        } else {
                            e.truncate(off);
                            e.extend_from_slice(&body);
                            (200, format!("{{\"size\":{}}}", e.len()).into_bytes())
                        }
                    }
                    ("DELETE", "/v1/sync/file") => {
                        (if f.remove(&p).is_some() { 204 } else { 404 }, Vec::new())
                    }
                    ("POST", "/v1/sync/dir") => (204, Vec::new()),
                    _ => (404, Vec::new()),
                }
            };
            let head = format!(
                "HTTP/1.1 {status} X\r\ncontent-length: {}\r\nconnection: close\r\n\r\n",
                out.len()
            );
            s.write_all(head.as_bytes()).unwrap();
            s.write_all(&out).unwrap();
        }
    });
    (base, files, log)
}

#[test]
fn the_folder_operations_work_over_the_sync_api() {
    let (base, files, _) = fake();
    let fs = KinoluneSyncFs::new(base, Arc::new(Auth));
    let w = fs.as_write().unwrap();
    let other = VfsPath::parse("/other").unwrap();
    assert!(fs.stat(&other).is_err());
    w.create_dir(&other).unwrap();
    assert!(fs.stat(&other).unwrap().is_dir());
    // The journals' folder needs no making.
    let state = VfsPath::parse("/.kinolune/state").unwrap();
    assert!(fs.stat(&state).unwrap().is_dir());
    let j = state.join("k1.jsonl").unwrap();
    let big = vec![b'x'; 300 * 1024];
    assert_eq!(
        w.write_file(&j, 0, &mut &big[..], big.len() as u64)
            .unwrap(),
        big.len() as u64
    );
    assert_eq!(fs.stat(&j).unwrap().size, big.len() as u64);
    // Append, then read back across the boundary.
    w.write_file(&j, big.len() as u64, &mut &b"END\n"[..], 4)
        .unwrap();
    let src = fs.open(&j).unwrap();
    let mut tail = [0u8; 6];
    src.read_exact_at(src.size() - 6, &mut tail).unwrap();
    assert_eq!(&tail, b"xxEND\n");
    // Offset 0 truncates.
    w.write_file(&j, 0, &mut &b"hi\n"[..], 3).unwrap();
    assert_eq!(files.lock().unwrap()[".kinolune/state/k1.jsonl"], b"hi\n");
    let listed = fs.list(&state).unwrap();
    assert_eq!(listed.len(), 1);
    assert_eq!(listed[0].name, "k1.jsonl");
    w.remove_file(&j).unwrap();
    assert!(fs.stat(&j).is_err());
}

/// SYNC-022: what earlier rounds read is not read again, and what another
/// device changed is.
#[test]
fn rounds_after_the_first_ask_only_for_what_changed() {
    let (base, files, log) = fake();
    let cache = SyncCache::default();
    let round = || KinoluneSyncFs::with_cache(base.clone(), Arc::new(Auth), cache.clone());
    let path = |name: &str| VfsPath::parse(&format!("/.kinolune/state/{name}")).unwrap();
    let (mine, theirs) = (path("me.jsonl"), path("tv.jsonl"));
    let state = path("x").parent().unwrap();
    let read = |fs: &KinoluneSyncFs, p: &VfsPath| {
        let f = fs.open(p).unwrap();
        let mut all = vec![0; usize::try_from(f.size()).unwrap()];
        f.read_exact_at(0, &mut all).unwrap();
        all
    };
    let took = || std::mem::take(&mut *log.lock().unwrap());
    files
        .lock()
        .unwrap()
        .insert(".kinolune/state/tv.jsonl".into(), b"one\n".to_vec());

    let fs = round();
    let w = fs.as_write().unwrap();
    w.write_file(&mine, 0, &mut &b"a\n"[..], 2).unwrap();
    assert_eq!(read(&fs, &theirs), b"one\n");
    took();

    // Nothing new: the listing, whatever is looked at.
    let fs = round();
    assert_eq!(fs.list(&state).unwrap().len(), 2);
    assert_eq!(read(&fs, &mine), b"a\n");
    assert_eq!(read(&fs, &theirs), b"one\n");
    assert_eq!(took(), ["GET /v1/sync/files"]);

    // An own line: the listing and the write; the tail is known after it.
    let fs = round();
    let w = fs.as_write().unwrap();
    assert_eq!(read(&fs, &mine), b"a\n");
    w.write_file(&mine, 2, &mut &b"b\n"[..], 2).unwrap();
    assert_eq!(fs.stat(&mine).unwrap().size, 4);
    assert_eq!(read(&fs, &mine), b"a\nb\n");
    assert_eq!(took(), ["GET /v1/sync/files", "PUT /v1/sync/file"]);

    // The other device rewrote its journal, at the same size.
    files
        .lock()
        .unwrap()
        .insert(".kinolune/state/tv.jsonl".into(), b"two\n".to_vec());
    let fs = round();
    assert_eq!(read(&fs, &theirs), b"two\n");
    assert_eq!(read(&fs, &mine), b"a\nb\n");
    assert_eq!(took(), ["GET /v1/sync/files", "GET /v1/sync/file"]);
}

#[test]
fn the_relay_grant_is_asked_with_the_token_and_a_proof() {
    // SUB-011: one POST with the app's node and its servers; the proof
    // covers the exact JSON body sent.
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let base = format!("http://{}", l.local_addr().unwrap());
    let seen = Arc::new(Mutex::new(String::new()));
    let saw = Arc::clone(&seen);
    std::thread::spawn(move || {
        for (i, s) in l.incoming().enumerate() {
            let mut s = s.unwrap();
            let mut r = BufReader::new(s.try_clone().unwrap());
            let mut line = String::new();
            r.read_line(&mut line).unwrap();
            let (mut len, mut auth, mut proof) = (0usize, String::new(), String::new());
            loop {
                let mut h = String::new();
                r.read_line(&mut h).unwrap();
                let h = h.trim_end();
                if h.is_empty() {
                    break;
                }
                let (k, v) = h.split_once(':').unwrap();
                match k.to_ascii_lowercase().as_str() {
                    "content-length" => len = v.trim().parse().unwrap(),
                    "authorization" => auth = v.trim().to_owned(),
                    "kinolune-proof" => proof = v.trim().to_owned(),
                    _ => {}
                }
            }
            let mut body = vec![0; len];
            r.read_exact(&mut body).unwrap();
            let body = String::from_utf8(body).unwrap();
            let ok = line.starts_with("POST /v1/relay/session ")
                && auth == "Bearer tok"
                && proof == format!("POST /v1/relay/session {} tok", body.len());
            *saw.lock().unwrap() = body;
            let (status, out) = if i == 0 && ok {
                (
                    200,
                    "{\"url\":\"https://relay.example.test\",\"expires_ms\":42,\"endpoints\":[\"aa\",\"bb\"]}",
                )
            } else {
                (403, "{\"error\":\"plus_required\"}")
            };
            let head = format!(
                "HTTP/1.1 {status} X\r\ncontent-length: {}\r\nconnection: close\r\n\r\n",
                out.len()
            );
            s.write_all(head.as_bytes()).unwrap();
            s.write_all(out.as_bytes()).unwrap();
        }
    });
    let grant = pa_cloud::kinolune::relay_session(&base, &Auth, "aa", &["bb".to_owned()]).unwrap();
    let RelaySession::Granted(grant) = grant else {
        panic!("{grant:?}")
    };
    assert_eq!(grant.url, "https://relay.example.test");
    assert_eq!(grant.expires_ms, 42);
    assert_eq!(grant.endpoints, ["aa", "bb"]);
    let sent: serde_json::Value = serde_json::from_str(&seen.lock().unwrap()).unwrap();
    assert_eq!(sent, serde_json::json!({"device": "aa", "servers": ["bb"]}));
    // Without Kinolune+ the backend says no.
    let e = pa_cloud::kinolune::relay_session(&base, &Auth, "aa", &[]).unwrap_err();
    assert_eq!(e.kind(), pa_vfs::ErrorKind::PermissionDenied);
}

/// SUB-014: the question goes as it is, with the token and a proof over its
/// bytes; every status is an answer, with the headers the app needs.
#[test]
fn a_proxy_question_carries_the_token_and_a_proof() {
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let base = format!("http://{}/", l.local_addr().unwrap());
    let body = "{\"path\":\"/movie/1\",\"provider\":\"tmdb\"}";
    let server = std::thread::spawn(move || {
        for (status, headers, out) in [
            (200, "age: 7200\r\n", "{\"title\":\"Фильм\"}"),
            (429, "retry-after: 60\r\n", "{\"error\":\"provider_quota\"}"),
        ] {
            let (mut s, _) = l.accept().unwrap();
            let mut r = BufReader::new(s.try_clone().unwrap());
            let (mut head, mut len) = (String::new(), 0);
            loop {
                let mut h = String::new();
                r.read_line(&mut h).unwrap();
                if h.trim().is_empty() {
                    break;
                }
                let h = h.to_ascii_lowercase();
                if let Some(n) = h.strip_prefix("content-length:") {
                    len = n.trim().parse().unwrap();
                }
                head.push_str(&h);
            }
            let mut got = vec![0; len];
            r.read_exact(&mut got).unwrap();
            assert_eq!(got, body.as_bytes());
            for want in [
                "post /v1/proxy/query http/1.1".to_owned(),
                "authorization: bearer tok".to_owned(),
                format!("kinolune-proof: post /v1/proxy/query {len} tok"),
            ] {
                assert!(head.contains(&want), "{want}: {head}");
            }
            let head = format!(
                "HTTP/1.1 {status} X\r\n{headers}content-length: {}\r\nconnection: close\r\n\r\n",
                out.len()
            );
            s.write_all(head.as_bytes()).unwrap();
            s.write_all(out.as_bytes()).unwrap();
        }
    });
    let http = ProxyHttp::default();
    let a = proxy_query(&http, &base, &Auth, body).unwrap();
    assert_eq!((a.status, a.age, a.retry_after), (200, Some(7200), None));
    assert_eq!(a.body, "{\"title\":\"Фильм\"}");
    let a = proxy_query(&http, &base, &Auth, body).unwrap();
    assert_eq!((a.status, a.age, a.retry_after), (429, None, Some(60)));
    server.join().unwrap();
    assert!(proxy_query(&http, "http://127.0.0.1:1", &Auth, body).is_err());
}

/// Answers every request with `status`, `headers` and `body`; counts them.
fn relay_backend(
    status: u16,
    headers: &'static str,
    body: &'static str,
) -> (String, Arc<AtomicUsize>) {
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let base = format!("http://{}", l.local_addr().unwrap());
    let asked = Arc::new(AtomicUsize::new(0));
    let count = Arc::clone(&asked);
    std::thread::spawn(move || {
        for s in l.incoming() {
            let mut s = s.unwrap();
            let mut r = BufReader::new(s.try_clone().unwrap());
            let mut len = 0;
            loop {
                let mut h = String::new();
                r.read_line(&mut h).unwrap();
                let h = h.trim_end().to_ascii_lowercase();
                if h.is_empty() {
                    break;
                }
                if let Some(v) = h.strip_prefix("content-length:") {
                    len = v.trim().parse().unwrap();
                }
            }
            r.read_exact(&mut vec![0; len]).unwrap();
            count.fetch_add(1, Ordering::SeqCst);
            let head = format!(
                "HTTP/1.1 {status} X\r\ncontent-length: {}\r\n{headers}connection: close\r\n\r\n",
                body.len()
            );
            s.write_all(head.as_bytes()).unwrap();
            s.write_all(body.as_bytes()).unwrap();
        }
    });
    (base, asked)
}

#[test]
fn a_used_up_relay_is_an_answer_with_the_usage_and_the_date() {
    // BUG-349: both refusals of the backend, asked once each.
    let traffic = RelayTraffic {
        used_bytes: 7_000,
        limit_bytes: Some(6_000),
        resets_ms: 1_798_761_600_000,
    };
    let limit = r#"{"error":"relay_limit_reached","traffic":{"used_bytes":7000,"limit_bytes":6000,"resets_ms":1798761600000}}"#;
    let full = r#"{"error":"relay_full","traffic":{"used_bytes":5,"limit_bytes":null,"resets_ms":1798761600000}}"#;
    for (status, headers, body, want) in [
        (
            429,
            "retry-after: 90\r\n",
            limit,
            RelayRefusal {
                code: "relay_limit_reached",
                traffic: Some(traffic),
                retry_after: Some(90),
            },
        ),
        (
            503,
            "retry-after: 90\r\n",
            full,
            RelayRefusal {
                code: "relay_full",
                traffic: Some(RelayTraffic {
                    used_bytes: 5,
                    limit_bytes: None,
                    ..traffic
                }),
                retry_after: Some(90),
            },
        ),
        (
            503,
            "",
            r#"{"error":"relay_full","traffic":"soon"}"#,
            RelayRefusal {
                code: "relay_full",
                traffic: None,
                retry_after: None,
            },
        ),
    ] {
        let (base, asked) = relay_backend(status, headers, body);
        let got = pa_cloud::kinolune::relay_session(&base, &Auth, "aa", &["bb".to_owned()]);
        assert_eq!(got.unwrap(), RelaySession::Refused(want));
        assert_eq!(asked.load(Ordering::SeqCst), 1);
    }
}

/// SRV-029: the app must not say "no connection" while we run no relay.
#[test]
fn a_relay_that_does_not_run_yet_is_an_answer() {
    let (base, asked) = relay_backend(503, "", r#"{"error":"relay_not_ready"}"#);
    let got = pa_cloud::kinolune::relay_session(&base, &Auth, "aa", &["bb".to_owned()]);
    assert_eq!(got.unwrap(), RelaySession::NotReady);
    assert_eq!(asked.load(Ordering::SeqCst), 1);
}

#[test]
fn other_429_and_503_are_not_a_used_up_relay() {
    for (status, body) in [
        (429, r#"{"error":"rate_limited"}"#),
        (503, r#"{"error":"starting"}"#),
        (503, "<html>"),
        // The code of the other status.
        (429, r#"{"error":"relay_full"}"#),
    ] {
        let (base, _) = relay_backend(status, "", body);
        let e = pa_cloud::kinolune::relay_session(&base, &Auth, "aa", &[]).unwrap_err();
        assert_eq!(e.kind(), pa_vfs::ErrorKind::Unavailable, "{status} {body}");
    }
}
