// SPDX-License-Identifier: MPL-2.0
//! SRV-015: storage on the server.
//!
//! - Done-when: when free space of a target crosses its reserve, its jobs
//!   are paused and the administrators get `storage.alert`; once space is
//!   freed the jobs continue and an `ok` alert follows. Free space is
//!   simulated (`FakeFs` over real files): a size-limited volume needs root.
//! - The REST API on a running server: dashboard (targets, categories, top
//!   groups, what the next cleanup deletes), targets, retention, cleanup,
//!   trash.

use std::fs::OpenOptions;
use std::io::Write;
use std::net::SocketAddr;
use std::path::Path;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

use pa_jobs::{JobContext, JobQueue, JobState, NewJob, PauseReason, QueueConfig, RunOutcome};
use pa_server::config::{
    FoldersConfig, MetadataConfig, StorageConfig, StorageTargetConfig, TlsConfig, TrickplayConfig,
};
use pa_server::events::{Events, ServerEvent};
use pa_server::storage::{STATE_OK, STATE_RESERVE, Storage, StorageAlert};
use pa_server::{Config, Server};
use pa_storage::{FakeFs, NewItem};
use serde_json::{Value, json};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpStream;
use tokio::sync::oneshot;

const KIND: &str = "recording_test";

fn wait_until(mut cond: impl FnMut() -> bool) {
    let deadline = Instant::now() + Duration::from_secs(10);
    while !cond() {
        assert!(Instant::now() < deadline, "timed out");
        std::thread::sleep(Duration::from_millis(5));
    }
}

/// A recorder: writes `bytes_total` in 1000-byte chunks into its tmp
/// folder with checkpoints; while `hold` is set it waits after each chunk.
fn register_writer(queue: &JobQueue, storage: &Storage, hold: Arc<AtomicBool>) {
    let manager = storage.manager().clone();
    queue.register(KIND, move |ctx: &JobContext| {
        let job = ctx.job();
        let target = job.target_storage.clone().unwrap();
        let total = job.bytes_total.unwrap();
        let tmp = manager.job_tmp_dir(&target, job.id).unwrap().join("part");
        let mut file = OpenOptions::new()
            .create(true)
            .append(true)
            .open(&tmp)
            .unwrap();
        let mut done = file.metadata().unwrap().len();
        while done < total {
            let n = (total - done).min(1000);
            file.write_all(&vec![0u8; n as usize]).unwrap();
            done += n;
            ctx.save_checkpoint(&json!({}), done).unwrap();
            while hold.load(Ordering::SeqCst) {
                if ctx.stop_requested() {
                    return RunOutcome::Interrupted;
                }
                std::thread::sleep(Duration::from_millis(2));
            }
        }
        drop(file);
        manager
            .commit_file(&tmp, &NewItem::new(target, "show.ts"), Some(job.id))
            .unwrap();
        RunOutcome::Done(None)
    });
}

fn alerts(rx: &mut tokio::sync::broadcast::Receiver<ServerEvent>) -> Vec<StorageAlert> {
    let mut out = Vec::new();
    while let Ok(event) = rx.try_recv() {
        if let ServerEvent::StorageAlert(a) = event {
            out.push(a);
        }
    }
    out
}

#[test]
fn crossing_the_reserve_pauses_jobs_and_alerts_the_admins() {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.sqlite3");
    let volume = dir.path().join("volume");
    std::fs::create_dir_all(&volume).unwrap();
    let fs = Arc::new(FakeFs::new());
    fs.add_volume(&volume, 10_000);
    let queue = JobQueue::open(&db, QueueConfig::default()).unwrap();
    let events = Events::default();
    let mut rx = events.subscribe();
    let config = StorageConfig {
        targets: vec![StorageTargetConfig {
            id: "rec".into(),
            kind: "recordings".into(),
            path: volume.join("rec"),
            quota_gb: None,
            quota_percent: None,
            reserve_gb: None,
            reserve_percent: Some(20),
        }],
        ..StorageConfig::default()
    };
    let storage = Storage::open(&db, &config, fs.clone(), &queue, &events).unwrap();
    let hold = Arc::new(AtomicBool::new(true));
    register_writer(&queue, &storage, Arc::clone(&hold));
    let id = queue
        .enqueue(
            &NewJob::new(KIND, json!({}))
                .target_storage("rec")
                .bytes_total(3000),
        )
        .unwrap();
    assert_eq!(queue.tick().unwrap(), 1);
    wait_until(|| queue.get(id).unwrap().bytes_done == 1000);

    // Enough space: no alert.
    assert!(storage.check().unwrap().is_empty());
    assert!(alerts(&mut rx).is_empty());

    // Another program fills the disk: 10 000 - 1000 - 7500 < 2000.
    fs.set_external(&volume, 7500);
    let made = storage.check().unwrap();
    assert_eq!(made.len(), 1, "{made:?}");
    let sent = alerts(&mut rx);
    assert_eq!(sent.len(), 1);
    let alert = &sent[0];
    assert_eq!(alert.target_id, "rec");
    assert_eq!(alert.kind, "recordings");
    assert_eq!(alert.state, STATE_RESERVE);
    assert_eq!(alert.paused_jobs, vec![id]);
    assert!(alert.live_paused_jobs.is_empty());
    assert_eq!(alert.reserve, 2000);
    assert_eq!(alert.available, Some(1500));
    wait_until(|| queue.get(id).unwrap().state == JobState::Paused);
    assert_eq!(
        queue.get(id).unwrap().pause_reason,
        Some(PauseReason::Resources)
    );
    // The dashboard shows it short of space and the job waiting.
    let board = storage.dashboard().unwrap();
    assert_eq!(board.targets[0].usage.state, STATE_RESERVE);
    assert_eq!(board.waiting_jobs, vec![id]);
    // Still short, nothing new paused: no second alert.
    assert!(storage.check().unwrap().is_empty());
    assert!(alerts(&mut rx).is_empty());
    // The frame the apps get.
    let frame = serde_json::to_value(ServerEvent::StorageAlert(alert.clone())).unwrap();
    assert_eq!(frame["type"], "storage.alert");
    assert_eq!(frame["state"], "disk_reserve");

    // Space is freed: "ok", and the job continues from its checkpoint.
    fs.set_external(&volume, 0);
    let made = storage.check().unwrap();
    assert_eq!(made.len(), 1);
    assert_eq!(made[0].state, STATE_OK);
    assert!(made[0].paused_jobs.is_empty());
    assert_eq!(alerts(&mut rx).len(), 1);
    hold.store(false, Ordering::SeqCst);
    assert!(queue.run_until_idle(Duration::from_secs(10)).unwrap());
    assert_eq!(queue.get(id).unwrap().state, JobState::Done);
    assert_eq!(
        std::fs::metadata(volume.join("rec/show.ts")).unwrap().len(),
        3000
    );
}

async fn http(addr: SocketAddr, method: &str, path: &str, body: Option<Value>) -> (u16, Value) {
    let body = body.map(|b| b.to_string()).unwrap_or_default();
    let request = format!(
        "{method} {path} HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\
         Content-Type: application/json\r\nContent-Length: {}\r\n\r\n{body}",
        body.len()
    );
    let mut stream = TcpStream::connect(addr).await.unwrap();
    stream.write_all(request.as_bytes()).await.unwrap();
    let mut raw = Vec::new();
    stream.read_to_end(&mut raw).await.unwrap();
    let text = String::from_utf8_lossy(&raw).into_owned();
    let status = text.split(' ').nth(1).unwrap().parse().unwrap();
    let (_, rest) = text.split_once("\r\n\r\n").unwrap();
    (status, serde_json::from_str(rest).unwrap_or(Value::Null))
}

/// Commits a file of `size` bytes into `rec` as `rel` of `group`.
fn add_item(server: &Server, dir: &Path, rel: &str, group: &str, size: usize) -> i64 {
    let src = dir.join(format!("src-{}", rel.replace('/', "_")));
    std::fs::write(&src, vec![1u8; size]).unwrap();
    let mut item = NewItem::new("rec", rel);
    item.group_key = Some(group.to_owned());
    server
        .storage()
        .manager()
        .commit_file(&src, &item, None)
        .unwrap()
        .id
}

/// Waits until the job is done.
async fn job_done(addr: SocketAddr, id: i64) {
    let deadline = Instant::now() + Duration::from_secs(20);
    loop {
        let (code, job) = http(addr, "GET", &format!("/api/v1/jobs/{id}"), None).await;
        assert_eq!(code, 200, "{job}");
        if job["state"] == "done" {
            return;
        }
        assert!(Instant::now() < deadline, "cleanup did not finish: {job}");
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
}

async fn cleanup(addr: SocketAddr) {
    let (code, job) = http(addr, "POST", "/api/v1/storage/cleanup", None).await;
    assert!(code == 201 || code == 200, "{code} {job}");
    assert_eq!(job["type"], "cleanup");
    job_done(addr, job["id"].as_i64().unwrap()).await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn the_admin_api_shows_and_manages_storage() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("disk");
    std::fs::create_dir_all(root.join("downloads")).unwrap();
    let data = dir.path().join("data");
    std::fs::create_dir_all(&data).unwrap();
    let config = Config {
        listen: "127.0.0.1:0".parse().unwrap(),
        tls: TlsConfig {
            enabled: false,
            ..Default::default()
        },
        metadata: MetadataConfig {
            enabled: false,
            ..Default::default()
        },
        trickplay: TrickplayConfig {
            enabled: false,
            ..Default::default()
        },
        folders: FoldersConfig {
            roots: vec![root.clone()],
            ..Default::default()
        },
        storage: StorageConfig {
            cleanup_hours: 0,
            targets: vec![StorageTargetConfig {
                id: "rec".into(),
                kind: "recordings".into(),
                path: root.join("rec"),
                quota_gb: Some(100),
                quota_percent: None,
                reserve_gb: None,
                reserve_percent: Some(1),
            }],
            ..StorageConfig::default()
        },
        ..Config::default()
    };
    let server = Server::bind(&config, &data).await.unwrap();
    let addr = server.local_addr().unwrap();
    let older = add_item(&server, dir.path(), "chan_a/1.ts", "chan_a", 3000);
    let _newer = add_item(&server, dir.path(), "chan_a/2.ts", "chan_a", 2000);
    add_item(&server, dir.path(), "chan_b/1.ts", "chan_b", 1000);
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));

    // No administrator yet: the machine itself administers.
    let (code, board) = http(addr, "GET", "/api/v1/storage", None).await;
    assert_eq!(code, 200, "{board}");
    let rec = &board["targets"][0];
    assert_eq!(rec["id"], "rec");
    assert_eq!(rec["managed"], "config");
    assert_eq!(rec["settings"]["kind"], "recordings");
    assert_eq!(rec["settings"]["quota_bytes"], 100u64 << 30);
    assert_eq!(rec["usage"]["used"], 6000);
    assert_eq!(rec["usage"]["state"], "ok");
    assert_eq!(board["categories"][0]["kind"], "recordings");
    assert_eq!(board["categories"][0]["items"], 3);
    assert_eq!(board["top_groups"][0]["group"], "chan_a");
    assert_eq!(board["top_groups"][0]["bytes"], 5000);
    assert_eq!(board["top_groups"][1]["group"], "chan_b");
    assert_eq!(board["next_deletions_count"], 0);

    // Config targets are read-only; an app adds its own inside the roots.
    let settings =
        json!({"kind": "downloads", "path": root.join("downloads"), "reserve_percent": 2.0});
    let (code, _) = http(
        addr,
        "PUT",
        "/api/v1/storage/targets/rec",
        Some(settings.clone()),
    )
    .await;
    assert_eq!(code, 409);
    let (code, dl) = http(addr, "PUT", "/api/v1/storage/targets/dl", Some(settings)).await;
    assert_eq!(code, 200, "{dl}");
    assert_eq!(dl["managed"], "api");
    assert_eq!(dl["settings"]["kind"], "downloads");
    let outside = json!({"kind": "downloads", "path": data});
    let (code, _) = http(addr, "PUT", "/api/v1/storage/targets/x", Some(outside)).await;
    assert_eq!(code, 403);
    let music = json!({"kind": "music", "path": root.join("downloads")});
    let (code, _) = http(addr, "PUT", "/api/v1/storage/targets/x", Some(music)).await;
    assert_eq!(code, 400);

    // Keep one file per channel: the older file of chan_a goes next.
    let rule = json!({"target_id": "rec", "keep_last": 1});
    let (code, back) = http(addr, "PUT", "/api/v1/storage/retention", Some(rule)).await;
    assert_eq!(code, 200, "{back}");
    assert_eq!(back["keep_favorites"], true);
    let rule = json!({"target_id": "nope", "keep_last": 1});
    let (code, _) = http(addr, "PUT", "/api/v1/storage/retention", Some(rule)).await;
    assert_eq!(code, 404);
    let (_, board) = http(addr, "GET", "/api/v1/storage", None).await;
    assert_eq!(board["next_deletions_count"], 1, "{board}");
    assert_eq!(board["next_deletions_bytes"], 3000);
    assert_eq!(board["next_deletions"][0]["item"]["id"], older);
    assert_eq!(board["next_deletions"][0]["reason"], "keep_last");
    assert_eq!(board["retention"][0]["keep_last"], 1);

    // The cleanup moves it to the trash; it can be restored.
    cleanup(addr).await;
    let (code, trash) = http(addr, "GET", "/api/v1/storage/trash", None).await;
    assert_eq!(code, 200);
    assert_eq!(trash.as_array().unwrap().len(), 1, "{trash}");
    assert_eq!(trash[0]["id"], older);
    assert!(trash[0]["trashed_ms"].is_i64());
    assert!(!root.join("rec/chan_a/1.ts").exists());
    let (code, item) = http(
        addr,
        "POST",
        &format!("/api/v1/storage/trash/{older}/restore"),
        None,
    )
    .await;
    assert_eq!(code, 200, "{item}");
    assert!(item.get("trashed_ms").is_none());
    assert!(root.join("rec/chan_a/1.ts").exists());
    // Not in the trash: cannot be deleted from there.
    let (code, _) = http(
        addr,
        "DELETE",
        &format!("/api/v1/storage/trash/{older}"),
        None,
    )
    .await;
    assert_eq!(code, 404);

    // Trashed again, then deleted for good.
    cleanup(addr).await;
    let (code, _) = http(
        addr,
        "DELETE",
        &format!("/api/v1/storage/trash/{older}"),
        None,
    )
    .await;
    assert_eq!(code, 204);
    let (_, board) = http(addr, "GET", "/api/v1/storage", None).await;
    assert_eq!(board["trash_items"], 0);
    assert_eq!(board["targets"][1]["usage"]["used"], 3000, "{board}");

    // Rules and API targets can be removed; config targets cannot.
    let (code, _) = http(
        addr,
        "DELETE",
        "/api/v1/storage/retention?target_id=rec",
        None,
    )
    .await;
    assert_eq!(code, 204);
    let (code, _) = http(
        addr,
        "DELETE",
        "/api/v1/storage/retention?target_id=rec",
        None,
    )
    .await;
    assert_eq!(code, 404);
    let (code, _) = http(addr, "DELETE", "/api/v1/storage/targets/rec", None).await;
    assert_eq!(code, 409);
    let (code, _) = http(addr, "DELETE", "/api/v1/storage/targets/dl", None).await;
    assert_eq!(code, 204);
    let (code, _) = http(addr, "DELETE", "/api/v1/storage/targets/dl", None).await;
    assert_eq!(code, 404);

    stop.send(()).unwrap();
    task.await.unwrap().unwrap();
}
