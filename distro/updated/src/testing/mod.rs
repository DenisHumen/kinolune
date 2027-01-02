// SPDX-License-Identifier: MPL-2.0

//! What the tests of several modules share.

pub mod fakebootc;

use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};

use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};
use tokio::net::TcpListener;
use tokio_rustls::TlsAcceptor;
use tokio_rustls::rustls::ServerConfig;
use tokio_rustls::rustls::pki_types::{PrivateKeyDer, PrivatePkcs8KeyDer};

/// Writes a shell script and returns its path. Another process writes it: a
/// program that a test beside this one starts would inherit the open file, and
/// the kernel does not run a file that somebody writes ("text file busy").
pub fn script(dir: &Path, name: &str, body: &str) -> PathBuf {
    let path = dir.join(name);
    let write = r#"printf '#!/bin/sh\n%s' "$2" > "$1" && chmod 755 "$1""#;
    let status = Command::new("sh")
        .args(["-c", write, "sh"])
        .arg(&path)
        .arg(body)
        .status();
    assert!(status.unwrap().success());
    path
}

/// An HTTP server on this machine; it ends with the test.
pub struct HttpServer {
    pub url: String,
    hits: Arc<AtomicUsize>,
}

impl HttpServer {
    /// How many requests came.
    pub fn hits(&self) -> usize {
        self.hits.load(Ordering::SeqCst)
    }
}

/// Answers a path with a status and a body.
pub trait Handler: Fn(&str) -> (u16, Vec<u8>) + Send + Sync + 'static {}
impl<F: Fn(&str) -> (u16, Vec<u8>) + Send + Sync + 'static> Handler for F {}

pub async fn plain_server(handler: impl Handler) -> HttpServer {
    server(handler, None).await
}

/// The same over TLS; also returns its certificate (DER), made by itself like
/// the one of the media server.
pub async fn tls_server(handler: impl Handler) -> (HttpServer, Vec<u8>) {
    let made = rcgen::generate_simple_self_signed(["alpha-media".to_owned()]).unwrap();
    let key = PrivateKeyDer::Pkcs8(PrivatePkcs8KeyDer::from(made.signing_key.serialize_der()));
    let provider = Arc::new(crate::http::ring_provider());
    let config = ServerConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()
        .unwrap()
        .with_no_client_auth()
        .with_single_cert(vec![made.cert.der().clone()], key)
        .unwrap();
    (
        server(handler, Some(TlsAcceptor::from(Arc::new(config)))).await,
        made.cert.der().to_vec(),
    )
}

async fn server(handler: impl Handler, tls: Option<TlsAcceptor>) -> HttpServer {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let scheme = if tls.is_some() { "https" } else { "http" };
    let url = format!("{scheme}://{}", listener.local_addr().unwrap());
    let hits = Arc::new(AtomicUsize::new(0));
    let (handler, counter) = (Arc::new(handler), hits.clone());
    tokio::spawn(async move {
        while let Ok((stream, _)) = listener.accept().await {
            let (handler, hits, tls) = (handler.clone(), counter.clone(), tls.clone());
            tokio::spawn(async move {
                match tls {
                    Some(tls) => {
                        if let Ok(stream) = tls.accept(stream).await {
                            answer(stream, handler.as_ref(), &hits).await;
                        }
                    }
                    None => answer(stream, handler.as_ref(), &hits).await,
                }
            });
        }
    });
    HttpServer { url, hits }
}

async fn answer(
    mut stream: impl AsyncRead + AsyncWrite + Unpin,
    handler: &impl Handler,
    hits: &AtomicUsize,
) {
    let mut head = Vec::new();
    let mut byte = [0];
    while !head.ends_with(b"\r\n\r\n") {
        match stream.read(&mut byte).await {
            // A TLS hello at a plain server: nginx and Go answer it with 400.
            Ok(1) if head.is_empty() && byte[0] == 0x16 => {
                let _ = stream
                    .write_all(b"HTTP/1.0 400 Bad Request\r\n\r\nClient sent TLS\n")
                    .await;
                return;
            }
            Ok(1) => head.push(byte[0]),
            _ => return,
        }
    }
    hits.fetch_add(1, Ordering::SeqCst);
    let head = String::from_utf8_lossy(&head).into_owned();
    let (status, body) = handler(head.split(' ').nth(1).unwrap_or_default());
    let head = format!(
        "HTTP/1.1 {status} X\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
        body.len()
    );
    let _ = stream.write_all(&[head.into_bytes(), body].concat()).await;
    let _ = stream.shutdown().await;
}
