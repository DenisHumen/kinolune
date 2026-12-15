// SPDX-License-Identifier: MPL-2.0
//! BUG-046, end to end on a real server: the setup code proves the server's
//! certificate before the app sends anything secret.
//!
//! A man in the middle on the LAN presents its own certificate (and would
//! announce its fingerprint in TXT `fp` as well), terminates TLS and relays
//! everything to the real server. The app pins the certificate it sees —
//! the impostor's — and asks for the proof: the real server proves the code
//! for its own certificate, which does not match, so the app stops before
//! the code, the name or the password leave the device. Directly, with the
//! right code, the setup goes through; with a wrong code it stops the same
//! way, without a request to `/auth/setup`.

use std::net::SocketAddr;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use pa_remote::{Client, Config as ClientConfig, Error, Fingerprint, Trust};
use pa_server::{Config, Server};
use rustls::pki_types::{CertificateDer, PrivateKeyDer, ServerName};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::oneshot;
use tokio_rustls::{TlsAcceptor, TlsConnector};

const PASSWORD: &str = "a long home password";

/// A TLS man in the middle in front of `server`: its own certificate to
/// the app, the real one behind; records the plaintext the app sent.
async fn man_in_the_middle(
    server: SocketAddr,
    pin: Fingerprint,
) -> (SocketAddr, Fingerprint, Arc<Mutex<Vec<u8>>>) {
    let pair = rcgen::KeyPair::generate().unwrap();
    let cert = rcgen::CertificateParams::new(vec!["localhost".to_owned()])
        .unwrap()
        .self_signed(&pair)
        .unwrap();
    let own = Fingerprint::of_der(cert.der());
    let provider = Arc::new(ring_provider());
    let config = rustls::ServerConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()
        .unwrap()
        .with_no_client_auth()
        .with_single_cert(
            vec![CertificateDer::from(cert.der().to_vec())],
            PrivateKeyDer::try_from(pair.serialize_der()).unwrap(),
        )
        .unwrap();
    let acceptor = TlsAcceptor::from(Arc::new(config));
    let upstream = TlsConnector::from(Arc::new(
        pa_discovery::PinnedVerifier::client_config(pin).unwrap(),
    ));
    let seen = Arc::new(Mutex::new(Vec::new()));
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let log = Arc::clone(&seen);
    tokio::spawn(async move {
        while let Ok((tcp, _)) = listener.accept().await {
            let (acceptor, upstream, log) = (acceptor.clone(), upstream.clone(), Arc::clone(&log));
            tokio::spawn(async move {
                let Ok(app) = acceptor.accept(tcp).await else {
                    return;
                };
                let tcp = TcpStream::connect(server).await.unwrap();
                let name = ServerName::try_from("localhost").unwrap();
                let real = upstream.connect(name, tcp).await.unwrap();
                let (mut app_rx, mut app_tx) = tokio::io::split(app);
                let (mut real_rx, mut real_tx) = tokio::io::split(real);
                let up = async {
                    let mut buf = vec![0u8; 16 * 1024];
                    loop {
                        let n = match app_rx.read(&mut buf).await {
                            Ok(0) | Err(_) => break,
                            Ok(n) => n,
                        };
                        log.lock().unwrap().extend_from_slice(&buf[..n]);
                        if real_tx.write_all(&buf[..n]).await.is_err() {
                            break;
                        }
                    }
                    let _ = real_tx.shutdown().await;
                };
                let down = async {
                    let _ = tokio::io::copy(&mut real_rx, &mut app_tx).await;
                    let _ = app_tx.shutdown().await;
                };
                tokio::join!(up, down);
            });
        }
    });
    (addr, own, seen)
}

fn contains(haystack: &[u8], needle: &str) -> bool {
    haystack
        .windows(needle.len())
        .any(|w| w.eq_ignore_ascii_case(needle.as_bytes()))
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn the_setup_code_unmasks_a_man_in_the_middle() {
    let tmp = tempfile::tempdir().unwrap();
    let config = Config {
        listen: "127.0.0.1:0".parse().unwrap(),
        metadata: pa_server::config::MetadataConfig {
            enabled: false,
            ..Default::default()
        },
        ..Config::default()
    };
    let server = Server::bind(&config, tmp.path()).await.unwrap();
    let pin = server.fingerprint().expect("TLS is on by default");
    let addr = server.local_addr().unwrap();
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));
    let code = std::fs::read_to_string(tmp.path().join("setup-code.txt"))
        .unwrap()
        .trim()
        .to_owned();
    let (mitm, impostor, seen) = man_in_the_middle(addr, pin).await;
    let direct = format!("https://{addr}");
    let relayed = format!("https://{mitm}");

    tokio::task::spawn_blocking(move || {
        let not_set_up = || {
            pa_remote::probe(&direct, Duration::from_secs(5))
                .unwrap()
                .health
                .setup_required
        };
        // What the app sees through the relay: a Kinolune server waiting
        // for setup, with the impostor's certificate.
        let probe = pa_remote::probe(&relayed, Duration::from_secs(5)).unwrap();
        assert!(probe.health.setup_required);
        assert_eq!(probe.fingerprint, Some(impostor));
        assert_ne!(impostor, pin);

        // 1. Through the man in the middle: refused before anything secret.
        let app =
            Client::new(&ClientConfig::new(&relayed, Trust::Pinned(impostor)).unwrap()).unwrap();
        let err = app.setup("Owner", PASSWORD, Some(&code)).unwrap_err();
        assert!(matches!(err, Error::Untrusted(_)), "{err:?}");
        {
            let seen = seen.lock().unwrap();
            assert!(
                contains(&seen, "/api/v1/auth/setup/proof"),
                "the proof was asked"
            );
            assert!(!contains(&seen, &code), "the setup code never left the app");
            assert!(!contains(&seen, PASSWORD), "nor the password");
            assert!(!contains(&seen, "\"Owner\""), "nor the name");
        }
        assert!(not_set_up(), "the impostor could not set the server up");

        // 2. Directly with a wrong code: the same refusal, still not set up.
        let app = Client::new(&ClientConfig::new(&direct, Trust::Pinned(pin)).unwrap()).unwrap();
        let err = app
            .setup("Owner", PASSWORD, Some("AAAA-AAAA-AAAA-AAAA"))
            .unwrap_err();
        assert!(matches!(err, Error::Untrusted(_)), "{err:?}");
        assert!(not_set_up());

        // 3. Directly with the right code, typed sloppily: set up.
        let sloppy = code.to_lowercase().replace('-', " ");
        app.setup("Owner", PASSWORD, Some(&sloppy)).unwrap();
        assert!(!not_set_up());

        // 4. Set up: no more proofs (409), so no further setups either.
        let late = Client::new(&ClientConfig::new(&direct, Trust::Pinned(pin)).unwrap()).unwrap();
        assert!(matches!(
            late.setup("Mallory", PASSWORD, Some(&code)),
            Err(Error::Status(409, _))
        ));
    })
    .await
    .unwrap();

    let _ = stop.send(());
    task.await.unwrap().unwrap();
}

/// BUG-116: rustls deprecated its ring provider (no post-quantum key
/// exchange); kept on purpose until aws-lc-rs builds on every platform
/// (ADR «TLS: ring до перехода на aws-lc-rs»).
#[allow(deprecated)]
fn ring_provider() -> rustls::crypto::CryptoProvider {
    rustls::crypto::ring::default_provider()
}
