// SPDX-License-Identifier: MPL-2.0
//! SRV-011 end to end: the app's client (`pa-remote`) queues a library scan
//! on a real server over HTTPS with the pinned certificate and follows its
//! progress live on the event stream; job control and who sees what.

use std::path::Path;
use std::sync::Arc;
use std::time::Duration;

use pa_remote::{Client, Config as ClientConfig, Error, Event, EventStream, Job, JobAction, Trust};
use pa_server::{Config, Server};
use tokio::sync::oneshot;

const ADMIN_PASSWORD: &str = "correct horse battery";
const MEMBER_PASSWORD: &str = "kira's own password";

fn media(root: &Path, rel: &str, seed: u8) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..200_000u32)
        .map(|i| (i as u8).wrapping_mul(31).wrapping_add(seed))
        .collect();
    std::fs::write(path, data).unwrap();
}

/// Runs blocking client code off the async workers.
async fn blocking<T: Send + 'static>(f: impl FnOnce() -> T + Send + 'static) -> T {
    tokio::task::spawn_blocking(f).await.unwrap()
}

/// The next event that is not `job.progress` noise, failing after 30 s.
fn next(stream: &mut EventStream) -> Event {
    stream
        .next_event()
        .expect("event stream works")
        .expect("event stream is open")
}

/// Events up to and including the `job.done` of `id`.
fn until_done(stream: &mut EventStream, id: i64) -> Vec<Event> {
    let mut seen = Vec::new();
    loop {
        let event = next(stream);
        let done = matches!(&event, Event::JobDone { job, .. } if job.id == id);
        seen.push(event);
        if done {
            return seen;
        }
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn the_app_client_runs_a_scan_and_sees_live_progress() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    media(&root, "Movies/Dune (2021)/Dune.2021.2160p.mkv", 1);
    media(&root, "Movies/The Matrix 1999.mkv", 2);
    media(&root, "Movies/Arrival (2016)/Arrival.2016.mkv", 3);
    media(&root, "Shows/Dark/Season 1/Dark.S01E01.Secrets.mkv", 4);
    media(&root, "Shows/Dark/Season 1/Dark.S01E02.Lies.mkv", 5);
    let data = tmp.path().join("data");
    std::fs::create_dir_all(&data).unwrap();

    // HTTPS with the server's own certificate (the default); one library,
    // not scanned yet.
    let config = Config {
        listen: "127.0.0.1:0".parse().unwrap(),
        ..Config::default()
    };
    let server = Server::bind(&config, &data).await.unwrap();
    let pin = server.fingerprint().expect("TLS is on by default");
    let server_id = server.server_id().to_owned();
    let catalog = server.media().catalog().clone();
    let media_root = root.clone();
    let library = blocking(move || {
        catalog
            .add_source(None, "local", "Films", media_root.to_str().unwrap(), None)
            .unwrap()
            .id
    })
    .await;
    // Scans wait until the test lets them run (control of pending jobs).
    let queue = server.jobs().queue().clone();
    queue.set_limit(pa_jobs::kinds::LIBRARY_SCAN, 0);
    let addr = server.local_addr().unwrap();
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));
    setup_accounts(addr, pin).await;
    let address = format!("https://{addr}");

    let a = address.clone();
    blocking(move || {
        let admin = Client::new(&ClientConfig::new(&a, Trust::Pinned(pin)).unwrap()).unwrap();
        admin.login("Admin", ADMIN_PASSWORD).unwrap();
        let member = Client::new(&ClientConfig::new(&a, Trust::Pinned(pin)).unwrap()).unwrap();
        member.login("Kira", MEMBER_PASSWORD).unwrap();

        // The stream opens with hello: who the server is, what we get.
        let mut events = admin.events().unwrap();
        events.set_read_timeout(Some(Duration::from_secs(30))).unwrap();
        match next(&mut events) {
            Event::Hello {
                server_id: id,
                api,
                admin,
            } => {
                assert_eq!(id, server_id);
                assert_eq!(api.major, 1);
                assert!(api.minor >= 3);
                assert!(admin);
            }
            other => panic!("expected hello, got {other:?}"),
        }
        let mut members = member.events().unwrap();
        members
            .set_read_timeout(Some(Duration::from_secs(30)))
            .unwrap();
        assert!(matches!(
            next(&mut members),
            Event::Hello { admin: false, .. }
        ));

        // Validation and rights.
        assert!(matches!(
            admin.create_job("transcode_everything", serde_json::json!({})),
            Err(Error::Status(400, _))
        ));
        assert!(matches!(
            admin.scan_library(Some(9_999)),
            Err(Error::NotFound(_))
        ));
        assert!(matches!(
            member.scan_library(Some(library)),
            Err(Error::Forbidden(_))
        ));
        assert!(matches!(member.jobs(&[]), Err(Error::Forbidden(_))));

        // A pending job can be paused, resumed and cancelled.
        let job = admin.scan_library(None).unwrap();
        assert_eq!(job.kind, "library_scan");
        assert!(!job.is_finished());
        let paused = admin.control_job(job.id, JobAction::Pause).unwrap();
        assert_eq!(paused.state, "paused");
        assert_eq!(paused.pause_reason.as_deref(), Some("user"));
        let resumed = admin.control_job(job.id, JobAction::Resume).unwrap();
        assert_ne!(resumed.state, "paused");
        let cancelled = admin.control_job(job.id, JobAction::Cancel).unwrap();
        assert_eq!(cancelled.state, "cancelled");
        assert!(matches!(
            admin.control_job(job.id, JobAction::Pause),
            Err(Error::Status(409, _))
        ));
        let seen = until_done(&mut events, job.id);
        assert!(matches!(&seen[0], Event::JobAdded { job: j } if j.id == job.id));
        assert!(seen.iter().any(
            |e| matches!(e, Event::JobState { job: j, .. } if j.id == job.id && j.state == "paused")
        ));
        match seen.last().unwrap() {
            Event::JobDone { job: j, .. } => assert_eq!(j.state, "cancelled"),
            other => panic!("{other:?}"),
        }
        // A finished job can be deleted; the stream says so.
        admin.delete_job(job.id).unwrap();
        assert!(matches!(admin.job(job.id), Err(Error::NotFound(_))));
        assert!(matches!(next(&mut events), Event::JobRemoved { id } if id == job.id));
        // Members saw none of it.
        members
            .set_read_timeout(Some(Duration::from_millis(300)))
            .unwrap();
        assert!(matches!(
            members.next_event(),
            Err(Error::Network(m)) if m.contains("in time")
        ));
        members
            .set_read_timeout(Some(Duration::from_secs(30)))
            .unwrap();

        // The real thing: scan the library and watch it live.
        let (job, new) = admin
            .create_job("library_scan", serde_json::json!({"library_id": library}))
            .unwrap();
        assert!(new);
        // Asking again returns the same pending job.
        let (again, new) = admin
            .create_job("library_scan", serde_json::json!({"library_id": library}))
            .unwrap();
        assert!(!new);
        assert_eq!(again.id, job.id);
        let pending: Vec<Job> = admin.jobs(&["queued", "waiting_resources"]).unwrap();
        assert_eq!(pending.iter().map(|j| j.id).collect::<Vec<_>>(), [job.id]);
        queue.set_limit(pa_jobs::kinds::LIBRARY_SCAN, 1);

        let seen = until_done(&mut events, job.id);
        assert!(seen.iter().any(
            |e| matches!(e, Event::JobState { job: j, .. } if j.id == job.id && j.state == "running")
        ));
        let progress: Vec<f64> = seen
            .iter()
            .filter_map(|e| match e {
                Event::JobProgress { id, progress, .. } if *id == job.id => *progress,
                _ => None,
            })
            .collect();
        assert!(!progress.is_empty(), "job.progress: {seen:?}");
        assert!(progress.windows(2).all(|w| w[0] <= w[1]), "{progress:?}");
        assert_eq!(*progress.last().unwrap(), 1.0);
        let scans: Vec<_> = seen
            .iter()
            .filter_map(|e| match e {
                Event::ScanProgress {
                    job_id,
                    library_id,
                    step,
                    files_found,
                    ..
                } if *job_id == job.id => Some((*library_id, step.clone(), *files_found)),
                _ => None,
            })
            .collect();
        assert!(!scans.is_empty(), "scan.progress: {seen:?}");
        assert!(scans.iter().any(|(l, _, _)| *l == Some(library)));
        assert!(scans.iter().any(|(_, _, files)| *files == 5), "{scans:?}");
        assert!(seen.iter().any(|e| matches!(
            e,
            Event::LibraryUpdated { library_ids, .. } if library_ids == &[library]
        )));
        let Event::JobDone { job: done, from } = seen.last().unwrap() else {
            unreachable!()
        };
        assert_eq!(done.state, "done");
        assert_eq!(from.as_deref(), Some("running"));
        assert_eq!(done.result.as_ref().unwrap()["files"], 5);
        assert_eq!(admin.job(job.id).unwrap().progress, Some(1.0));

        // The library is there for everybody.
        let libraries = member.libraries().unwrap();
        assert_eq!(libraries[0].movies, 3);
        // Members get library.updated and nothing about jobs.
        match next(&mut members) {
            Event::LibraryUpdated { library_ids, .. } => assert_eq!(library_ids, [library]),
            other => panic!("a member got {other:?}"),
        }
        // A finished job cannot be cancelled; retry is for failed ones.
        assert!(matches!(
            admin.control_job(job.id, JobAction::Cancel),
            Err(Error::Status(409, _))
        ));
        assert!(matches!(
            admin.control_job(job.id, JobAction::Retry),
            Err(Error::Status(409, _))
        ));
        events.close();
        members.close();
    })
    .await;

    // Without a token the stream is refused.
    let a = address.clone();
    blocking(move || {
        let anonymous = Client::new(&ClientConfig::new(&a, Trust::Pinned(pin)).unwrap()).unwrap();
        assert!(matches!(anonymous.events(), Err(Error::Unauthorized(_))));
    })
    .await;

    stop.send(()).unwrap();
    task.await.unwrap().unwrap();
}

/// Jobs survive a restart: a scan queued before a stop runs after the next
/// start, and the libraries of the config are scanned as jobs.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn jobs_survive_a_restart() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    media(&root, "Movies/Arrival (2016)/Arrival.2016.mkv", 9);
    let data = tmp.path().join("data");
    std::fs::create_dir_all(&data).unwrap();
    let config = Config {
        listen: "127.0.0.1:0".parse().unwrap(),
        tls: pa_server::config::TlsConfig {
            enabled: false,
            ..Default::default()
        },
        ..Config::default()
    };

    // First run: the scan is queued but may not start.
    let server = Server::bind(&config, &data).await.unwrap();
    let catalog = server.media().catalog().clone();
    let media_root = root.clone();
    let library = blocking(move || {
        catalog
            .add_source(None, "local", "Films", media_root.to_str().unwrap(), None)
            .unwrap()
            .id
    })
    .await;
    let queue = server.jobs().queue().clone();
    queue.set_limit(pa_jobs::kinds::LIBRARY_SCAN, 0);
    let jobs = server.jobs().clone();
    let (id, new) = blocking(move || {
        let (job, new) = jobs
            .submit(&pa_jobs::NewJob::new(
                pa_jobs::kinds::LIBRARY_SCAN,
                serde_json::json!({"library_id": library}),
            ))
            .unwrap();
        (job.id, new)
    })
    .await;
    assert!(new);
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));
    tokio::time::sleep(Duration::from_millis(200)).await;
    stop.send(()).unwrap();
    task.await.unwrap().unwrap();
    drop(queue);

    // Second run: it runs to the end.
    let server = Server::bind(&config, &data).await.unwrap();
    let mut events = server.events().subscribe();
    let jobs = server.jobs().clone();
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));
    let done = tokio::time::timeout(Duration::from_secs(30), async {
        loop {
            if let Ok(pa_server::events::ServerEvent::JobDone(changed)) = events.recv().await
                && changed.job.id == id
            {
                return changed.job;
            }
        }
    })
    .await
    .expect("the scan ran after the restart");
    assert_eq!(done.state, "done");
    let job = blocking(move || jobs.queue().get(id).unwrap()).await;
    assert_eq!(job.state, pa_jobs::JobState::Done);
    stop.send(()).unwrap();
    task.await.unwrap().unwrap();
}

async fn setup_accounts(addr: std::net::SocketAddr, pin: pa_remote::Fingerprint) {
    let address = format!("https://{addr}");
    blocking(move || {
        let http = pinned_caller(&address, pin);
        let tokens = http(
            "POST",
            "/api/v1/auth/setup",
            None,
            &format!(r#"{{"name":"Admin","password":"{ADMIN_PASSWORD}"}}"#),
        );
        let admin = tokens["tokens"]["access_token"]
            .as_str()
            .unwrap()
            .to_owned();
        http(
            "POST",
            "/api/v1/users",
            Some(&admin),
            &format!(r#"{{"name":"Kira","password":"{MEMBER_PASSWORD}"}}"#),
        );
    })
    .await;
}

/// A tiny pinned HTTPS JSON caller for the setup calls.
fn pinned_caller(
    address: &str,
    pin: pa_remote::Fingerprint,
) -> impl Fn(&str, &str, Option<&str>, &str) -> serde_json::Value {
    use std::io::{Read, Write};
    let address = address.to_owned();
    move |method, path, token, body| {
        let host = address.trim_start_matches("https://").to_owned();
        let config = pa_discovery::PinnedVerifier::client_config(pin).unwrap();
        let name = rustls::pki_types::ServerName::try_from("localhost").unwrap();
        let mut conn = rustls::ClientConnection::new(Arc::new(config), name).unwrap();
        let mut tcp = std::net::TcpStream::connect(&host).unwrap();
        let mut tls = rustls::Stream::new(&mut conn, &mut tcp);
        let auth = token
            .map(|t| format!("Authorization: Bearer {t}\r\n"))
            .unwrap_or_default();
        write!(
            tls,
            "{method} {path} HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n{auth}\
             Content-Type: application/json\r\nContent-Length: {}\r\n\r\n{body}",
            body.len()
        )
        .unwrap();
        let mut raw = Vec::new();
        let _ = tls.read_to_end(&mut raw);
        let text = String::from_utf8_lossy(&raw);
        let status: u16 = text.split(' ').nth(1).unwrap().parse().unwrap();
        assert!((200..300).contains(&status), "{text}");
        let json = text.split_once("\r\n\r\n").unwrap().1;
        serde_json::from_str(json).unwrap_or(serde_json::Value::Null)
    }
}
