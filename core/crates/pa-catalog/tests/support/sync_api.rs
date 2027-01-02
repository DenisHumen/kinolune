// SPDX-License-Identifier: MPL-2.0
//! BUG-246: a fake of the account backend's sync API that counts requests.
//! Files in memory; a device is known by its service token.

use std::collections::{BTreeMap, BTreeSet};
use std::io::{BufRead as _, BufReader, Read as _, Write as _};
use std::net::{TcpListener, TcpStream};
use std::sync::{Arc, Mutex};

use pa_catalog::cloud_rounds::{Changed, ChangedFile};

#[derive(Default)]
struct State {
    /// Content and the time of the last change (a counter).
    files: BTreeMap<String, (Vec<u8>, i64)>,
    clock: i64,
    /// Writes by device: what the others are told.
    writes: BTreeMap<String, i64>,
    /// The same writes in order: who, and which file.
    written: Vec<(String, String)>,
    log: Vec<String>,
    /// The keys of the account (SUB-051): `off`, or the id and the text.
    key: Option<(String, String)>,
    /// Knows them ([`FakeApi::knows_keys`]).
    knows_keys: bool,
    /// Keep the next key put there, but fail the answer.
    lose_key_answer: bool,
    /// The subscription ended: nothing is written.
    read_only: bool,
    /// Answer 429 with this `Retry-After`.
    busy: Option<String>,
    /// The person finished on the sign-in page (SUB-044).
    person: Option<String>,
    /// The account has no Kinolune+.
    no_plus: bool,
    /// The session ended at the backend.
    session_over: bool,
    /// Sessions cannot be ended now.
    no_logout: bool,
}

type Hook = Arc<dyn Fn() + Send + Sync>;

pub struct FakeApi {
    pub base: String,
    state: Arc<Mutex<State>>,
    hook: Arc<Mutex<Hook>>,
}

impl FakeApi {
    pub fn start() -> Self {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        let state = Arc::<Mutex<State>>::default();
        let hook: Arc<Mutex<Hook>> = Arc::new(Mutex::new(Arc::new(|| {})));
        let (served, hooked) = (Arc::clone(&state), Arc::clone(&hook));
        std::thread::spawn(move || {
            for stream in listener.incoming().flatten() {
                serve(stream, &served, &hooked);
            }
        });
        Self { base, state, hook }
    }

    /// Called while a write is under way.
    pub fn on_put(&self, hook: impl Fn() + Send + Sync + 'static) {
        *self.hook.lock().unwrap() = Arc::new(hook);
    }

    pub fn take_log(&self) -> Vec<String> {
        std::mem::take(&mut self.state.lock().unwrap().log)
    }

    pub fn count(&self, method: &str) -> usize {
        let state = self.state.lock().unwrap();
        state.log.iter().filter(|l| l.starts_with(method)).count()
    }

    pub fn writes(&self) -> i64 {
        self.state.lock().unwrap().writes.values().sum()
    }

    /// The number `device` is told: how often the others wrote.
    pub fn others(&self, device: &str) -> i64 {
        let state = self.state.lock().unwrap();
        let others = state.writes.iter().filter(|(d, _)| *d != device);
        others.map(|(_, n)| n).sum()
    }

    /// The line `changed` of the event that tells `device` its number, after
    /// `since` was the last one it was told (SYNC-025). `None`, as from the
    /// server: a file written since is gone, so not all can be named.
    pub fn changed(&self, device: &str, since: i64) -> Option<Changed> {
        let state = self.state.lock().unwrap();
        let others = state.written.iter().filter(|(d, _)| d != device);
        let paths: BTreeSet<&String> = others
            .skip(usize::try_from(since).unwrap())
            .map(|(_, path)| path)
            .collect();
        let files = paths.into_iter().map(|path| {
            let (bytes, time) = state.files.get(path)?;
            Some(ChangedFile {
                path: path.clone(),
                size: bytes.len() as u64,
                updated_ms: *time,
            })
        });
        let files = files.collect::<Option<Vec<_>>>()?;
        Some(Changed { since, files })
    }

    pub fn busy(&self, retry_after: Option<&str>) {
        self.state.lock().unwrap().busy = retry_after.map(str::to_owned);
    }

    /// The backend with `/v1/sync/key`.
    #[allow(dead_code)]
    pub fn knows_keys(&self) {
        self.state.lock().unwrap().knows_keys = true;
    }

    #[allow(dead_code)]
    pub fn account_key(&self) -> Option<(String, String)> {
        self.state.lock().unwrap().key.clone()
    }

    /// The next key of the account is kept, its answer is lost (BUG-724).
    #[allow(dead_code)]
    pub fn lose_key_answer(&self) {
        self.state.lock().unwrap().lose_key_answer = true;
    }

    /// The month after the subscription ended, and back.
    #[allow(dead_code)]
    pub fn read_only(&self, on: bool) {
        self.state.lock().unwrap().read_only = on;
    }

    /// The person signs in on the page with `account`.
    pub fn person_done(&self, account: &str) {
        self.state.lock().unwrap().person = Some(account.to_owned());
    }

    /// Whether the account has Kinolune+ (it does at first).
    pub fn plus(&self, on: bool) {
        self.state.lock().unwrap().no_plus = !on;
    }

    pub fn end_session(&self) {
        self.state.lock().unwrap().session_over = true;
    }

    /// Whether a session can be ended (it can at first).
    pub fn logout(&self, on: bool) {
        self.state.lock().unwrap().no_logout = !on;
    }

    /// The cloud of another account, where nobody was yet.
    pub fn empty(&self) {
        let mut state = self.state.lock().unwrap();
        state.files.clear();
        state.key = None;
    }

    pub fn forget_files(&self) {
        self.state.lock().unwrap().files.clear();
    }
}

fn serve(mut stream: TcpStream, state: &Mutex<State>, hook: &Mutex<Hook>) {
    let mut reader = BufReader::new(stream.try_clone().unwrap());
    let mut line = String::new();
    if reader.read_line(&mut line).unwrap_or(0) == 0 {
        return;
    }
    let mut parts = line.split_whitespace();
    let method = parts.next().unwrap().to_owned();
    let target = parts.next().unwrap().replace("%2F", "/");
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
    let device = headers
        .get("authorization")
        .map_or_else(String::new, |v| v.replace("Bearer ", ""));
    if method == "PUT" {
        let hook = Arc::clone(&hook.lock().unwrap());
        hook();
    }
    let (status, extra, out) = answer(&method, &target, &device, body, &mut state.lock().unwrap());
    let head = format!(
        "HTTP/1.1 {status} X\r\ncontent-length: {}\r\n{extra}connection: close\r\n\r\n",
        out.len()
    );
    let _ = stream.write_all(head.as_bytes());
    let _ = stream.write_all(&out);
}

fn answer(
    method: &str,
    target: &str,
    device: &str,
    body: Vec<u8>,
    state: &mut State,
) -> (u16, String, Vec<u8>) {
    state.log.push(format!("{method} {device} {target}"));
    let (path, query) = target.split_once('?').unwrap_or((target, ""));
    let q: BTreeMap<&str, &str> = query
        .split('&')
        .filter_map(|kv| kv.split_once('='))
        .collect();
    let name = q.get("path").copied().unwrap_or_default().to_owned();
    let number = |k: &str| q[k].parse::<usize>().unwrap();
    let plain = |status: u16, out: &str| (status, String::new(), out.as_bytes().to_vec());
    if let Some(after) = &state.busy {
        return (429, format!("retry-after: {after}\r\n"), b"{}".to_vec());
    }
    if state.read_only && method != "GET" {
        return plain(403, "{}");
    }
    match (method, path) {
        ("GET", "/v1/auth/providers") => plain(200, r#"{"providers": ["apple", "google"]}"#),
        ("POST", "/v1/auth/google/browser") => plain(
            200,
            r#"{"request_id": "made-up-request", "url": "https://example.org/signin/1",
                "user_code": "BCDF-GHJK", "interval_s": 1, "expires_in_s": 600}"#,
        ),
        ("POST", "/v1/auth/browser/poll") => match state.person.take() {
            None => plain(202, "{}"),
            Some(account) => {
                let session = serde_json::json!({"account_id": account, "session": "made-up"});
                plain(200, &session.to_string())
            }
        },
        ("POST", "/v1/auth/logout") if state.no_logout => plain(503, "{}"),
        ("POST", "/v1/auth/logout") => plain(204, ""),
        (_, "/v1/devices" | "/v1/service-token") if state.session_over => {
            plain(401, r#"{"error": "unauthorized"}"#)
        }
        ("POST", "/v1/devices") => plain(200, r#"{"device_id": "made-up-device"}"#),
        ("POST", "/v1/service-token") if state.no_plus => {
            plain(403, r#"{"error": "plus_required"}"#)
        }
        ("POST", "/v1/service-token") => plain(200, r#"{"token": "server", "exp_ms": 1}"#),
        ("GET", "/v1/sync/key") if state.knows_keys => {
            let all = match &state.key {
                None => serde_json::json!({"state": "none"}),
                Some((id, _)) if id == "off" => serde_json::json!({"state": "off"}),
                Some((id, key)) => serde_json::json!({"state": "kept", "id": id, "key": key}),
            };
            plain(200, &all.to_string())
        }
        ("PUT", "/v1/sync/key") if state.knows_keys => {
            let b: serde_json::Value = serde_json::from_slice(&body).unwrap();
            let taken = b["instead"].as_str() == state.key.as_ref().map(|k| k.0.as_str());
            if taken {
                let text = |k: &str| b[k].as_str().unwrap_or("").to_owned();
                state.key = Some(if b["off"] == true {
                    ("off".to_owned(), String::new())
                } else {
                    (text("id"), text("key"))
                });
            }
            if std::mem::take(&mut state.lose_key_answer) {
                return plain(502, "");
            }
            plain(200, &serde_json::json!({ "taken": taken }).to_string())
        }
        ("GET", "/v1/sync/files") => {
            let dir = format!("{}/", q["dir"]);
            let list: Vec<_> = state
                .files
                .iter()
                .filter(|(k, _)| k.strip_prefix(&dir).is_some_and(|n| !n.contains('/')))
                .map(|(k, (v, t))| serde_json::json!({"path": k, "size": v.len(), "updated_ms": t}))
                .collect();
            plain(200, &serde_json::json!({ "files": list }).to_string())
        }
        ("GET", "/v1/sync/file") => {
            let Some((v, _)) = state.files.get(&name) else {
                return plain(404, "{}");
            };
            let start = number("start").min(v.len());
            let end = (start + number("len")).min(v.len());
            let size = format!("x-file-size: {}\r\n", v.len());
            (200, size, v[start..end].to_vec())
        }
        ("PUT", "/v1/sync/file") => {
            let offset = number("offset");
            state.clock += 1;
            let time = state.clock;
            let file = state.files.entry(name.clone()).or_default();
            if offset > file.0.len() {
                if file.0.is_empty() {
                    state.files.remove(&name);
                }
                return plain(416, "{}");
            }
            file.0.truncate(offset);
            file.0.extend_from_slice(&body);
            file.1 = time;
            // A copy made before a rewrite is of no interest to the others.
            if !name.ends_with(".part") {
                *state.writes.entry(device.to_owned()).or_default() += 1;
                state.written.push((device.to_owned(), name));
            }
            plain(200, "{}")
        }
        ("DELETE", "/v1/sync/file") => {
            let status = if state.files.remove(&name).is_some() {
                204
            } else {
                404
            };
            plain(status, "")
        }
        _ => plain(404, "{}"),
    }
}
