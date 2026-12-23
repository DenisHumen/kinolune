// SPDX-License-Identifier: MPL-2.0
//! SRV-016: Twitch jobs on the server (feature `twitch`, full builds).
//!
//! Done-when: the server starts recording by itself within 2 minutes of a
//! broadcast start. A made-up Twitch (`pa_twitch_live::demo::FakeTwitch`:
//! Helix and an EventSub WebSocket) drives the server's live monitor; a
//! rule of the household covers the channel; the broadcast starts; a
//! `twitch_live_record` job appears on the server's queue (the recorder
//! itself is TWI-018's, tested in `pa-twitch-archive`).
#![cfg(feature = "twitch")]

use std::net::SocketAddr;
use std::sync::Arc;
use std::time::{Duration, Instant};

use pa_library::twitch::{self as lib, RecordRule};
use pa_server::config::{MetadataConfig, TlsConfig, TrickplayConfig, TwitchConfig};
use pa_server::twitch::engine::Pipeline;
use pa_server::{Config, Server};
use pa_twitch_archive::ArchiveError;
use pa_twitch_archive::live::{LiveSource, LiveStream, TWITCH_LIVE_RECORD};
use pa_twitch_live::demo::{FAKE_EVENTSUB_URL, FakeTwitch};
use serde_json::Value;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpStream;
use tokio::sync::oneshot;

/// Made-up channel.
const CHANNEL: &str = "81000001";

/// Recording allowed; no media (the job only has to be queued).
struct Allowed;

impl LiveSource for Allowed {
    fn check_allowed(&self) -> Result<(), ArchiveError> {
        Ok(())
    }
    fn stream(&self, _: &str) -> Result<Option<LiveStream>, ArchiveError> {
        Ok(None)
    }
    fn master_playlist(
        &self,
        _: &str,
    ) -> Result<Option<pa_twitch::playback::MasterPlaylist>, ArchiveError> {
        Ok(None)
    }
    fn get(&self, _: &str) -> Result<pa_twitch::HttpResponse, ArchiveError> {
        Err(ArchiveError::fatal("offline", "no network in tests"))
    }
}

async fn http(addr: SocketAddr, method: &str, path: &str, body: &str) -> (u16, Value) {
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

fn config(data: &std::path::Path) -> Config {
    Config {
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
        twitch: TwitchConfig {
            client_id: Some("testclientid0".into()),
            recordings_dir: Some(data.join("recordings")),
            ..TwitchConfig::default()
        },
        ..Config::default()
    }
}

fn add_rule(data: &std::path::Path) {
    let conn = pa_library::open(data.join(pa_server::config::LIBRARY_FILE)).unwrap();
    lib::upsert_record_rule(
        &conn,
        &RecordRule {
            profile_id: pa_library::profiles::DEFAULT_PROFILE,
            user_id: CHANNEL.into(),
            quality: "best".into(),
            with_chat: false,
            retention_days: Some(14),
            keep_last_n: Some(10),
            categories: None,
            replace_with_vod: false,
            enabled: true,
        },
        1,
    )
    .unwrap();
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn the_server_starts_recording_within_two_minutes_of_a_broadcast_start() {
    let dir = tempfile::tempdir().unwrap();
    let data = dir.path().join("data");
    std::fs::create_dir_all(&data).unwrap();
    let server = Server::bind(&config(&data), &data).await.unwrap();
    let addr = server.local_addr().unwrap();
    let queue = server.jobs().queue().clone();
    let twitch = server.twitch().clone();
    let engine = Arc::clone(
        twitch
            .engine()
            .expect("a full build with an application id"),
    );
    add_rule(&data);
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));

    // Not signed in yet: available, nothing watched, rules need a sign-in.
    let (code, status) = http(addr, "GET", "/api/v1/twitch", "").await;
    assert_eq!(code, 200, "{status}");
    assert_eq!(status["available"], true);
    assert_eq!(status["signed_in"], false);
    assert_eq!(status["monitoring"], false);
    let (code, body) = http(addr, "PUT", "/api/v1/twitch/rules/somebody", "{}").await;
    assert_eq!(code, 409, "{body}");
    let (code, rules) = http(addr, "GET", "/api/v1/twitch/rules", "").await;
    assert_eq!(code, 200, "{rules}");
    assert_eq!(rules[0]["user_id"], CHANNEL);
    assert!(!rules.to_string().contains("token"), "{rules}");

    // The made-up Twitch: Helix and EventSub.
    let fake = FakeTwitch::new(Arc::new(pa_twitch::SystemClock));
    fake.add_channel(CHANNEL, "somebody", "Somebody");
    engine
        .run_with(Pipeline {
            api: Arc::new(fake.clone()),
            connector: Some(Arc::new(fake.clone())),
            source: Arc::new(Allowed),
            eventsub_url: Some(FAKE_EVENTSUB_URL.to_owned()),
        })
        .await;
    let (_, status) = http(addr, "GET", "/api/v1/twitch", "").await;
    assert_eq!(status["monitoring"], true, "{status}");
    assert_eq!(status["watched_channels"], 1, "{status}");
    assert_eq!(status["recording_allowed"], true, "{status}");

    // Let the monitor subscribe, then the broadcast starts.
    tokio::time::sleep(Duration::from_secs(2)).await;
    let started = Instant::now();
    fake.go_live(CHANNEL, "Test broadcast");
    let recording = loop {
        let jobs = queue.list(&[]).unwrap();
        if let Some(job) = jobs
            .into_iter()
            .find(|j| j.kind == TWITCH_LIVE_RECORD && j.params["user_id"] == CHANNEL)
        {
            break job;
        }
        assert!(
            started.elapsed() < Duration::from_secs(120),
            "no recording within 2 minutes"
        );
        tokio::time::sleep(Duration::from_millis(100)).await;
    };
    let took = started.elapsed();
    eprintln!("recording queued {took:?} after the broadcast started");
    assert_eq!(recording.target_storage.as_deref(), Some("twitch_live"));
    let (_, status) = http(addr, "GET", "/api/v1/twitch", "").await;
    assert_eq!(status["recordings_started"], 1, "{status}");

    // The recordings are a library of personal videos: a finished one shows
    // up by itself.
    let file = data.join("recordings/somebody [7001]/2026/Test broadcast [s1]");
    std::fs::create_dir_all(&file).unwrap();
    std::fs::write(file.join("Test broadcast [s1].mkv"), b"not a real video").unwrap();
    let library = loop {
        let (_, list) = http(addr, "GET", "/api/v1/libraries/status", "").await;
        let found = list["libraries"]
            .as_array()
            .and_then(|l| l.iter().find(|l| l["name"] == "Twitch").cloned());
        if let Some(l) = found.filter(|l| l["files"] == 1) {
            break l;
        }
        assert!(
            started.elapsed() < Duration::from_secs(60),
            "the recording is not in the library: {list}"
        );
        tokio::time::sleep(Duration::from_millis(200)).await;
    };
    assert_eq!(library["content"], "personal", "{library}");
    // Removed by the owner, it stays removed.
    let path = format!("/api/v1/libraries/{}", library["id"]);
    let (code, body) = http(addr, "DELETE", &path, "").await;
    assert!((200..300).contains(&code), "{code} {body}");
    engine.rules_changed().await;
    let (_, list) = http(addr, "GET", "/api/v1/libraries/status", "").await;
    assert!(!list.to_string().contains("\"Twitch\""), "{list}");

    // Removing the rule leaves nothing to watch.
    let (code, _) = http(
        addr,
        "DELETE",
        &format!("/api/v1/twitch/rules/{CHANNEL}"),
        "",
    )
    .await;
    assert_eq!(code, 204);
    let (_, status) = http(addr, "GET", "/api/v1/twitch", "").await;
    assert_eq!(status["watched_channels"], 0, "{status}");

    let _ = stop.send(());
    task.await.unwrap().unwrap();
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn without_an_application_id_twitch_is_not_available() {
    let dir = tempfile::tempdir().unwrap();
    let data = dir.path().join("data");
    std::fs::create_dir_all(&data).unwrap();
    let mut config = config(&data);
    config.twitch.client_id = None;
    let server = Server::bind(&config, &data).await.unwrap();
    let status = server.twitch().status();
    // A release build may carry an id from KINOLUNE_TWITCH_CLIENT_ID.
    if option_env!("KINOLUNE_TWITCH_CLIENT_ID").is_none() {
        assert!(!status.available);
        assert_eq!(status.unavailable_reason.as_deref(), Some("no_client_id"));
    }
}
