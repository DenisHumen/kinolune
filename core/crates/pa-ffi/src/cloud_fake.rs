// SPDX-License-Identifier: MPL-2.0
//! A small fake of the backend's sync API for the tests (SYNC-023): files in
//! memory, and every request must carry the service token and a real proof of
//! a device it knows, as the backend checks them (SUB-033).

use std::collections::BTreeMap;
use std::io::{BufRead as _, BufReader, Read as _, Write as _};
use std::net::{TcpListener, TcpStream};
use std::sync::{Arc, Mutex};

use pa_plus_token::ProofRequest;
use pa_plus_token::proof::verify_proof;
use pa_sources::device_key::now_ms;

pub(crate) const TOKEN: &str = "made-up-service-token";
/// What `POST /v1/relay/session` grants.
pub(crate) const RELAY_URL: &str = "https://relay.invalid";
pub(crate) const RELAY_UNTIL_MS: i64 = 4_000_000_000_000;

#[derive(Default)]
struct State {
    files: Mutex<BTreeMap<String, Vec<u8>>>,
    /// Thumbprints of the registered devices.
    devices: Mutex<Vec<String>>,
}

pub(crate) struct FakeCloud {
    pub(crate) base: String,
    state: Arc<State>,
}

impl FakeCloud {
    pub(crate) fn start() -> Self {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        let state = Arc::<State>::default();
        let served = Arc::clone(&state);
        std::thread::spawn(move || {
            for stream in listener.incoming().flatten() {
                serve(stream, &served);
            }
        });
        Self { base, state }
    }

    pub(crate) fn register(&self, thumbprint: String) {
        self.state.devices.lock().unwrap().push(thumbprint);
    }

    /// Everything the server keeps, as text.
    pub(crate) fn kept(&self) -> String {
        let files = self.state.files.lock().unwrap();
        files
            .iter()
            .map(|(k, v)| format!("{k}\n{}\n", String::from_utf8_lossy(v)))
            .collect()
    }
}

fn decode(s: &str) -> String {
    let (b, mut out, mut i) = (s.as_bytes(), Vec::new(), 0);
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

fn serve(mut stream: TcpStream, state: &State) {
    let mut reader = BufReader::new(stream.try_clone().unwrap());
    let mut line = String::new();
    if reader.read_line(&mut line).unwrap_or(0) == 0 {
        return;
    }
    let mut parts = line.split_whitespace();
    let method = parts.next().unwrap().to_owned();
    let target = parts.next().unwrap().to_owned();
    let mut headers = BTreeMap::new();
    loop {
        let mut h = String::new();
        reader.read_line(&mut h).unwrap();
        let Some((k, v)) = h.trim_end().split_once(':') else {
            break;
        };
        headers.insert(k.to_ascii_lowercase(), v.trim().to_owned());
    }
    let len = headers
        .get("content-length")
        .map_or(0, |v| v.parse().unwrap());
    let mut body = vec![0; len];
    reader.read_exact(&mut body).unwrap();
    let request = ProofRequest {
        method: &method,
        path: &target,
        body: &body,
        token: Some(TOKEN),
    };
    let proof = headers.get("kinolune-proof").cloned().unwrap_or_default();
    let known = headers.get("authorization") == Some(&format!("Bearer {TOKEN}"))
        && state
            .devices
            .lock()
            .unwrap()
            .iter()
            .any(|d| verify_proof(&proof, &request, now_ms(), Some(d)).is_ok());
    let (status, out) = if known {
        answer(&method, &target, &body, &mut state.files.lock().unwrap())
    } else {
        (401, br#"{"error":"proof_rejected"}"#.to_vec())
    };
    let head = format!(
        "HTTP/1.1 {status} X\r\ncontent-length: {}\r\nconnection: close\r\n\r\n",
        out.len()
    );
    let _ = stream.write_all(head.as_bytes());
    let _ = stream.write_all(&out);
}

fn answer(
    method: &str,
    target: &str,
    body: &[u8],
    files: &mut BTreeMap<String, Vec<u8>>,
) -> (u16, Vec<u8>) {
    let (path, query) = target.split_once('?').unwrap_or((target, ""));
    let q: BTreeMap<&str, String> = query
        .split('&')
        .filter_map(|kv| kv.split_once('='))
        .map(|(k, v)| (k, decode(v)))
        .collect();
    let name = q.get("path").cloned().unwrap_or_default();
    let info = |name: &str, v: &[u8]| {
        // The time changes with the content.
        let time: u64 = v.iter().map(|b| u64::from(*b)).sum();
        serde_json::json!({"path": name, "size": v.len(), "updated_ms": time})
    };
    match (method, path) {
        ("GET", "/v1/sync/files") => {
            let dir = format!("{}/", q["dir"].trim_end_matches('/'));
            let list: Vec<_> = files
                .iter()
                .filter(|(k, _)| k.strip_prefix(&dir).is_some_and(|n| !n.contains('/')))
                .map(|(k, v)| info(k, v))
                .collect();
            let out = serde_json::json!({ "files": list });
            (200, out.to_string().into_bytes())
        }
        ("GET", "/v1/sync/stat") => match files.get(&name) {
            Some(v) => (200, info(&name, v).to_string().into_bytes()),
            None => (404, br#"{"error":"not_found"}"#.to_vec()),
        },
        ("GET", "/v1/sync/file") => {
            let v = files.get(&name).cloned().unwrap_or_default();
            let start: usize = q["start"].parse().unwrap();
            let len: usize = q["len"].parse().unwrap();
            let end = (start + len).min(v.len());
            (200, v[start.min(end)..end].to_vec())
        }
        ("PUT", "/v1/sync/file") => {
            let offset: usize = q["offset"].parse().unwrap();
            let file = files.entry(name).or_default();
            if offset > file.len() {
                return (416, b"{}".to_vec());
            }
            file.truncate(offset);
            file.extend_from_slice(body);
            let out = serde_json::json!({ "size": file.len() });
            (200, out.to_string().into_bytes())
        }
        ("DELETE", "/v1/sync/file") => (
            if files.remove(&name).is_some() {
                204
            } else {
                404
            },
            Vec::new(),
        ),
        ("POST", "/v1/sync/dir") => (204, Vec::new()),
        // Our relay (SUB-053): grants whom it is asked for.
        ("POST", "/v1/relay/session") => {
            let asked: serde_json::Value = serde_json::from_slice(body).unwrap();
            let mut endpoints = vec![asked["device"].clone()];
            endpoints.extend(asked["servers"].as_array().unwrap().iter().cloned());
            let out = serde_json::json!({
                "url": RELAY_URL,
                "expires_ms": RELAY_UNTIL_MS,
                "endpoints": endpoints,
            });
            (200, out.to_string().into_bytes())
        }
        _ => (404, Vec::new()),
    }
}
