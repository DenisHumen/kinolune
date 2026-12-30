// SPDX-License-Identifier: MPL-2.0
//! LIB-030 on the media server: a damaged library database does not stop
//! the server, the rollback to a copy happens before any other connection
//! opens the file (nothing is written to a file renamed away), and the
//! admin page is told of the repair.

use std::collections::HashMap;
use std::io::{Seek, SeekFrom, Write};
use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use futures_util::{SinkExt, StreamExt};
use pa_library::backups::{self, CopyKind};
use pa_library::rusqlite::{Connection, OptionalExtension};
use pa_model::{MediaKey, MediaKind};
use pa_server::{Config, Server};
use pa_sync::proto::{self, Hello, Message, OpFrame, ProtoRange, Role};
use pa_sync::{Hlc, Op, OpBody, OpId};
use serde_json::{Value, json};
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};
use tokio::net::TcpStream;
use tokio::sync::oneshot;
use tokio_tungstenite::tungstenite::Message as WsMessage;

const ADMIN: &str = "Admin";
const ADMIN_PASSWORD: &str = "correct horse battery";

struct Reply {
    status: u16,
    body: Vec<u8>,
}

impl Reply {
    fn json(&self) -> Value {
        serde_json::from_slice(&self.body)
            .unwrap_or_else(|e| panic!("{e}: {}", String::from_utf8_lossy(&self.body)))
    }

    fn text(&self) -> String {
        String::from_utf8_lossy(&self.body).into_owned()
    }
}

async fn http(
    addr: SocketAddr,
    method: &str,
    path: &str,
    token: Option<&str>,
    body: Option<Value>,
) -> Reply {
    let body = body.map(|b| b.to_string()).unwrap_or_default();
    let mut request = format!(
        "{method} {path} HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\
         Content-Type: application/json\r\nContent-Length: {}\r\n",
        body.len()
    );
    if let Some(token) = token {
        request.push_str(&format!("Authorization: Bearer {token}\r\n"));
    }
    request.push_str("\r\n");
    request.push_str(&body);
    let mut stream = TcpStream::connect(addr).await.unwrap();
    stream.write_all(request.as_bytes()).await.unwrap();
    let mut reader = BufReader::new(stream);
    let mut line = String::new();
    reader.read_line(&mut line).await.unwrap();
    let status = line.split(' ').nth(1).unwrap().parse().unwrap();
    let mut headers = HashMap::new();
    loop {
        line.clear();
        reader.read_line(&mut line).await.unwrap();
        let header = line.trim_end();
        if header.is_empty() {
            break;
        }
        if let Some((name, value)) = header.split_once(':') {
            headers.insert(name.to_ascii_lowercase(), value.trim().to_owned());
        }
    }
    let mut raw = Vec::new();
    reader.read_to_end(&mut raw).await.unwrap();
    let body = if headers
        .get("transfer-encoding")
        .is_some_and(|t| t.eq_ignore_ascii_case("chunked"))
    {
        dechunk(&raw)
    } else {
        raw
    };
    Reply { status, body }
}

fn dechunk(mut raw: &[u8]) -> Vec<u8> {
    let mut out = Vec::new();
    loop {
        let end = raw.windows(2).position(|w| w == b"\r\n").unwrap();
        let size =
            usize::from_str_radix(std::str::from_utf8(&raw[..end]).unwrap().trim(), 16).unwrap();
        raw = &raw[end + 2..];
        if size == 0 {
            return out;
        }
        out.extend_from_slice(&raw[..size]);
        raw = &raw[size + 2..];
    }
}

struct Running {
    addr: SocketAddr,
    libraries: pa_server::libraries::Libraries,
    stop: oneshot::Sender<()>,
    task: tokio::task::JoinHandle<Result<(), pa_server::Error>>,
}

impl Running {
    async fn call(&self, method: &str, path: &str, token: &str, body: Option<Value>) -> Reply {
        http(self.addr, method, path, Some(token), body).await
    }

    async fn get(&self, path: &str, token: &str) -> Reply {
        self.call("GET", path, token, None).await
    }

    /// Waits until no scan runs or waits, then stops the server.
    async fn stop(self) {
        let deadline = Instant::now() + Duration::from_secs(30);
        while self.libraries.scanning() {
            assert!(Instant::now() < deadline, "scans did not end");
            tokio::time::sleep(Duration::from_millis(25)).await;
        }
        self.stop.send(()).unwrap();
        self.task.await.unwrap().unwrap();
    }
}

fn config(root: &Path) -> Config {
    let mut config = Config {
        listen: "127.0.0.1:0".parse().unwrap(),
        tls: pa_server::config::TlsConfig {
            enabled: false,
            ..Default::default()
        },
        folders: pa_server::config::FoldersConfig {
            roots: vec![root.to_owned()],
            ..Default::default()
        },
        metadata: pa_server::config::MetadataConfig {
            enabled: false,
            ..Default::default()
        },
        ..Config::default()
    };
    // Unpaired test devices: pairing is covered by tests/pairing.rs.
    config.sync.require_pairing = false;
    config
}

async fn start(config: &Config, data: &Path) -> Running {
    std::fs::create_dir_all(data).unwrap();
    let server = Server::bind(config, data)
        .await
        .expect("the server starts on a damaged library database");
    let addr = server.local_addr().unwrap();
    let libraries = server.libraries().clone();
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));
    Running {
        addr,
        libraries,
        stop,
        task,
    }
}

async fn setup_admin(server: &Running) -> String {
    let r = http(
        server.addr,
        "POST",
        "/api/v1/auth/setup",
        None,
        Some(json!({"name": ADMIN, "password": ADMIN_PASSWORD})),
    )
    .await;
    assert_eq!(r.status, 201, "{}", r.text());
    r.json()["tokens"]["access_token"]
        .as_str()
        .unwrap()
        .to_owned()
}

async fn login(server: &Running) -> String {
    let r = http(
        server.addr,
        "POST",
        "/api/v1/auth/login",
        None,
        Some(json!({"name": ADMIN, "password": ADMIN_PASSWORD})),
    )
    .await;
    assert_eq!(r.status, 200, "{}", r.text());
    r.json()["access_token"].as_str().unwrap().to_owned()
}

fn library_file(data: &Path) -> PathBuf {
    data.join(pa_server::config::LIBRARY_FILE)
}

/// A daily copy of the closed database at `db`; returns when it was made.
fn copy(db: &Path) -> i64 {
    let conn = Connection::open(db).unwrap();
    let copy = backups::make_copy(&conn, db, CopyKind::Daily).unwrap();
    let name = copy.file_name().unwrap().to_str().unwrap();
    name.rsplit_once('-')
        .and_then(|(_, ms)| ms.strip_suffix(".db"))
        .and_then(|ms| ms.parse().ok())
        .unwrap_or_else(|| panic!("copy name {name}"))
}

/// Folds the log into the file, so the damage below is the whole story.
fn without_log(db: &Path) {
    let conn = Connection::open(db).unwrap();
    // Threads of the stopped server may still hold the file open (in a
    // real stop the process ends): the log is emptied, not switched off.
    conn.busy_timeout(Duration::from_secs(10)).unwrap();
    conn.query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |_| Ok(()))
        .unwrap();
    drop(conn);
    for ext in ["-wal", "-shm"] {
        let mut p = db.as_os_str().to_owned();
        p.push(ext);
        let _ = std::fs::remove_file(PathBuf::from(p));
    }
}

/// The file loses its header (the first 100 bytes become zero).
fn zero_header(db: &Path) {
    without_log(db);
    let mut bytes = std::fs::read(db).unwrap();
    bytes[..100].fill(0);
    std::fs::write(db, bytes).unwrap();
}

/// Breaks the root page of `table` (its page type byte becomes invalid):
/// the file still opens and migrates, `quick_check` finds the damage.
fn break_table(db: &Path, table: &str) {
    without_log(db);
    let (page_size, root): (i64, i64) = {
        let conn = Connection::open(db).unwrap();
        (
            conn.query_row("PRAGMA page_size", [], |r| r.get(0))
                .unwrap(),
            conn.query_row(
                "SELECT rootpage FROM sqlite_schema WHERE name = ?1",
                [table],
                |r| r.get(0),
            )
            .unwrap(),
        )
    };
    let mut f = std::fs::OpenOptions::new().write(true).open(db).unwrap();
    f.seek(SeekFrom::Start(((root - 1) * page_size) as u64))
        .unwrap();
    f.write_all(&[0x42, 0xff, 0xff, 0xff]).unwrap();
    f.sync_all().unwrap();
}

async fn repair_of(server: &Running, token: &str) -> Value {
    let r = server.get("/api/v1/libraries/status", token).await;
    assert_eq!(r.status, 200, "{}", r.text());
    r.json()["repair"].clone()
}

/// LIB-030 (2, 4, 6): a damaged file (no header, or a damaged user table)
/// next to an intact copy. A damaged `progress` table still lets the file
/// open and migrate: were the library connection opened before the
/// rollback, it would write into the damaged file renamed away. The server starts, the admin is told of the
/// rollback, and what is written afterwards through both connections
/// (progress through the library one, a new library through the catalog)
/// is still there after a restart: nobody wrote to a file renamed away.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_damaged_database_does_not_stop_the_server() {
    for damage in ["header", "profiles", "progress"] {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path().join("media");
        std::fs::create_dir_all(root.join("Movies")).unwrap();
        let data = tmp.path().join("data");
        let config = config(&root);

        let server = start(&config, &data).await;
        let admin = setup_admin(&server).await;
        // The admin's media profile is in the library database now.
        let r = server.get("/api/v1/profile", &admin).await;
        assert_eq!(r.status, 200, "{damage}: {}", r.text());
        server.stop().await;

        let db = library_file(&data);
        let copy_ms = copy(&db);
        match damage {
            "header" => zero_header(&db),
            table => break_table(&db, table),
        }

        let server = start(&config, &data).await;
        let admin = login(&server).await;
        let repair = repair_of(&server, &admin).await;
        assert_eq!(repair["restored_from_ms"], copy_ms, "{damage}: {repair}");
        assert_eq!(repair["user_data_lost"], false, "{damage}: {repair}");
        assert!(
            repair["repaired_at_ms"].as_i64().unwrap() >= copy_ms,
            "{repair}"
        );
        assert!(repair["damaged_tables"].is_array(), "{repair}");
        assert_eq!(
            repair_of(&server, &admin).await,
            repair,
            "{damage}: polling does not clear the notice"
        );

        let key = "tmdb:movie:438631";
        let r = server
            .call(
                "PUT",
                &format!("/api/v1/progress/{key}"),
                &admin,
                Some(json!({"position_ms": 60_000, "duration_ms": 9_000_000})),
            )
            .await;
        assert_eq!(r.status, 200, "{damage}: {}", r.text());
        let r = server
            .call(
                "POST",
                "/api/v1/libraries",
                &admin,
                Some(json!({"name": "Movies", "path": root.join("Movies")})),
            )
            .await;
        assert_eq!(r.status, 201, "{damage}: {}", r.text());
        server.stop().await;

        let server = start(&config, &data).await;
        let admin = login(&server).await;
        let r = server.get(&format!("/api/v1/progress/{key}"), &admin).await;
        assert_eq!(r.status, 200, "{damage}: progress kept: {}", r.text());
        assert_eq!(r.json()["position_ms"], 60_000, "{damage}");
        let r = server.get("/api/v1/libraries/status", &admin).await;
        assert_eq!(r.status, 200, "{}", r.text());
        let status = r.json();
        assert!(
            status["libraries"]
                .as_array()
                .unwrap()
                .iter()
                .any(|l| l["name"] == "Movies"),
            "{damage}: the new library is kept: {status}"
        );
        assert!(
            status.get("repair").is_none(),
            "{damage}: a healthy start reports no repair: {status}"
        );
        server.stop().await;
    }
}

/// A healthy database: no `repair` in the status.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_healthy_database_reports_no_repair() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    std::fs::create_dir_all(&root).unwrap();
    let server = start(&config(&root), &tmp.path().join("data")).await;
    let admin = setup_admin(&server).await;
    let r = server.get("/api/v1/libraries/status", &admin).await;
    assert_eq!(r.status, 200, "{}", r.text());
    let status = r.json();
    assert!(status.get("repair").is_none(), "{status}");
    server.stop().await;
}

type Ws = tokio_tungstenite::WebSocketStream<tokio_tungstenite::MaybeTlsStream<TcpStream>>;

fn now_ms() -> u64 {
    u64::try_from(
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_millis(),
    )
    .unwrap()
}

fn movie(id: u32) -> MediaKey {
    format!("tmdb:movie:{id}").parse().unwrap()
}

/// A device after the handshake (the hub's `hello` read).
async fn device(addr: SocketAddr, name: &str) -> Ws {
    let url = format!("ws://{addr}{}", pa_server::sync::PATH);
    let mut ws = tokio_tungstenite::connect_async(url).await.unwrap().0;
    let hello = Message::Hello(Hello {
        proto: ProtoRange::LOCAL,
        device_id: name.to_owned(),
        role: Role::Device,
        cursor: None,
        head: None,
        nonce: None,
        vv: None,
        restored: None,
    });
    ws.send(WsMessage::Text(proto::encode(&hello).unwrap().into()))
        .await
        .unwrap();
    loop {
        match recv(&mut ws).await {
            Some(Message::Hello(_)) => return ws,
            Some(_) => {}
            None => panic!("the hub closed the connection"),
        }
    }
}

async fn recv(ws: &mut Ws) -> Option<Message> {
    loop {
        let msg = tokio::time::timeout(Duration::from_secs(10), ws.next())
            .await
            .expect("hub answers in time")?;
        match msg {
            Ok(WsMessage::Text(text)) => return Some(proto::decode(text.as_str()).unwrap()),
            Ok(WsMessage::Close(_)) | Err(_) => return None,
            Ok(_) => {}
        }
    }
}

/// A device sends the position of movie `id` (profile `default`) through
/// the hub and waits for the ack.
async fn device_progress(ws: &mut Ws, device: &str, id: u32, position_ms: u64) {
    device_op(ws, device, now_ms(), position_body(id, position_ms)).await;
}

fn position_body(id: u32, position_ms: u64) -> OpBody {
    OpBody::ProgressUpsert {
        profile: "default".to_owned(),
        key: movie(id),
        kind: MediaKind::Movie,
        position_ms,
        duration_ms: Some(8_160_000),
    }
}

fn watched_body(id: u32) -> OpBody {
    OpBody::Watched {
        profile: "default".to_owned(),
        key: movie(id),
    }
}

fn unwatch_body(id: u32) -> OpBody {
    OpBody::Unwatch {
        profile: "default".to_owned(),
        key: movie(id),
    }
}

/// A device sends `body`, made at `wall_ms` by its clock, through the hub
/// and waits for the ack.
async fn device_op(ws: &mut Ws, device: &str, wall_ms: u64, body: OpBody) {
    let op = Op {
        aliases: Vec::new(),
        op_id: OpId::new_v7(),
        hlc: Hlc {
            wall_ms,
            counter: 0,
            device: device.to_owned(),
        },
        body,
    };
    let frame = Message::Op(OpFrame::plain(&op).unwrap());
    ws.send(WsMessage::Text(proto::encode(&frame).unwrap().into()))
        .await
        .unwrap();
    loop {
        match recv(ws).await {
            Some(Message::Ack(a)) if a.op_id == op.op_id => return,
            Some(_) => {}
            None => panic!("no ack"),
        }
    }
}

/// The admin's position of movie `id` through the Media API.
async fn api_progress(server: &Running, token: &str, id: u32, position_ms: u64) {
    let r = server
        .call(
            "PUT",
            &format!("/api/v1/progress/tmdb:movie:{id}"),
            token,
            Some(json!({"position_ms": position_ms, "duration_ms": 9_000_000})),
        )
        .await;
    assert_eq!(r.status, 200, "{}", r.text());
}

/// The position of movie `id` in the live library file, read by a
/// connection of its own (any profile).
fn position_in_file(db: &Path, id: u32) -> Option<i64> {
    let conn = Connection::open(db).unwrap();
    conn.busy_timeout(Duration::from_secs(10)).unwrap();
    conn.query_row(
        "SELECT position_ms FROM progress WHERE media_key = ?1",
        [format!("tmdb:movie:{id}")],
        |r| r.get(0),
    )
    .optional()
    .unwrap()
}

/// The watched mark of movie `id` in the live library file (any profile).
fn watched_in_file(db: &Path, id: u32) -> Option<i64> {
    let conn = Connection::open(db).unwrap();
    conn.busy_timeout(Duration::from_secs(10)).unwrap();
    conn.query_row(
        "SELECT watched FROM progress WHERE media_key = ?1",
        [format!("tmdb:movie:{id}")],
        |r| r.get(0),
    )
    .optional()
    .unwrap()
}

/// `break_table` under a running server: the log is folded into the file
/// (it stays in place, the server's connections use it).
fn break_table_live(db: &Path, table: &str) {
    let conn = Connection::open(db).unwrap();
    conn.busy_timeout(Duration::from_secs(10)).unwrap();
    let busy: i64 = conn
        .query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |r| r.get(0))
        .unwrap();
    assert_eq!(busy, 0, "the whole log is in the file");
    let (page_size, root): (i64, i64) = (
        conn.query_row("PRAGMA page_size", [], |r| r.get(0))
            .unwrap(),
        conn.query_row(
            "SELECT rootpage FROM sqlite_schema WHERE name = ?1",
            [table],
            |r| r.get(0),
        )
        .unwrap(),
    );
    drop(conn);
    let mut f = std::fs::OpenOptions::new().write(true).open(db).unwrap();
    f.seek(SeekFrom::Start(((root - 1) * page_size) as u64))
        .unwrap();
    f.write_all(&[0x42, 0xff, 0xff, 0xff]).unwrap();
    f.sync_all().unwrap();
}

/// The time in the name of the kept damaged file (`<name>.corrupt-<ms>`).
fn kept_ms(kept: &Path) -> i64 {
    let name = kept.file_name().unwrap().to_str().unwrap();
    name.rsplit_once(".corrupt-")
        .and_then(|(_, ms)| ms.parse().ok())
        .unwrap_or_else(|| panic!("kept file name {name}"))
}

/// LIB-030 (1, 2, 6) while the server runs: a scan meets a damaged
/// `progress` table, the catalog rolls the file back to the newest intact
/// copy. What the rollback took (a device's position sent through the hub
/// and the admin's position through the API, both after the copy) comes
/// back from the hub journal; what is written after the repair, through the
/// server's library connection and the hub's, lands in the live file; the
/// admin page is told when the repair happened.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_repair_while_running_keeps_every_write() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    std::fs::create_dir_all(&root).unwrap();
    let data = tmp.path().join("data");
    let server = start(&config(&root), &data).await;
    let admin = setup_admin(&server).await;
    let db = library_file(&data);
    let mut phone = device(server.addr, "phone").await;

    let copy_ms = copy(&db);
    device_progress(&mut phone, "phone", 501, 1_111_000).await;
    api_progress(&server, &admin, 502, 222_000).await;

    break_table_live(&db, "progress");
    let catalog = server.libraries.catalog().clone();
    let report = tokio::task::spawn_blocking(move || catalog.check_integrity(true))
        .await
        .unwrap()
        .unwrap()
        .expect("the damaged file is repaired");
    assert_eq!(
        report.restored.as_ref().map(|r| r.made_at_ms),
        Some(copy_ms),
        "{report:?}"
    );

    let repair = repair_of(&server, &admin).await;
    assert_eq!(repair["restored_from_ms"], copy_ms, "{repair}");
    assert_eq!(
        repair["repaired_at_ms"],
        kept_ms(&report.kept),
        "the time of the repair itself: {repair}"
    );

    // What the rollback took is back.
    assert_eq!(
        position_in_file(&db, 501),
        Some(1_111_000),
        "the device's op from the hub journal"
    );
    let r = server.get("/api/v1/progress/tmdb:movie:502", &admin).await;
    assert_eq!(r.status, 200, "the admin's own op: {}", r.text());
    assert_eq!(r.json()["position_ms"], 222_000);

    // Writes after the repair land in the live file.
    api_progress(&server, &admin, 503, 333_000).await;
    device_progress(&mut phone, "phone", 504, 444_000).await;
    assert_eq!(position_in_file(&db, 503), Some(333_000));
    assert_eq!(position_in_file(&db, 504), Some(444_000));
    drop(phone);
    server.stop().await;

    // And stay there.
    let conn = pa_library::open(&db).unwrap();
    for (id, at) in [
        (501, 1_111_000),
        (502, 222_000),
        (503, 333_000),
        (504, 444_000),
    ] {
        let pos: i64 = conn
            .query_row(
                "SELECT position_ms FROM progress WHERE media_key = ?1",
                [movie(id).to_string()],
                |r| r.get(0),
            )
            .unwrap_or_else(|e| panic!("movie {id}: {e}"));
        assert_eq!(pos, at, "movie {id}");
    }
}

/// LIB-030 (2) at start: the server's own rollback to a copy takes what
/// devices sent through the hub after the copy. The hub's journal has it
/// and devices do not send it again (the hub's vector counts it): the
/// server puts it back into the library from the journal.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_rollback_on_start_gets_back_what_the_hub_had() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    std::fs::create_dir_all(&root).unwrap();
    let data = tmp.path().join("data");
    let config = config(&root);

    let server = start(&config, &data).await;
    let admin = setup_admin(&server).await;
    api_progress(&server, &admin, 600, 100_000).await;
    server.stop().await;

    let db = library_file(&data);
    let copy_ms = copy(&db);

    let server = start(&config, &data).await;
    let admin = login(&server).await;
    let mut phone = device(server.addr, "phone").await;
    device_progress(&mut phone, "phone", 601, 1_601_000).await;
    api_progress(&server, &admin, 602, 602_000).await;
    drop(phone);
    server.stop().await;
    assert_eq!(position_in_file(&db, 601), Some(1_601_000));

    break_table(&db, "progress");
    let server = start(&config, &data).await;
    let admin = login(&server).await;
    let repair = repair_of(&server, &admin).await;
    assert_eq!(repair["restored_from_ms"], copy_ms, "{repair}");
    assert_eq!(position_in_file(&db, 600), Some(100_000), "in the copy");
    assert_eq!(
        position_in_file(&db, 601),
        Some(1_601_000),
        "the device's op is back from the hub journal"
    );
    let r = server.get("/api/v1/progress/tmdb:movie:602", &admin).await;
    assert_eq!(r.status, 200, "the admin's op is back: {}", r.text());
    assert_eq!(r.json()["position_ms"], 602_000);
    server.stop().await;
}

/// LIB-030: the replay after a rollback ends where the live library was.
/// Devices' clocks differ, so ops reach the hub out of their time order:
///
/// - 701: the phone's position (time `t`) arrives first, the TV's earlier
///   "watched" (`t - 1 s`) after it. Live, "watched" always wins.
/// - 702: the same, then the TV's "unwatched" (`t + 1 s`): not watched.
/// - 703, before the copy: watched, unwatched, then a position: not
///   watched. The copy holds that; its ops (received within the margin
///   before the copy) must not mark the title watched again.
/// - 704: in the copy with a position; after it, as 701.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_rollback_keeps_marks_that_arrived_out_of_order() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    std::fs::create_dir_all(&root).unwrap();
    let data = tmp.path().join("data");
    let server = start(&config(&root), &data).await;
    let admin = setup_admin(&server).await;
    let db = library_file(&data);
    let mut phone = device(server.addr, "phone").await;
    let mut tv = device(server.addr, "tv").await;

    let t = now_ms();
    device_op(&mut tv, "tv", t - 3_000, watched_body(703)).await;
    device_op(&mut tv, "tv", t - 2_000, unwatch_body(703)).await;
    device_op(&mut tv, "tv", t - 1_000, position_body(703, 703_000)).await;
    device_op(&mut phone, "phone", t - 1_000, position_body(704, 1_000)).await;
    tokio::time::sleep(Duration::from_millis(20)).await;
    let copy_ms = copy(&db);
    tokio::time::sleep(Duration::from_millis(20)).await;

    let t = now_ms();
    device_op(&mut phone, "phone", t, position_body(701, 701_000)).await;
    device_op(&mut tv, "tv", t - 1_000, watched_body(701)).await;
    device_op(&mut phone, "phone", t, position_body(702, 702_000)).await;
    device_op(&mut tv, "tv", t - 1_000, watched_body(702)).await;
    device_op(&mut tv, "tv", t + 1_000, unwatch_body(702)).await;
    device_op(&mut phone, "phone", t, position_body(704, 704_000)).await;
    device_op(&mut tv, "tv", t - 1_000, watched_body(704)).await;
    let live = [
        (701, Some(1)),
        (702, Some(0)),
        (703, Some(0)),
        (704, Some(1)),
    ];
    for (id, watched) in live {
        assert_eq!(watched_in_file(&db, id), watched, "live, movie {id}");
    }

    break_table_live(&db, "progress");
    let catalog = server.libraries.catalog().clone();
    let report = tokio::task::spawn_blocking(move || catalog.check_integrity(true))
        .await
        .unwrap()
        .unwrap()
        .expect("the damaged file is repaired");
    assert_eq!(
        report.restored.as_ref().map(|r| r.made_at_ms),
        Some(copy_ms),
        "{report:?}"
    );
    // The status the admin page reads has the repair followed.
    let repair = repair_of(&server, &admin).await;
    assert_eq!(repair["restored_from_ms"], copy_ms, "{repair}");
    for (id, watched) in live {
        assert_eq!(
            watched_in_file(&db, id),
            watched,
            "after the replay, movie {id}"
        );
    }
    drop((phone, tv));
    server.stop().await;
}

/// LIB-030: a rebuild that lost the progress table and has no copy to go
/// back to applies the whole journal again: a title the library lost comes
/// back as it was live, a "watched" that arrived after a newer position
/// included.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_rebuild_without_a_copy_keeps_marks_that_arrived_out_of_order() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    std::fs::create_dir_all(&root).unwrap();
    let data = tmp.path().join("data");
    let server = start(&config(&root), &data).await;
    let admin = setup_admin(&server).await;
    let db = library_file(&data);
    let mut phone = device(server.addr, "phone").await;
    let mut tv = device(server.addr, "tv").await;

    let t = now_ms();
    device_op(&mut phone, "phone", t, position_body(801, 801_000)).await;
    device_op(&mut tv, "tv", t - 1_000, watched_body(801)).await;
    assert_eq!(watched_in_file(&db, 801), Some(1), "live");

    let _ = std::fs::remove_dir_all(backups::backups_dir(&db));
    break_table_live(&db, "progress");
    let catalog = server.libraries.catalog().clone();
    let report = tokio::task::spawn_blocking(move || catalog.check_integrity(true))
        .await
        .unwrap()
        .unwrap()
        .expect("the damaged file is repaired");
    assert!(report.restored.is_none(), "no copy: {report:?}");
    assert!(
        report.user_data_lost,
        "the progress rows are lost: {report:?}"
    );
    // The status the admin page reads has the repair followed.
    let _ = repair_of(&server, &admin).await;
    assert_eq!(watched_in_file(&db, 801), Some(1), "after the replay");
    assert_eq!(position_in_file(&db, 801), Some(801_000));
    drop((phone, tv));
    server.stop().await;
}
