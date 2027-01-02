// SPDX-License-Identifier: MPL-2.0

//! What holds back an automatic restart: a film on the media server, sound or
//! an open desktop on this machine, work on a pool of disks. What a person
//! asks for ("install now", "roll back now") is not held back.

use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use async_trait::async_trait;
use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::crypto::{CryptoProvider, verify_tls12_signature, verify_tls13_signature};
use rustls::pki_types::pem::PemObject;
use rustls::pki_types::{CertificateDer, ServerName, UnixTime};
use rustls::{ClientConfig, DigitallySignedStruct, InvalidMessage, SignatureScheme};
use serde::Deserialize;
use sha2::{Digest, Sha256};
use tokio::process::Command;
use tokio_util::sync::CancellationToken;

use crate::http::{causes, explain, read_limited};
use crate::json;
use crate::log;
use crate::log::Log;
use crate::process::{self, Stop};

/// Something that can hold back an automatic restart.
#[async_trait]
pub trait Veto: Send + Sync {
    /// Why not to restart now, or `None`. An error means "not known": the
    /// agent waits then as well.
    async fn busy(&self, cancel: &CancellationToken) -> Result<Option<String>, String>;
}

/// Busy when one of them is busy or does not know; they are asked in order.
pub struct All(pub Vec<Box<dyn Veto>>);

#[async_trait]
impl Veto for All {
    async fn busy(&self, cancel: &CancellationToken) -> Result<Option<String>, String> {
        for veto in &self.0 {
            if let Some(reason) = veto.busy(cancel).await? {
                return Ok(Some(reason));
            }
        }
        Ok(None)
    }
}

/// A disk of a pool is being replaced, its copies are compared or made anew
/// (BUG-397): that may take hours, and btrfs begins again after a restart. Also
/// while a backup or a restore runs (BUG-877).
pub struct Pools {
    /// Prints what the pools are busy with, or nothing. The Desktop edition
    /// has no pools and no such program.
    pub command: Vec<String>,
}

#[async_trait]
impl Veto for Pools {
    async fn busy(&self, cancel: &CancellationToken) -> Result<Option<String>, String> {
        let Some((program, args)) = self.command.split_first() else {
            return Ok(None);
        };
        let mut cmd = Command::new(program);
        cmd.args(args);
        let unknown = |e: String| format!("the state of the pools is not known: {e}");
        match process::output(cmd, cancel, Stop::Kill).await {
            Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(None),
            Err(e) => Err(unknown(e.to_string())),
            Ok(out) if !out.status.success() => Err(unknown(process::describe(out.status))),
            Ok(out) => {
                let reason = String::from_utf8_lossy(&out.stdout).trim().to_owned();
                Ok((!reason.is_empty()).then_some(reason))
            }
        }
    }
}

/// For a machine whose viewer sits in front of it (Kinolune OS Desktop,
/// DIST-042): a sound card plays (a film, music, a call) or the desktop is
/// open, where work may be unsaved. An idle TV mode holds nothing back.
pub struct LocalSession {
    /// /proc; tests use a folder.
    pub proc: PathBuf,
}

#[async_trait]
impl Veto for LocalSession {
    async fn busy(&self, _: &CancellationToken) -> Result<Option<String>, String> {
        // PipeWire closes the card a few seconds after the last sound.
        let playing = entries(&self.proc.join("asound"), |n| n.starts_with("card"))
            .flat_map(|card| entries(&card, |n| n.starts_with("pcm") && n.ends_with('p')))
            .flat_map(|pcm| entries(&pcm, |n| n.starts_with("sub")))
            .any(|sub| {
                fs::read_to_string(sub.join("status")).is_ok_and(|s| s.contains("state: RUNNING"))
            });
        if playing {
            return Ok(Some("sound is playing".into()));
        }
        // A process may be gone by now: not an error.
        let desktop =
            entries(&self.proc, |n| n.starts_with(|c: char| c.is_ascii_digit())).any(|p| {
                fs::read(p.join("comm")).is_ok_and(|name| name.trim_ascii() == b"plasmashell")
            });
        Ok(desktop.then(|| "the desktop is open".into()))
    }
}

/// What lies in `dir` under a name that fits; nothing when it cannot be read.
fn entries(dir: &Path, fits: fn(&str) -> bool) -> impl Iterator<Item = PathBuf> + use<> {
    fs::read_dir(dir)
        .into_iter()
        .flatten()
        .flatten()
        .filter(move |e| e.file_name().to_str().is_some_and(fits))
        .map(|e| e.path())
}

/// Asks the media server on this machine whether somebody is watching.
///
/// It speaks HTTPS with a certificate it made itself (SRV-004), so at every
/// question the certificate is read from its file, and only a server that
/// shows exactly that one is believed.
///
///   - No such file: the server is not installed or never started. Plain HTTP
///     at the same address is tried for a server without TLS; no answer there
///     means "not busy".
///   - Connection refused (stopped) and 404 (a server without the endpoint):
///     "not busy", nothing plays without a running server.
///   - The answer is not TLS (turned off, the file is an old one): asked again
///     over plain HTTP.
///   - Another certificate, other TLS errors, no answer in time, other status
///     codes, bad JSON: an error, the agent waits.
pub struct MediaServer {
    /// Normally https://127.0.0.1:8487/api/v1/system/activity; an http:// URL
    /// is asked without TLS.
    pub url: String,
    /// The certificate of the server, PEM or DER.
    pub cert_file: PathBuf,
    pub timeout: Duration,
    pub log: Log,
}

/// What the media server answers (distro/updated/README.md; SRV-019).
#[derive(Default, Deserialize)]
#[serde(default)]
struct Activity {
    /// Playback, a paused session, a recording, a library scan and so on.
    busy: bool,
    sessions: i64,
    reason: Option<String>,
}

#[derive(Debug, thiserror::Error)]
enum AskError {
    #[error("the answer is not TLS")]
    NotTls,
    #[error("{PIN_MISMATCH}")]
    Pin,
    #[error("{0}")]
    Other(String),
}

const PIN_MISMATCH: &str = "media server certificate does not match the pinned fingerprint";

#[async_trait]
impl Veto for MediaServer {
    async fn busy(&self, cancel: &CancellationToken) -> Result<Option<String>, String> {
        tokio::select! {
            answer = self.question() => answer,
            () = cancel.cancelled() => Err("the agent is stopping".into()),
        }
    }
}

impl MediaServer {
    async fn question(&self) -> Result<Option<String>, String> {
        let text = |e: AskError| e.to_string();
        let Some(rest) = self.url.strip_prefix("https://") else {
            return self.ask(&self.url, None).await.map_err(text);
        };
        let plain = format!("http://{rest}");
        let pin = match fingerprint(&self.cert_file) {
            Ok(pin) => pin,
            Err(e) if e.kind() == io::ErrorKind::NotFound => {
                return Ok(self.ask(&plain, None).await.unwrap_or_else(|e| {
                    log!(
                        self.log,
                        Info,
                        "media server certificate not found and no plain-HTTP answer: treating the server as not installed",
                        "cert" = self.cert_file,
                        "err" = e.to_string()
                    );
                    None
                }));
            }
            Err(e) => {
                return Err(format!(
                    "media server certificate {}: {e}",
                    self.cert_file.display()
                ));
            }
        };
        match self.ask(&self.url, Some(pin)).await {
            Err(AskError::NotTls) => {
                log!(
                    self.log,
                    Info,
                    "media server does not speak TLS, asking over plain HTTP",
                    "url" = plain
                );
                self.ask(&plain, None).await.map_err(text)
            }
            Err(AskError::Pin) => {
                log!(
                    self.log,
                    Error,
                    "media server certificate pin mismatch: postponing the reboot",
                    "cert" = self.cert_file,
                    "pinned" = format!("sha256:{}", hex(&pin))
                );
                Err(text(AskError::Pin))
            }
            answer => answer.map_err(text),
        }
    }

    async fn ask(&self, url: &str, pin: Option<[u8; 32]>) -> Result<Option<String>, AskError> {
        let other = |e: &reqwest::Error| AskError::Other(explain(e));
        // Never through a proxy: the server is on this machine.
        let client = reqwest::Client::builder()
            .tls_backend_preconfigured(pinned_tls(pin).map_err(|e| AskError::Other(e.to_string()))?)
            .timeout(self.timeout)
            .no_proxy()
            .build()
            .map_err(|e| other(&e))?;
        let answer = match client
            .get(url)
            .header("Accept", "application/json")
            .send()
            .await
        {
            Ok(answer) => answer,
            Err(e) if refused(&e) => return Ok(None),
            Err(e) => return Err(tls_problem(&e).unwrap_or_else(|| other(&e))),
        };
        match answer.status().as_u16() {
            200 => {}
            404 => return Ok(None),
            code => return Err(AskError::Other(format!("media activity: HTTP {code}"))),
        }
        let body = read_limited(answer, 64 << 10)
            .await
            .map_err(|e| other(&e))?;
        let bad = |e: serde_json::Error| AskError::Other(format!("media activity: {e}"));
        let act: Activity = json::parse_first(&body).map_err(bad)?;
        if !act.busy && act.sessions <= 0 {
            return Ok(None);
        }
        let reason = act.reason.filter(|r| !r.is_empty());
        Ok(Some(reason.unwrap_or_else(|| {
            format!("{} active session(s)", act.sessions)
        })))
    }
}

/// Nobody listens at the address.
fn refused(e: &reqwest::Error) -> bool {
    causes(e).iter().any(|c| {
        c.downcast_ref::<io::Error>()
            .is_some_and(|e| e.kind() == io::ErrorKind::ConnectionRefused)
    })
}

fn tls_problem(e: &reqwest::Error) -> Option<AskError> {
    causes(e)
        .iter()
        .find_map(|c| match c.downcast_ref::<rustls::Error>()? {
            rustls::Error::InvalidMessage(InvalidMessage::InvalidContentType) => {
                Some(AskError::NotTls)
            }
            rustls::Error::General(text) if text == PIN_MISMATCH => Some(AskError::Pin),
            _ => None,
        })
}

/// SHA-256 of the first certificate in a PEM file, or of a DER file.
fn fingerprint(path: &Path) -> io::Result<[u8; 32]> {
    let bad = |what| io::Error::new(io::ErrorKind::InvalidData, what);
    let data = fs::read(path)?;
    if data.is_empty() {
        return Err(bad("empty certificate file"));
    }
    if !data.windows(10).any(|w| w == b"-----BEGIN") {
        return Ok(Sha256::digest(&data).into());
    }
    let cert = CertificateDer::pem_slice_iter(&data)
        .flatten()
        .next()
        .ok_or_else(|| bad("no CERTIFICATE block"))?;
    Ok(Sha256::digest(&cert).into())
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// TLS that believes only the certificate with this fingerprint; without one
/// it believes nobody.
fn pinned_tls(pin: Option<[u8; 32]>) -> Result<ClientConfig, rustls::Error> {
    let provider = Arc::new(crate::http::ring_provider());
    Ok(ClientConfig::builder_with_provider(provider.clone())
        .with_safe_default_protocol_versions()?
        .dangerous()
        .with_custom_certificate_verifier(Arc::new(Pinned { pin, provider }))
        .with_no_client_auth())
}

/// The fingerprint takes the place of the chain and the host name: the server
/// signs its certificate itself. That it holds the key is checked as usual.
#[derive(Debug)]
struct Pinned {
    pin: Option<[u8; 32]>,
    provider: Arc<CryptoProvider>,
}

impl ServerCertVerifier for Pinned {
    fn verify_server_cert(
        &self,
        cert: &CertificateDer<'_>,
        _: &[CertificateDer<'_>],
        _: &ServerName<'_>,
        _: &[u8],
        _: UnixTime,
    ) -> Result<ServerCertVerified, rustls::Error> {
        if self.pin == Some(Sha256::digest(cert).into()) {
            Ok(ServerCertVerified::assertion())
        } else {
            Err(rustls::Error::General(PIN_MISMATCH.into()))
        }
    }

    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        signature: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        verify_tls12_signature(
            message,
            cert,
            signature,
            &self.provider.signature_verification_algorithms,
        )
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        signature: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        verify_tls13_signature(
            message,
            cert,
            signature,
            &self.provider.signature_verification_algorithms,
        )
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.provider
            .signature_verification_algorithms
            .supported_schemes()
    }
}

#[cfg(test)]
mod tests;
