// SPDX-License-Identifier: MPL-2.0
//! SUB-012: the cloud sync storage client against a small fake of the
//! backend's sync API (same semantics as kinolune-cloud `sync_api`): every
//! request carries the token and a proof over the exact path and body;
//! writes at offset 0 truncate, later offsets append; directories are
//! implicit.

use std::collections::BTreeMap;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpListener;
use std::sync::{Arc, Mutex};

use pa_cloud::kinolune::{KinoluneSyncFs, SyncAuth};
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

/// Serves the sync API from memory; returns the base URL.
fn fake() -> (String, Files) {
    let files = Arc::new(Mutex::new(BTreeMap::<String, Vec<u8>>::new()));
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let base = format!("http://{}", l.local_addr().unwrap());
    let fs = Arc::clone(&files);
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
                                    "{{\"path\":\"{k}\",\"size\":{},\"updated_ms\":1}}",
                                    v.len()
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
    (base, files)
}

#[test]
fn the_folder_operations_work_over_the_sync_api() {
    let (base, files) = fake();
    let fs = KinoluneSyncFs::new(base, Arc::new(Auth));
    let w = fs.as_write().unwrap();
    let dir = VfsPath::parse("/.kinolune").unwrap();
    let state = VfsPath::parse("/.kinolune/state").unwrap();
    assert!(fs.stat(&state).is_err());
    w.create_dir(&dir).unwrap();
    w.create_dir(&state).unwrap();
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
    let grant =
        pa_cloud::kinolune::relay_session(&base, &Auth, "aa", &["bb".to_owned()]).unwrap();
    assert_eq!(grant.url, "https://relay.example.test");
    assert_eq!(grant.expires_ms, 42);
    assert_eq!(grant.endpoints, ["aa", "bb"]);
    let sent: serde_json::Value = serde_json::from_str(&seen.lock().unwrap()).unwrap();
    assert_eq!(sent, serde_json::json!({"device": "aa", "servers": ["bb"]}));
    // Without Kinolune+ the backend says no.
    let e = pa_cloud::kinolune::relay_session(&base, &Auth, "aa", &[]).unwrap_err();
    assert_eq!(e.kind(), pa_vfs::ErrorKind::PermissionDenied);
}
