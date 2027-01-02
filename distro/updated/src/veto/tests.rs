// SPDX-License-Identifier: MPL-2.0

use std::net::TcpListener;

use tempfile::TempDir;

use super::*;
use crate::log::Format;
use crate::log::tests::Buffer;
use crate::testing::{plain_server, tls_server};

const PATH: &str = "/api/v1/system/activity";

/// Says what `busy` answers in one word: the reason, "free" or "unknown: …".
async fn ask(veto: &dyn Veto) -> String {
    match veto.busy(&CancellationToken::new()).await {
        Ok(None) => "free".into(),
        Ok(Some(reason)) => reason,
        Err(e) => format!("unknown: {e}"),
    }
}

fn media(url: String, cert_file: &Path) -> MediaServer {
    let log = Buffer::default().log(Format::Json);
    MediaServer {
        url,
        cert_file: cert_file.into(),
        timeout: Duration::from_secs(5),
        log,
    }
}

/// Port 1 was never open here. One that was just closed is not sure to be: a
/// program that a test beside this one starts may still hold it.
const NOBODY: &str = "127.0.0.1:1";

fn pem(der: &[u8]) -> String {
    let alphabet = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let text: String = der
        .chunks(3)
        .flat_map(|c| {
            let n = c.iter().fold(0usize, |n, b| n << 8 | usize::from(*b)) << (8 * (3 - c.len()));
            (0..4).map(move |i| {
                if i > c.len() {
                    '='
                } else {
                    char::from(alphabet[n >> (18 - 6 * i) & 63])
                }
            })
        })
        .collect();
    let lines: Vec<&str> = text
        .as_bytes()
        .chunks(64)
        .map(|l| std::str::from_utf8(l).unwrap())
        .collect();
    format!(
        "-----BEGIN CERTIFICATE-----\n{}\n-----END CERTIFICATE-----\n",
        lines.join("\n")
    )
}

/// A certificate as the server would store it.
fn cert(der: &[u8]) -> (TempDir, PathBuf) {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("server.crt");
    fs::write(&path, pem(der)).unwrap();
    (dir, path)
}

fn no_cert() -> PathBuf {
    "/nonexistent/tls/server.crt".into()
}

#[tokio::test]
async fn answers_of_the_media_server() {
    for (status, body, want) in [
        (200, r#"{"busy":false,"sessions":0}"#, "free"),
        (200, r#"{"sessions":2}"#, "2 active session(s)"),
        (
            200,
            r#"{"busy":true,"reason":"transcoding"}"#,
            "transcoding",
        ),
        (
            200,
            r#"{"busy":true,"sessions":1,"reason":null}"#,
            "1 active session(s)",
        ),
        (200, r#"{"busy":null,"sessions":null}"#, "free"),
        (200, r#"{"busy":false} and more"#, "free"),
        (200, r#"{"busy":true,"reason":"a film"} "#, "a film"),
        (200, "null", "free"),
        (200, "[]", "unknown: media activity: "),
        (200, "", "unknown: media activity: "),
        (404, "not found", "free"),
        (503, "", "unknown: media activity: HTTP 503"),
        (200, "{", "unknown: media activity: "),
    ] {
        let srv = plain_server(move |_| (status, body.into())).await;
        let got = ask(&media(srv.url.clone(), &no_cert())).await;
        assert!(
            got.starts_with(want) && (got == want || want.ends_with(' ')),
            "{status} {body}: {got}"
        );
    }
}

#[tokio::test]
async fn a_server_that_does_not_run_is_not_busy() {
    let addr = NOBODY;
    assert_eq!(
        ask(&media(format!("http://{addr}{PATH}"), &no_cert())).await,
        "free"
    );
    // Not installed: no certificate either.
    assert_eq!(
        ask(&media(format!("https://{addr}{PATH}"), &no_cert())).await,
        "free"
    );
    // Stopped: the certificate is there.
    let (_dir, path) = cert(b"any");
    assert_eq!(
        ask(&media(format!("https://{addr}{PATH}"), &path)).await,
        "free"
    );
}

/// It accepts connections (the kernel does) and never answers.
#[tokio::test]
async fn a_server_that_hangs_postpones() {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let addr = listener.local_addr().unwrap();
    let (_dir, path) = cert(b"any");
    for scheme in ["http", "https"] {
        let veto = MediaServer {
            timeout: Duration::from_millis(50),
            ..media(format!("{scheme}://{addr}"), &path)
        };
        assert!(ask(&veto).await.starts_with("unknown: "), "{scheme}");
    }
}

#[tokio::test]
async fn the_certificate_is_pinned() {
    let (srv, der) = tls_server(|path| match path {
        PATH => (
            200,
            br#"{"busy":true,"sessions":1,"reason":"paused: Dune"}"#.to_vec(),
        ),
        _ => (404, Vec::new()),
    })
    .await;
    let url = format!("{}{PATH}", srv.url);
    let (dir, path) = cert(&der);
    assert_eq!(ask(&media(url.clone(), &path)).await, "paused: Dune");
    // A DER file works too.
    let der_file = dir.path().join("server.der");
    fs::write(&der_file, &der).unwrap();
    assert_eq!(ask(&media(url.clone(), &der_file)).await, "paused: Dune");

    // Another certificate in the file: whoever answers is not believed.
    let (_other_server, other) = tls_server(|_| (200, Vec::new())).await;
    let (_dir, path) = cert(&other);
    assert_eq!(
        ask(&media(url.clone(), &path)).await,
        format!("unknown: {PIN_MISMATCH}")
    );
    assert_eq!(srv.hits(), 2, "nothing was asked of it");

    // A file without a certificate.
    let bad = dir.path().join("bad.crt");
    fs::write(
        &bad,
        "-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----\n",
    )
    .unwrap();
    assert!(
        ask(&media(url, &bad))
            .await
            .contains("no CERTIFICATE block")
    );
}

/// TLS is turned off on the server; its old certificate may still be there.
#[tokio::test]
async fn a_server_without_tls_is_asked_over_http() {
    let srv = plain_server(|_| (200, br#"{"busy":true,"reason":"recording"}"#.to_vec())).await;
    let url = format!("{}{PATH}", srv.url.replace("http://", "https://"));
    assert_eq!(ask(&media(url.clone(), &no_cert())).await, "recording");
    let (_dir, path) = cert(b"old");
    assert_eq!(ask(&media(url, &path)).await, "recording");
}

struct Says(Result<Option<String>, String>);

#[async_trait]
impl Veto for Says {
    async fn busy(&self, _: &CancellationToken) -> Result<Option<String>, String> {
        self.0.clone()
    }
}

#[tokio::test]
async fn all_of_them_are_asked() {
    let all = |list: Vec<Says>| {
        All(list
            .into_iter()
            .map(|s| Box::new(s) as Box<dyn Veto>)
            .collect())
    };
    let (free, busy, unknown) = (
        || Says(Ok(None)),
        || Says(Ok(Some("x".into()))),
        || Says(Err("no answer".into())),
    );
    assert_eq!(ask(&all(vec![])).await, "free");
    assert_eq!(ask(&all(vec![free(), free()])).await, "free");
    assert_eq!(ask(&all(vec![free(), busy()])).await, "x");
    assert_eq!(
        ask(&all(vec![unknown(), free()])).await,
        "unknown: no answer"
    );
}

#[tokio::test]
async fn pools() {
    for (command, want) in [
        (&["sh", "-c", ""][..], "free"),
        (
            &["sh", "-c", "echo pool mirror: rebuilding"],
            "pool mirror: rebuilding",
        ),
        (
            &["sh", "-c", "exit 1"],
            "unknown: the state of the pools is not known: exit status 1",
        ),
        (&["/nonexistent/alpha-notify", "busy"], "free"),
    ] {
        let command = command.iter().map(|s| s.to_string()).collect();
        assert_eq!(ask(&Pools { command }).await, want);
    }
}

#[tokio::test]
async fn local_session() {
    const PCM: &str = "asound/card0/pcm3p/sub0/status";
    for (name, files, want) in [
        (
            "idle TV mode",
            &[(PCM, "closed\n"), ("812/comm", "kinolune\n")][..],
            "free",
        ),
        ("no sound card", &[("812/comm", "kinolune\n")], "free"),
        (
            "a film",
            &[
                (PCM, "state: RUNNING\nowner_pid   : 900\n"),
                ("812/comm", "kinolune\n"),
            ],
            "sound is playing",
        ),
        (
            "a microphone only",
            &[("asound/card0/pcm0c/sub0/status", "state: RUNNING\n")],
            "free",
        ),
        (
            "the desktop",
            &[(PCM, "closed\n"), ("77/comm", "plasmashell\n")],
            "the desktop is open",
        ),
    ] {
        let dir = tempfile::tempdir().unwrap();
        for (file, text) in files {
            let path = dir.path().join(file);
            fs::create_dir_all(path.parent().unwrap()).unwrap();
            fs::write(path, text).unwrap();
        }
        assert_eq!(
            ask(&LocalSession {
                proc: dir.path().into()
            })
            .await,
            want,
            "{name}"
        );
    }
}
