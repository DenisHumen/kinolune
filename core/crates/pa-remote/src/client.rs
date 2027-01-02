// SPDX-License-Identifier: MPL-2.0
//! The HTTP client: address, TLS trust, sign-in and token rotation, and the
//! calls of the Media API.

use std::fmt;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use pa_discovery::system_tls::{HTTP1, system_client_config};
use pa_discovery::{Fingerprint, PinnedVerifier};
use reqwest::Method;
use reqwest::StatusCode;
use reqwest::blocking::{Client as Http, RequestBuilder, Response};
use reqwest::header::{AUTHORIZATION, CONTENT_LENGTH, CONTENT_TYPE, RANGE};
use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::pki_types::{CertificateDer, ServerName, UnixTime};
use rustls::{DigitallySignedStruct, SignatureScheme};
use serde::de::DeserializeOwned;

use crate::fill::Body;
use crate::jobs::{EventStream, Job, JobAction, JobList, OpenError};
use crate::model::ClientProfile;
use crate::model::{
    Account, Accounts, Details, File, FilePage, Health, ImageKind, Item, ItemPage, ItemQuery,
    Libraries, Library, OptimizedCopy, OptimizedList, Playback, PlaybackMethod, Profile, Progress,
    ProgressList, ProgressUpdate, Search, Sidecar, SidecarPage, StreamLink, Tokens, TrickplayFrame,
    TrickplayInfo,
};
use crate::{API_MAJOR, DEFAULT_PORT, Error, Result};

/// A library is described while this is asked, and the provider has the
/// answer too: a server that hangs is not waited for (BUG-903).
const ANSWERS_TIMEOUT: Duration = Duration::from_secs(10);
/// Largest JSON body the client reads.
pub(crate) const MAX_JSON: u64 = 32 * 1024 * 1024;
/// Largest image the client reads.
pub const MAX_IMAGE: u64 = 24 * 1024 * 1024;
/// Largest HLS part read whole (a segment of a remuxed 4K film).
/// Why there is no session: nobody signed in here yet.
const NOT_SIGNED_IN: &str = "not signed in";
/// The app tells this one apart (`SourceErrorCode.serverOld`).
const TOO_OLD: &str = "the server is too old to let this device in";

/// `why` there is no session, of a server that cannot sign devices in
/// (`old`): waiting for it is no use (BUG-717).
fn told(why: String, old: bool) -> String {
    if old && why == NOT_SIGNED_IN {
        TOO_OLD.to_owned()
    } else {
        why
    }
}

/// The words of a song are text: no more is read of them.
const MAX_LYRICS: u64 = 1024 * 1024;
const MAX_PART: u64 = 128 * 1024 * 1024;

/// Called with every new refresh token, so the caller can store it in place
/// of the old one (the old one stops working once it is exchanged).
pub type TokenSink = Arc<dyn Fn(&str) + Send + Sync>;

/// Which server certificates are accepted.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Trust {
    /// Exactly the certificate with this fingerprint (the server's
    /// self-signed certificate, TXT `fp`, SRV-004).
    Pinned(Fingerprint),
    /// Certificates signed by a CA the platform trusts (a server behind a
    /// reverse proxy with a real certificate), and plain `http://`.
    System,
}

/// Settings of a [`Client`].
#[derive(Debug, Clone)]
pub struct Config {
    /// `https://host:port` ([`normalize_address`]).
    pub address: String,
    pub trust: Trust,
    pub connect_timeout: Duration,
    /// Whole request, body included (a media range or an image).
    pub timeout: Duration,
}

impl Config {
    /// Default timeouts (5 s to connect, 60 s per request).
    pub fn new(address: &str, trust: Trust) -> Result<Self> {
        Ok(Self {
            address: normalize_address(address)?,
            trust,
            connect_timeout: Duration::from_secs(5),
            timeout: Duration::from_secs(60),
        })
    }
}

/// `https://host:8487` from what a user typed: `host`, `host:port`,
/// `https://host[:port][/…]`, `http://host:port`. HTTPS and port 8487 by
/// default; credentials in the address are refused.
pub fn normalize_address(input: &str) -> Result<String> {
    let input = input.trim();
    let (scheme, rest) = match input.split_once("://") {
        Some((s, rest)) => (s.to_ascii_lowercase(), rest),
        None => ("https".to_owned(), input),
    };
    if scheme != "https" && scheme != "http" {
        return Err(Error::Address(format!("unsupported scheme {scheme:?}")));
    }
    let authority = rest.split(['/', '?', '#']).next().unwrap_or_default();
    if authority.contains('@') {
        return Err(Error::Address(
            "put the user name and password in the sign-in form, not in the address".into(),
        ));
    }
    if authority.is_empty() {
        return Err(Error::Address("no host".into()));
    }
    // `[v6]`, `[v6]:port`, `host`, `host:port`.
    let has_port = match authority.rfind(']') {
        Some(end) => authority[end..].contains(':'),
        None => authority.matches(':').count() == 1,
    };
    let bare_v6 = !authority.starts_with('[') && authority.matches(':').count() > 1;
    let host_port = if bare_v6 {
        format!("[{authority}]:{DEFAULT_PORT}")
    } else if has_port {
        authority.to_owned()
    } else {
        format!("{authority}:{DEFAULT_PORT}")
    };
    if let Some(port) = host_port.rsplit(':').next()
        && port.parse::<u16>().is_err()
    {
        return Err(Error::Address(format!("bad port in {input:?}")));
    }
    Ok(format!("{scheme}://{}", host_port.to_ascii_lowercase()))
}

/// Records the certificate a server presents, accepting any (used only to
/// show its fingerprint before the user trusts it).
#[derive(Debug)]
struct Capture {
    seen: Mutex<Option<Fingerprint>>,
    provider: Arc<rustls::crypto::CryptoProvider>,
}

impl ServerCertVerifier for Capture {
    fn verify_server_cert(
        &self,
        end_entity: &CertificateDer<'_>,
        _intermediates: &[CertificateDer<'_>],
        _server_name: &ServerName<'_>,
        _ocsp: &[u8],
        _now: UnixTime,
    ) -> std::result::Result<ServerCertVerified, rustls::Error> {
        *lock(&self.seen) = Some(Fingerprint::of_der(end_entity));
        Ok(ServerCertVerified::assertion())
    }

    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> std::result::Result<HandshakeSignatureValid, rustls::Error> {
        rustls::crypto::verify_tls12_signature(
            message,
            cert,
            dss,
            &self.provider.signature_verification_algorithms,
        )
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> std::result::Result<HandshakeSignatureValid, rustls::Error> {
        rustls::crypto::verify_tls13_signature(
            message,
            cert,
            dss,
            &self.provider.signature_verification_algorithms,
        )
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.provider
            .signature_verification_algorithms
            .supported_schemes()
    }
}

/// What a server says about itself before anybody trusts it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Probe {
    /// `https://host:port`.
    pub address: String,
    pub health: Health,
    /// Fingerprint of the certificate it presented; `None` over plain HTTP.
    /// Show it to the user (or compare it with TXT `fp`) before pinning.
    pub fingerprint: Option<Fingerprint>,
}

/// Asks `address` for `/health` without sending anything secret, accepting
/// any certificate and reporting its fingerprint (trust on first use).
///
/// # Errors
///
/// [`Error::Address`], [`Error::Network`], [`Error::Incompatible`] for a
/// server whose API major is too far from ours.
pub fn probe(address: &str, timeout: Duration) -> Result<Probe> {
    let p = probe_unchecked(address, timeout)?;
    check_health(&p.health)?;
    Ok(p)
}

/// [`probe`] without the API major check: the caller wants to know how far
/// the server is (PKG-001, the compatibility advice). Still refuses
/// something that is not a Kinolune server.
///
/// # Errors
///
/// [`Error::Address`], [`Error::Network`], [`Error::Incompatible`] for a
/// service that is not a Kinolune server.
pub fn probe_unchecked(address: &str, timeout: Duration) -> Result<Probe> {
    let address = normalize_address(address)?;
    let provider = Arc::new(ring_provider());
    let capture = Arc::new(Capture {
        seen: Mutex::new(None),
        provider: Arc::clone(&provider),
    });
    let tls = rustls::ClientConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()
        .map_err(|e| Error::Network(format!("TLS config: {e}")))?
        .dangerous()
        .with_custom_certificate_verifier(capture.clone())
        .with_no_client_auth();
    let http = Http::builder()
        .redirect(reqwest::redirect::Policy::none())
        .connect_timeout(timeout)
        .timeout(timeout)
        .user_agent(user_agent())
        .tls_backend_preconfigured(tls)
        .build()
        .map_err(|e| Error::Network(format!("HTTP client: {e}")))?;
    let response = http
        .get(format!("{address}/health"))
        .send()
        .map_err(|e| network(&e))?;
    let health: Health = read_json(response)?;
    check_service(&health)?;
    let fingerprint = address
        .starts_with("https://")
        .then(|| *lock(&capture.seen))
        .flatten();
    Ok(Probe {
        address,
        health,
        fingerprint,
    })
}

fn check_service(health: &Health) -> Result<()> {
    if health.service != crate::SERVICE {
        return Err(Error::Incompatible(format!(
            "not a Kinolune server ({:?})",
            health.service
        )));
    }
    Ok(())
}

fn check_health(health: &Health) -> Result<()> {
    check_service(health)?;
    if !pa_discovery::api_compatible(API_MAJOR, health.api.major) {
        return Err(Error::Incompatible(format!(
            "server API v{} is too far from v{API_MAJOR}: update the {}",
            health.api.major,
            if health.api.major > API_MAJOR {
                "app"
            } else {
                "server"
            }
        )));
    }
    Ok(())
}

fn user_agent() -> &'static str {
    concat!("Kinolune/", env!("CARGO_PKG_VERSION"))
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

fn network(e: &reqwest::Error) -> Error {
    let mut chain: Option<&(dyn std::error::Error + 'static)> = Some(e);
    while let Some(cur) = chain {
        if let Some(r) = cur.downcast_ref::<rustls::Error>()
            && matches!(r, rustls::Error::InvalidCertificate(_))
        {
            return Error::Untrusted(r.to_string());
        }
        chain = match cur
            .downcast_ref::<std::io::Error>()
            .and_then(std::io::Error::get_ref)
        {
            Some(inner) => Some(inner as &(dyn std::error::Error + 'static)),
            None => cur.source(),
        };
    }
    if e.is_timeout() {
        Error::Network("the server did not answer in time".into())
    } else if e.is_connect() {
        Error::Network("cannot connect to the server".into())
    } else {
        Error::Network(e.to_string())
    }
}

pub(crate) fn read_body(response: Response, max: u64) -> Result<Vec<u8>> {
    use std::io::Read as _;
    let mut body = Vec::new();
    response
        .take(max + 1)
        .read_to_end(&mut body)
        .map_err(|e| Error::Network(e.to_string()))?;
    if body.len() as u64 > max {
        return Err(Error::Decode("response is too large".into()));
    }
    Ok(body)
}

fn hex(bytes: &[u8]) -> String {
    use std::fmt::Write as _;
    bytes.iter().fold(String::new(), |mut s, b| {
        let _ = write!(s, "{b:02x}");
        s
    })
}

pub(crate) fn read_json<T: DeserializeOwned>(response: Response) -> Result<T> {
    let status = response.status();
    if !status.is_success() {
        return Err(status_error(response));
    }
    let body = read_body(response, MAX_JSON)?;
    serde_json::from_slice(&body).map_err(|e| Error::Decode(e.to_string()))
}

/// The error of a non-success response, with the server's `error` text.
pub(crate) fn status_error(response: Response) -> Error {
    let status = response.status();
    let message = read_body(response, 64 * 1024)
        .ok()
        .and_then(|b| serde_json::from_slice::<serde_json::Value>(&b).ok())
        .and_then(|v| v["error"].as_str().map(str::to_owned))
        .unwrap_or_else(|| status.canonical_reason().unwrap_or("error").to_owned());
    match status {
        StatusCode::UNAUTHORIZED => Error::Unauthorized(message),
        StatusCode::FORBIDDEN => Error::Forbidden(message),
        StatusCode::NOT_FOUND => Error::NotFound(message),
        StatusCode::TOO_MANY_REQUESTS => Error::Locked(message),
        s => Error::Status(s.as_u16(), message),
    }
}

/// The bytes of a range answer as they come, at most `len`.
fn ranged(response: Response, offset: u64, len: u64) -> Result<Body> {
    use std::io::Read as _;
    match response.status() {
        StatusCode::PARTIAL_CONTENT => Ok(Box::new(response.take(len))),
        // The whole file: a server that ignored the range.
        StatusCode::OK if offset == 0 => Ok(Box::new(response.take(len))),
        StatusCode::RANGE_NOT_SATISFIABLE => Ok(Box::new(std::io::empty())),
        StatusCode::OK => Err(Error::Decode("the server ignored the byte range".into())),
        _ => Err(status_error(response)),
    }
}

/// The body of a range answer: at most `len` bytes.
fn ranged_body(response: Response, offset: u64, len: u64) -> Result<Vec<u8>> {
    whole(ranged(response, offset, len)?)
}

fn whole(mut from: Body) -> Result<Vec<u8>> {
    let mut body = Vec::new();
    from.read_to_end(&mut body)
        .map_err(|e| Error::Network(e.to_string()))?;
    Ok(body)
}

#[derive(Default)]
struct Session {
    access: Option<String>,
    refresh: Option<String>,
    /// Grows with every new token pair: a request that failed with an older
    /// one does not refresh again.
    generation: u64,
    /// When the sign-in with the device key last did not work
    /// ([`crate::away::DEVICE_RETRY`]).
    device_refused: Option<Instant>,
    /// It is a server from before the sign-in with a device key.
    device_unknown: bool,
    /// Nothing more to do: the session ends with this device
    /// ([`Client::bind_to_device`]), or the server cannot do that.
    bound: bool,
    /// When binding it was last tried.
    bind_tried: Option<Instant>,
}

/// A client of one server. Every call blocks on the network; share it in
/// an `Arc` and call it from worker threads.
pub struct Client {
    base: String,
    pub(crate) http: Http,
    /// TLS of the event stream (`None` for `http://`).
    ws_tls: Option<Arc<rustls::ClientConfig>>,
    connect_timeout: Duration,
    /// One per sign-in: clients of other routes to the same server share it
    /// ([`with_session_of`](Self::with_session_of)).
    session: Arc<Mutex<Session>>,
    sink: Option<TokenSink>,
    /// The pinned certificate over HTTPS: the setup code is sent only
    /// after the server proved it for this certificate (BUG-046).
    pub(crate) pinned: Option<Fingerprint>,
    /// Keeps the tunnel of a relayed route open while the client lives
    /// (SRV-013, [`with_route`](Self::with_route)).
    route: Option<crate::access::Route>,
    /// Signs in with the key of this device (SRV-029).
    pub(crate) device: Option<crate::away::DeviceSignIn>,
    /// The server proved the setup code for its certificate
    /// ([`setup_proved`](Self::setup_proved)).
    proved: std::sync::atomic::AtomicBool,
    /// The listings of the last look (SRV-032), shared like the session: a
    /// new route does not fetch them again (BUG-726).
    pub(crate) pages: Arc<crate::pages::Pages>,
}

impl fmt::Debug for Client {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Client")
            .field("base", &self.base)
            .finish_non_exhaustive()
    }
}

impl Client {
    /// A client that is not signed in yet ([`login`](Self::login) or
    /// [`with_refresh_token`](Self::with_refresh_token)). Does not touch
    /// the network.
    pub fn new(config: &Config) -> Result<Self> {
        let address = normalize_address(&config.address)?;
        let builder = Http::builder()
            .redirect(reqwest::redirect::Policy::none())
            .connect_timeout(config.connect_timeout)
            .timeout(config.timeout)
            .user_agent(user_agent());
        let tls_error = |e: rustls::Error| Error::Network(format!("TLS config: {e}"));
        let (builder, ws_tls) = match config.trust {
            Trust::Pinned(fp) => {
                let tls = PinnedVerifier::client_config(fp).map_err(tls_error)?;
                (builder.tls_backend_preconfigured(tls.clone()), Some(tls))
            }
            Trust::System => {
                // BUG-478: reqwest's own default panics on Android.
                let tls = system_client_config(HTTP1).map_err(tls_error)?;
                (builder.tls_backend_preconfigured(tls.clone()), Some(tls))
            }
        };
        // Plain `http://` never gets TLS, whatever the trust.
        let ws_tls = ws_tls
            .filter(|_| address.starts_with("https://"))
            .map(Arc::new);
        let pinned = match config.trust {
            Trust::Pinned(fp) if address.starts_with("https://") => Some(fp),
            _ => None,
        };
        let http = builder
            .build()
            .map_err(|e| Error::Network(format!("HTTP client: {e}")))?;
        Ok(Self {
            base: address,
            http,
            ws_tls,
            connect_timeout: config.connect_timeout,
            session: Arc::default(),
            sink: None,
            pinned,
            route: None,
            device: None,
            proved: std::sync::atomic::AtomicBool::new(false),
            pages: Arc::default(),
        })
    }

    /// Keeps `route` (and the tunnel behind it, SRV-013) alive as long as
    /// this client: a tree or a player that still holds the client keeps
    /// reading after the app has moved on to another route.
    #[must_use]
    pub fn with_route(self, route: &crate::access::Route) -> Self {
        Self {
            route: Some(route.clone()),
            ..self
        }
    }

    /// The route the client was made for, if any ([`with_route`](Self::with_route)).
    pub fn route(&self) -> Option<&crate::access::Route> {
        self.route.as_ref()
    }

    /// A client of the same server over the same route, with the same pinned
    /// certificate and no session: somebody else signs in with it and this
    /// one stays who it is (BUG-904).
    pub fn without_session(&self) -> Result<Self> {
        let trust = self.pinned.map_or(Trust::System, Trust::Pinned);
        let client = Self::new(&Config::new(&self.base, trust)?)?;
        Ok(match &self.route {
            Some(route) => client.with_route(route),
            None => client,
        })
    }

    /// Resumes a session with a stored refresh token; `sink` gets every
    /// rotated one.
    #[must_use]
    pub fn with_refresh_token(self, refresh_token: &str, sink: Option<TokenSink>) -> Self {
        lock(&self.session).refresh = Some(refresh_token.to_owned());
        Self { sink, ..self }
    }

    /// Goes on with the session of `other`, its sink and its listings. A refresh token
    /// works once: a client made for another route takes the place of one
    /// that may still have requests under way, and two sessions with one
    /// token look like a stolen token to the server (BUG-642).
    #[must_use]
    pub fn with_session_of(self, other: &Self) -> Self {
        // The user may have just fixed the source: ask the server at once.
        // A locked session is asking it right now.
        if let Ok(mut s) = other.session.try_lock() {
            s.device_refused = None;
        }
        Self {
            session: Arc::clone(&other.session),
            sink: other.sink.clone(),
            pages: Arc::clone(&other.pages),
            ..self
        }
    }

    /// A client without a session yet; `sink` gets every refresh token.
    #[must_use]
    pub fn with_sink(self, sink: TokenSink) -> Self {
        Self {
            sink: Some(sink),
            ..self
        }
    }

    /// `https://host:port`.
    pub fn address(&self) -> &str {
        &self.base
    }

    pub(crate) fn url(&self, path: &str) -> String {
        format!("{}{path}", self.base)
    }

    /// `GET /health`, checking that the API major is compatible.
    pub fn health(&self) -> Result<Health> {
        let response = self
            .http
            .get(self.url("/health"))
            .send()
            .map_err(|e| network(&e))?;
        let health: Health = read_json(response)?;
        check_health(&health)?;
        Ok(health)
    }

    pub(crate) fn adopt(&self, tokens: Tokens) -> String {
        let refresh = tokens.refresh_token.clone();
        {
            let mut s = lock(&self.session);
            s.access = Some(tokens.access_token);
            s.refresh = Some(tokens.refresh_token);
            s.generation += 1;
            s.bound = tokens.device_id.is_some();
            s.bind_tried = None;
        }
        if let Some(sink) = &self.sink {
            sink(&refresh);
        }
        refresh
    }

    /// `POST` without a session.
    pub(crate) fn post_open<T: DeserializeOwned>(&self, path: &str, body: String) -> Result<T> {
        let response = self
            .http
            .post(self.url(path))
            .header(CONTENT_TYPE, "application/json")
            .body(body)
            .send()
            .map_err(|e| network(&e))?;
        read_json(response)
    }

    /// Signs in with a name and password. Returns the refresh token to
    /// store (never the password); the session continues with it.
    ///
    /// # Errors
    ///
    /// [`Error::Unauthorized`] for a wrong name or password,
    /// [`Error::Locked`] after too many attempts.
    pub fn login(&self, name: &str, password: &str) -> Result<String> {
        let body = serde_json::json!({"name": name, "password": password});
        let response = self
            .http
            .post(self.url("/api/v1/auth/login"))
            .header(CONTENT_TYPE, "application/json")
            .body(body.to_string())
            .send()
            .map_err(|e| network(&e))?;
        let tokens: Tokens = read_json(response)?;
        Ok(self.adopt(tokens))
    }

    /// Creates the owner of a server that is not set up yet
    /// ([`Health::setup_required`]) and signs in as them (SRV-021).
    /// `setup_code` is the one-time code of the server (its install prints
    /// it; `setup-code.txt` in its data folder); only the server itself
    /// may leave it out. Returns the refresh token to store.
    ///
    /// # Errors
    ///
    /// With a pinned certificate and a code, the server first proves that
    /// it knows the code and holds that certificate
    /// ([`pa_discovery::setup_proof`], BUG-046); the name, password and
    /// code are sent only then. A man in the middle that presents its own
    /// certificate cannot prove it.
    ///
    /// # Errors
    ///
    /// [`Error::Untrusted`] when the server did not prove the code for the
    /// pinned certificate (a wrong code, or somebody impersonates the
    /// server), [`Error::Incompatible`] for a server too old to prove it,
    /// [`Error::Forbidden`] for a wrong or missing code,
    /// [`Error::Status`] 409 when the server has an owner already,
    /// [`Error::Status`] 400 for a name or password the server refuses
    /// (password: 8–256 characters), [`Error::Locked`] after too many
    /// wrong codes.
    pub fn setup(&self, name: &str, password: &str, setup_code: Option<&str>) -> Result<String> {
        let mut body = serde_json::json!({"name": name, "password": password});
        if let Some(code) = setup_code.map(str::trim).filter(|c| !c.is_empty()) {
            if let Some(pin) = self.pinned {
                self.check_setup_proof(code, &pin)?;
                self.proved
                    .store(true, std::sync::atomic::Ordering::Relaxed);
            }
            body["setup_code"] = serde_json::Value::String(code.to_owned());
        }
        let response = self
            .http
            .post(self.url("/api/v1/auth/setup"))
            .header(CONTENT_TYPE, "application/json")
            .body(body.to_string())
            .send()
            .map_err(|e| network(&e))?;
        let created: crate::model::SetupResponse = read_json(response)?;
        Ok(self.adopt(created.tokens))
    }

    /// Whether the server proved the code in [`setup`](Self::setup): an
    /// error after that may mean that only its answer was lost, and the
    /// owner exists. Signing in with the same name and password then goes to
    /// the server that knew the code.
    #[must_use]
    pub fn setup_proved(&self) -> bool {
        self.proved.load(std::sync::atomic::Ordering::Relaxed)
    }

    /// Asks the server to prove `code` for certificate `pin` (BUG-046).
    fn check_setup_proof(&self, code: &str, pin: &Fingerprint) -> Result<()> {
        #[derive(serde::Deserialize)]
        struct Answer {
            proof: String,
        }
        let mut nonce = [0u8; 32];
        getrandom::fill(&mut nonce).map_err(|e| Error::Network(format!("random: {e}")))?;
        let body = serde_json::json!({ "nonce": hex(&nonce) });
        let response = self
            .http
            .post(self.url("/api/v1/auth/setup/proof"))
            .header(CONTENT_TYPE, "application/json")
            .body(body.to_string())
            .send()
            .map_err(|e| network(&e))?;
        let answer: Answer = match read_json(response) {
            Err(Error::NotFound(_)) => {
                return Err(Error::Incompatible(
                    "the server cannot prove its certificate with the setup code: update the \
                     server"
                        .into(),
                ));
            }
            other => other?,
        };
        let expected = hex(&pa_discovery::setup_proof(code, &nonce, pin));
        let given = answer.proof.trim().to_ascii_lowercase();
        let same = given.len() == expected.len()
            && given
                .bytes()
                .zip(expected.bytes())
                .fold(0u8, |acc, (a, b)| acc | (a ^ b))
                == 0;
        if same {
            Ok(())
        } else {
            Err(Error::Untrusted(
                "the server did not prove the setup code for this certificate: check the code; \
                 if it is right, another device pretends to be the server"
                    .into(),
            ))
        }
    }

    /// Ends the session on the server (best effort) and forgets the tokens.
    pub fn logout(&self) {
        let refresh = {
            let mut s = lock(&self.session);
            s.access = None;
            s.generation += 1;
            s.refresh.take()
        };
        if let Some(refresh) = refresh {
            let _ = self
                .http
                .post(self.url("/api/v1/auth/logout"))
                .header(CONTENT_TYPE, "application/json")
                .body(serde_json::json!({"refresh_token": refresh}).to_string())
                .send();
        }
    }

    /// A fresh access token, unless another thread got one after
    /// generation `seen`.
    fn refresh(&self, seen: u64) -> Result<String> {
        let mut s = lock(&self.session);
        if s.generation != seen
            && let Some(access) = &s.access
        {
            return Ok(access.clone());
        }
        let Some(refresh) = s.refresh.clone() else {
            return self.sign_in_device(s, NOT_SIGNED_IN.into());
        };
        let response = self
            .http
            .post(self.url("/api/v1/auth/refresh"))
            .header(CONTENT_TYPE, "application/json")
            .body(serde_json::json!({"refresh_token": refresh}).to_string())
            .send()
            .map_err(|e| network(&e))?;
        let tokens: Tokens = match read_json(response) {
            Ok(t) => t,
            Err(Error::Unauthorized(m)) => {
                // Revoked, expired or reused: only a new sign-in helps.
                s.refresh = None;
                s.access = None;
                return self.sign_in_device(s, m);
            }
            Err(e) => return Err(e),
        };
        Ok(self.renew(s, tokens))
    }

    /// The session ended for the reason `why`: a new one with the key of
    /// this device, if the client has it and the account allows it
    /// (SRV-029).
    fn sign_in_device(&self, mut s: MutexGuard<'_, Session>, why: String) -> Result<String> {
        let waits = s
            .device_refused
            .is_some_and(|at| at.elapsed() < crate::away::DEVICE_RETRY);
        let Some(device) = self.device.as_ref().filter(|_| !waits) else {
            return Err(Error::Unauthorized(told(why, s.device_unknown)));
        };
        match self.device_tokens(device)? {
            Ok(tokens) => {
                s.device_refused = None;
                Ok(self.renew(s, tokens))
            }
            Err(refused) => {
                s.device_refused = Some(Instant::now());
                s.device_unknown = refused.too_old;
                Err(Error::Unauthorized(told(why, s.device_unknown)))
            }
        }
    }

    fn renew(&self, mut s: MutexGuard<'_, Session>, tokens: Tokens) -> String {
        let access = tokens.access_token.clone();
        s.access = Some(tokens.access_token);
        s.refresh = Some(tokens.refresh_token.clone());
        s.generation += 1;
        s.bound |= tokens.device_id.is_some();
        drop(s);
        if let Some(sink) = &self.sink {
            sink(&tokens.refresh_token);
        }
        access
    }

    /// [`refresh`](Self::refresh); the session it gave belongs to this
    /// device from then on, if the server has the device in its family.
    fn renewed(&self, seen: u64) -> Result<String> {
        let access = self.refresh(seen)?;
        self.bind_to_device(&access, false);
        Ok(access)
    }

    /// The access token in use, if any.
    pub(crate) fn access(&self) -> Option<String> {
        lock(&self.session).access.clone()
    }

    /// Whether to ask the server to bind the session. `now`: also right
    /// after a try that did not work.
    pub(crate) fn may_bind(&self, now: bool) -> bool {
        let mut s = lock(&self.session);
        let waits = s
            .bind_tried
            .is_some_and(|at| at.elapsed() < crate::away::DEVICE_RETRY);
        if s.bound || (waits && !now) {
            return false;
        }
        s.bind_tried = Some(Instant::now());
        true
    }

    pub(crate) fn bind_done(&self) {
        lock(&self.session).bound = true;
    }

    /// Sends an authorized request; on 401 refreshes once and retries.
    pub(crate) fn send(&self, build: &dyn Fn(&Http) -> RequestBuilder) -> Result<Response> {
        let (access, generation) = {
            let s = lock(&self.session);
            (s.access.clone(), s.generation)
        };
        let access = match access {
            Some(a) => a,
            None => self.renewed(generation)?,
        };
        let response = build(&self.http)
            .header(AUTHORIZATION, format!("Bearer {access}"))
            .send()
            .map_err(|e| network(&e))?;
        if response.status() != StatusCode::UNAUTHORIZED {
            return Ok(response);
        }
        let access = self.renewed(generation)?;
        build(&self.http)
            .header(AUTHORIZATION, format!("Bearer {access}"))
            .send()
            .map_err(|e| network(&e))
    }

    pub(crate) fn post_json<T: DeserializeOwned>(
        &self,
        path: &str,
        body: &serde_json::Value,
    ) -> Result<T> {
        let url = self.url(path);
        let body = body.to_string();
        read_json(self.send(&|h| {
            h.post(&url)
                .header(CONTENT_TYPE, "application/json")
                .body(body.clone())
        })?)
    }

    /// What the server knows of the providers' answers to `keys` (SRV-032);
    /// nothing from a server before API 1.22. Since API 1.27 more comes
    /// along: what is asked next about the same titles.
    ///
    /// # Errors
    ///
    /// The server cannot be asked.
    pub fn answers(&self, keys: &[String]) -> Result<Vec<crate::model::ProviderAnswer>> {
        #[derive(serde::Deserialize)]
        struct Answers {
            answers: Vec<crate::model::ProviderAnswer>,
        }
        let url = self.url("/api/v1/metadata/answers?along=true");
        let body = serde_json::json!({ "keys": keys }).to_string();
        let response = self.send(&|h| {
            h.post(&url)
                .timeout(ANSWERS_TIMEOUT)
                .header(CONTENT_TYPE, "application/json")
                .body(body.clone())
        })?;
        match read_json::<Answers>(response) {
            Ok(a) => Ok(a.answers),
            Err(Error::NotFound(_) | Error::Status(405, _)) => Ok(Vec::new()),
            Err(e) => Err(e),
        }
    }

    /// The picture of a provider at `url`, as the server has it (API 1.34);
    /// `None` when it does not, and for a server that does not tell.
    pub fn picture(&self, url: &str) -> Result<Option<Vec<u8>>> {
        let at = self.url(&format!("/api/v1/metadata/picture?url={}", encode(url)));
        let response = self.send(&|h| h.get(&at))?;
        if response.status().is_success() {
            return read_body(response, MAX_IMAGE).map(Some);
        }
        // 502: the provider does not answer the server; maybe it does us.
        if matches!(response.status().as_u16(), 400 | 404 | 405 | 502) {
            return Ok(None);
        }
        Err(status_error(response))
    }

    /// A request whose answer has no body.
    pub(crate) fn done(&self, build: &dyn Fn(&Http) -> RequestBuilder) -> Result<()> {
        let response = self.send(build)?;
        if response.status().is_success() {
            Ok(())
        } else {
            Err(status_error(response))
        }
    }

    pub(crate) fn get_json<T: DeserializeOwned>(&self, path: &str) -> Result<T> {
        let url = self.url(path);
        read_json(self.send(&|h| h.get(&url))?)
    }

    // --- media -------------------------------------------------------------------

    /// The libraries of the server.
    pub fn libraries(&self) -> Result<Vec<Library>> {
        Ok(self.get_json::<Libraries>("/api/v1/libraries")?.libraries)
    }

    /// The stable id of the server (the same as its mDNS TXT `id`): the
    /// namespace of its item ids. Empty from a server before API 1.2.
    pub fn server_id(&self) -> Result<String> {
        Ok(self.get_json::<Libraries>("/api/v1/libraries")?.server_id)
    }

    /// Movies or shows, filtered, sorted and paged.
    pub fn items(&self, query: ItemQuery) -> Result<ItemPage> {
        self.get_json(&format!("/api/v1/items?{}", query.to_query()))
    }

    /// One item with its details (a show with its episodes).
    pub fn item(&self, id: &str) -> Result<Details> {
        self.get_json(&format!("/api/v1/items/{}", encode(id)))
    }

    /// An image of an item, shown `width` pixels wide (`None`: stored size).
    pub fn image(&self, id: &str, kind: ImageKind, width: Option<u32>) -> Result<Vec<u8>> {
        let mut url = self.url(&format!(
            "/api/v1/items/{}/images/{}",
            encode(id),
            kind.as_str()
        ));
        if let Some(w) = width {
            url.push_str(&format!("?width={w}"));
        }
        let response = self.send(&|h| h.get(&url))?;
        if !response.status().is_success() {
            return Err(status_error(response));
        }
        read_body(response, MAX_IMAGE)
    }

    /// Search over movies, shows, episodes and tracks.
    pub fn search(&self, text: &str, limit: u32) -> Result<Vec<Item>> {
        Ok(self
            .get_json::<Search>(&format!(
                "/api/v1/search?q={}&limit={}",
                encode(text),
                limit.max(1)
            ))?
            .items)
    }

    /// One page of the media files of a library.
    pub fn files(&self, library: i64, after: i64, limit: u64) -> Result<FilePage> {
        self.get_json(&format!(
            "/api/v1/libraries/{library}/files?after={after}&limit={}",
            limit.max(1)
        ))
    }

    /// Every media file of a library; what did not change since the last
    /// call is not sent again.
    pub fn all_files(&self, library: i64) -> Result<Vec<File>> {
        let path = format!("/api/v1/libraries/{library}/files");
        let pages = self.listing(&path, |p: &FilePage| p.next)?;
        Ok(pages.into_iter().flat_map(|p| p.files).collect())
    }

    /// One page of the sidecars of a library.
    pub fn sidecars(&self, library: i64, after: i64, limit: u64) -> Result<SidecarPage> {
        self.get_json(&format!(
            "/api/v1/libraries/{library}/sidecars?after={after}&limit={}",
            limit.max(1)
        ))
    }

    /// Every sidecar of a library; what did not change since the last call
    /// is not sent again.
    pub fn all_sidecars(&self, library: i64) -> Result<Vec<Sidecar>> {
        let path = format!("/api/v1/libraries/{library}/sidecars");
        let pages = self.listing(&path, |p: &SidecarPage| p.next)?;
        Ok(pages.into_iter().flat_map(|p| p.sidecars).collect())
    }

    fn range(&self, path: &str, offset: u64, len: u64) -> Result<Vec<u8>> {
        whole(self.open_range(path, offset, len)?)
    }

    fn open_range(&self, path: &str, offset: u64, len: u64) -> Result<Body> {
        if len == 0 {
            return Ok(Box::new(std::io::empty()));
        }
        let url = self.url(path);
        let range = format!("bytes={offset}-{}", offset + len - 1);
        let response = self.send(&|h| h.request(Method::GET, &url).header(RANGE, &range))?;
        ranged(response, offset, len)
    }

    /// Makes a stream link of media file `id` (direct play, SRV-007): a
    /// URL valid until [`StreamLink::expires_ms`] or until this session
    /// signs out, that a player opens without the access token.
    pub fn stream_link(&self, id: i64) -> Result<StreamLink> {
        let url = self.url(&format!("/api/v1/files/{id}/stream"));
        read_json(self.send(&|h| h.post(&url))?)
    }

    /// Makes a stream link of sidecar `id` (subtitles for a player).
    pub fn sidecar_stream_link(&self, id: i64) -> Result<StreamLink> {
        let url = self.url(&format!("/api/v1/sidecars/{id}/stream"));
        read_json(self.send(&|h| h.post(&url))?)
    }

    /// The full URL of a stream link (`https://host:port/api/v1/stream/…`).
    /// A player that cannot pin the server's certificate opens it through
    /// the app's loopback proxy ([`ServerFs`](crate::ServerFs) reads with
    /// [`read_stream`](Self::read_stream)).
    #[must_use]
    pub fn stream_url(&self, link: &StreamLink) -> String {
        self.url(&link.url)
    }

    /// Bytes `offset..offset + len` through a stream link, without the
    /// access token (fewer at the end). An expired link or an ended
    /// session gives [`Error::Unauthorized`]: make a new link.
    pub fn read_stream(&self, link: &StreamLink, offset: u64, len: u64) -> Result<Vec<u8>> {
        whole(self.open_stream(link, offset, len)?)
    }

    /// [`read_stream`](Self::read_stream), the bytes as they come.
    pub(crate) fn open_stream(&self, link: &StreamLink, offset: u64, len: u64) -> Result<Body> {
        if len == 0 {
            return Ok(Box::new(std::io::empty()));
        }
        let range = format!("bytes={offset}-{}", offset + len - 1);
        let response = self
            .http
            .get(self.stream_url(link))
            .header(RANGE, &range)
            .send()
            .map_err(|e| network(&e))?;
        ranged(response, offset, len)
    }

    /// How to play media file `id` with a player that can open `profile`
    /// (SRV-008): a stream link when the file fits, otherwise an HLS
    /// playlist of a transcode, started at `start_ms`. A server without
    /// the playback API (before 1.5) gives a stream link. The subtitles
    /// `subtitle_stream` go along as text or, when they are pictures, as a
    /// part of the video.
    pub fn playback(
        &self,
        id: i64,
        profile: &ClientProfile,
        audio_stream: Option<u32>,
        subtitle_stream: Option<u32>,
        start_ms: Option<u64>,
    ) -> Result<Playback> {
        let url = self.url(&format!("/api/v1/files/{id}/playback"));
        let body = serde_json::json!({
            "profile": profile,
            "audio_stream": audio_stream,
            "subtitle_stream": subtitle_stream,
            "draw_subtitles": subtitle_stream.is_some(),
            "start_ms": start_ms,
        })
        .to_string();
        let response = self.send(&|h| {
            h.post(&url)
                .header(CONTENT_TYPE, "application/json")
                .body(body.clone())
        })?;
        match read_json(response) {
            Err(Error::NotFound(_) | Error::Status(405, _)) => {
                // An older server, or the file is gone (then this fails too).
                let link = self.stream_link(id)?;
                Ok(Playback {
                    method: PlaybackMethod::DirectPlay,
                    url: link.url,
                    expires_ms: link.expires_ms,
                    content_type: link.content_type,
                    reasons: Vec::new(),
                    duration_ms: None,
                    subtitle_stream: None,
                    drawn_subtitle_stream: None,
                    audio_streams: None,
                    subtitle_streams: None,
                })
            }
            other => other,
        }
    }

    /// Tells the server the player is done with `playback`: a transcode
    /// stops at once (otherwise after a minute without requests).
    pub fn close_playback(&self, playback: &Playback) -> Result<()> {
        let Some(base) = playback.url.strip_suffix("/index.m3u8") else {
            return Ok(());
        };
        let response = self
            .http
            .delete(self.url(base))
            .send()
            .map_err(|e| network(&e))?;
        match response.status() {
            s if s.is_success() || s == StatusCode::NOT_FOUND => Ok(()),
            _ => Err(status_error(response)),
        }
    }

    /// Bytes `offset..offset + len` of a link path the server gave
    /// (a stream link or a part of an HLS transcode), without the access
    /// token.
    pub fn read_stream_url(&self, path: &str, offset: u64, len: u64) -> Result<Vec<u8>> {
        if len == 0 {
            return Ok(Vec::new());
        }
        let range = format!("bytes={offset}-{}", offset + len - 1);
        let response = self
            .http
            .get(self.url(path))
            .header(RANGE, &range)
            .send()
            .map_err(|e| network(&e))?;
        if response.status() == StatusCode::OK {
            // Not ranged (a playlist or a segment): cut it here.
            let body = read_body(response, MAX_PART)?;
            let start = usize::try_from(offset)
                .unwrap_or(usize::MAX)
                .min(body.len());
            let end = start
                .saturating_add(usize::try_from(len).unwrap_or(usize::MAX))
                .min(body.len());
            return Ok(body[start..end].to_vec());
        }
        ranged_body(response, offset, len)
    }

    /// The whole answer to a link path the server gave (a part of an HLS
    /// transcode), and its length when the server says it.
    pub(crate) fn open_stream_url(&self, path: &str) -> Result<(Option<u64>, Body)> {
        let response = self
            .http
            .get(self.url(path))
            .send()
            .map_err(|e| network(&e))?;
        if !response.status().is_success() {
            return Err(status_error(response));
        }
        Ok((response.content_length(), Box::new(response)))
    }

    /// [`read_file`](Self::read_file), the bytes as they come.
    pub(crate) fn open_file(&self, id: i64, offset: u64, len: u64) -> Result<Body> {
        self.open_range(&format!("/api/v1/files/{id}"), offset, len)
    }

    /// [`read_optimized`](Self::read_optimized), the bytes as they come.
    pub(crate) fn open_optimized(
        &self,
        id: i64,
        bitrate_kbps: u32,
        offset: u64,
        len: u64,
    ) -> Result<Body> {
        self.open_range(
            &format!("/api/v1/files/{id}/optimized/{bitrate_kbps}"),
            offset,
            len,
        )
    }

    /// Bytes `offset..offset + len` of media file `id` (fewer at the end).
    pub fn read_file(&self, id: i64, offset: u64, len: u64) -> Result<Vec<u8>> {
        self.range(&format!("/api/v1/files/{id}"), offset, len)
    }

    /// Bytes `offset..offset + len` of sidecar `id` (fewer at the end).
    pub fn read_sidecar(&self, id: i64, offset: u64, len: u64) -> Result<Vec<u8>> {
        self.range(&format!("/api/v1/sidecars/{id}"), offset, len)
    }

    /// The `.lrc` file beside song `id` (API 1.33); `None` where there is none
    /// and for a server that does not tell.
    pub fn lyrics(&self, id: i64) -> Result<Option<Vec<u8>>> {
        match self.range(&format!("/api/v1/files/{id}/lyrics"), 0, MAX_LYRICS) {
            Ok(words) => Ok(Some(words)),
            Err(Error::NotFound(_) | Error::Status(405, _)) => Ok(None),
            Err(e) => Err(e),
        }
    }

    // --- the disc in a drive of the server (PLAY-020) --------------------------

    /// The discs in the drives of the server; none from a server before
    /// API 1.30.
    pub fn discs(&self) -> Result<Vec<crate::model::Disc>> {
        match self.get_json::<crate::model::DiscList>("/api/v1/discs") {
            Ok(l) => Ok(l.discs),
            Err(Error::NotFound(_)) => Ok(Vec::new()),
            Err(e) => Err(e),
        }
    }

    fn disc_clip(id: &str, name: &str) -> String {
        format!("/api/v1/discs/{}/clips/{}", encode(id), encode(name))
    }

    /// Size of clip `name` of disc `id`.
    pub fn disc_clip_size(&self, id: &str, name: &str) -> Result<u64> {
        let url = self.url(&Self::disc_clip(id, name));
        let response = self.send(&|h| h.request(Method::HEAD, &url))?;
        if !response.status().is_success() {
            return Err(status_error(response));
        }
        response
            .headers()
            .get(CONTENT_LENGTH)
            .and_then(|v| v.to_str().ok()?.parse().ok())
            .ok_or_else(|| Error::Decode("no size of the clip".into()))
    }

    /// Bytes `offset..offset + len` of clip `name` of disc `id`.
    pub fn read_disc_clip(&self, id: &str, name: &str, offset: u64, len: u64) -> Result<Vec<u8>> {
        self.range(&Self::disc_clip(id, name), offset, len)
    }

    /// [`read_disc_clip`](Self::read_disc_clip), the bytes as they come.
    pub(crate) fn open_disc_clip(
        &self,
        id: &str,
        name: &str,
        offset: u64,
        len: u64,
    ) -> Result<Body> {
        self.open_range(&Self::disc_clip(id, name), offset, len)
    }

    // --- optimized copies (SRV-012) ---------------------------------------------

    /// Asks the server for an optimized copy of media file `id` at
    /// `bitrate_kbps` (4000 or 8000) for download: a background transcode
    /// into an MP4. Asking again is cheap: it returns the same job while
    /// it runs and the ready copy when it is done. Needs a server with API
    /// 1.7 ([`Error::NotFound`] or HTTP 405 from an older one).
    pub fn optimize(&self, id: i64, bitrate_kbps: u32) -> Result<OptimizedCopy> {
        let url = self.url(&format!("/api/v1/files/{id}/optimize"));
        let body = serde_json::json!({"bitrate_kbps": bitrate_kbps}).to_string();
        read_json(self.send(&|h| {
            h.post(&url)
                .header(CONTENT_TYPE, "application/json")
                .body(body.clone())
        })?)
    }

    /// The optimized copies of media file `id`, one per bit rate.
    pub fn optimized(&self, id: i64) -> Result<Vec<OptimizedCopy>> {
        Ok(self
            .get_json::<OptimizedList>(&format!("/api/v1/files/{id}/optimized"))?
            .copies)
    }

    /// Bytes `offset..offset + len` of the ready optimized copy of media
    /// file `id` (fewer at the end).
    pub fn read_optimized(
        &self,
        id: i64,
        bitrate_kbps: u32,
        offset: u64,
        len: u64,
    ) -> Result<Vec<u8>> {
        self.range(
            &format!("/api/v1/files/{id}/optimized/{bitrate_kbps}"),
            offset,
            len,
        )
    }

    // --- trickplay -----------------------------------------------------------------

    /// The trickplay previews of media file `id` (SRV-024, API 1.9).
    pub fn trickplay(&self, id: i64) -> Result<TrickplayInfo> {
        self.get_json(&format!("/api/v1/files/{id}/trickplay"))
    }

    /// The trickplay preview of media file `id` at `position_ms`; `None`
    /// when there is none for that time yet.
    pub fn trickplay_frame(&self, id: i64, position_ms: u64) -> Result<Option<TrickplayFrame>> {
        let url = self.url(&format!("/api/v1/files/{id}/trickplay/{position_ms}"));
        let response = self.send(&|h| h.get(&url))?;
        if response.status() == StatusCode::NOT_FOUND {
            return Ok(None);
        }
        if !response.status().is_success() {
            return Err(status_error(response));
        }
        let header = |name: &str| {
            response
                .headers()
                .get(name)
                .and_then(|v| v.to_str().ok())
                .map(str::to_owned)
        };
        let position_ms = header("x-trickplay-position")
            .and_then(|v| v.parse().ok())
            .unwrap_or(position_ms);
        let image_id = header("x-trickplay-image-id").and_then(|v| v.parse().ok());
        let crop = header("x-trickplay-crop").and_then(|v| {
            let n: Vec<u32> = v.split(',').filter_map(|p| p.trim().parse().ok()).collect();
            (n.len() == 4).then(|| (n[0], n[1], n[2], n[3]))
        });
        Ok(Some(TrickplayFrame {
            jpeg: read_body(response, MAX_IMAGE)?,
            position_ms,
            crop,
            image_id,
        }))
    }

    // --- progress and profiles ---------------------------------------------------

    /// The media profile of the signed-in user.
    pub fn profile(&self) -> Result<Profile> {
        self.get_json("/api/v1/profile")
    }

    /// Accounts to pick on a device.
    pub fn accounts(&self) -> Result<Vec<Account>> {
        Ok(self.get_json::<Accounts>("/api/v1/auth/profiles")?.users)
    }

    /// Playback history, latest change first; `before` pages by
    /// `updated_ms`.
    pub fn history(&self, before: Option<i64>, limit: u64) -> Result<Vec<Progress>> {
        let mut path = format!("/api/v1/progress?limit={}", limit.max(1));
        if let Some(b) = before {
            path.push_str(&format!("&before={b}"));
        }
        Ok(self.get_json::<ProgressList>(&path)?.items)
    }

    /// Playback state of `media_key`; `None` if never played.
    pub fn progress(&self, media_key: &str) -> Result<Option<Progress>> {
        match self.get_json(&format!("/api/v1/progress/{}", encode(media_key))) {
            Ok(p) => Ok(Some(p)),
            Err(Error::NotFound(_)) => Ok(None),
            Err(e) => Err(e),
        }
    }

    /// Stores a position or a "watched" mark; returns the new state.
    pub fn set_progress(&self, media_key: &str, update: ProgressUpdate) -> Result<Progress> {
        let url = self.url(&format!("/api/v1/progress/{}", encode(media_key)));
        let body = serde_json::to_string(&update).map_err(|e| Error::Decode(e.to_string()))?;
        read_json(self.send(&|h| {
            h.put(&url)
                .header(CONTENT_TYPE, "application/json")
                .body(body.clone())
        })?)
    }
}

impl Client {
    // --- jobs and events (SRV-011) ---------------------------------------------

    /// Queues a job of `kind` with `params` (an object). Returns the job and
    /// whether it is new: the server returns a pending job of the same type
    /// and parameters instead of a second one. Needs an administrator
    /// signed in with a password.
    pub fn create_job(&self, kind: &str, params: serde_json::Value) -> Result<(Job, bool)> {
        let url = self.url("/api/v1/jobs");
        let body = serde_json::json!({"type": kind, "params": params}).to_string();
        let response = self.send(&|h| {
            h.post(&url)
                .header(CONTENT_TYPE, "application/json")
                .body(body.clone())
        })?;
        let new = response.status() == StatusCode::CREATED;
        Ok((read_json(response)?, new))
    }

    /// Scans library `library` of the server (`None`: all of them).
    pub fn scan_library(&self, library: Option<i64>) -> Result<Job> {
        let params = match library {
            Some(id) => serde_json::json!({"library_id": id}),
            None => serde_json::json!({}),
        };
        Ok(self.create_job(crate::jobs::LIBRARY_SCAN, params)?.0)
    }

    /// Jobs in any of `states` (all if empty), in scheduling order.
    pub fn jobs(&self, states: &[&str]) -> Result<Vec<Job>> {
        let mut path = "/api/v1/jobs".to_owned();
        if !states.is_empty() {
            path.push_str(&format!("?state={}", encode(&states.join(","))));
        }
        Ok(self.get_json::<JobList>(&path)?.jobs)
    }

    /// One job.
    pub fn job(&self, id: i64) -> Result<Job> {
        self.get_json(&format!("/api/v1/jobs/{id}"))
    }

    /// Pauses, resumes, cancels or retries a job; returns it after the step.
    pub fn control_job(&self, id: i64, action: JobAction) -> Result<Job> {
        let url = self.url(&format!("/api/v1/jobs/{id}/{}", action.as_str()));
        read_json(self.send(&|h| h.post(&url))?)
    }

    /// Deletes a finished job.
    pub fn delete_job(&self, id: i64) -> Result<()> {
        let url = self.url(&format!("/api/v1/jobs/{id}"));
        let response = self.send(&|h| h.delete(&url))?;
        if response.status().is_success() {
            Ok(())
        } else {
            Err(status_error(response))
        }
    }

    /// Opens the live event stream (`/api/v1/events`). Blocks until the
    /// server accepted it; the first event is [`Event::Hello`].
    ///
    /// [`Event::Hello`]: crate::Event::Hello
    pub fn events(&self) -> Result<EventStream> {
        let (access, generation) = {
            let s = lock(&self.session);
            (s.access.clone(), s.generation)
        };
        let access = match access {
            Some(a) => a,
            None => self.renewed(generation)?,
        };
        let open = |access: &str| {
            crate::jobs::open(
                &self.base,
                self.ws_tls.clone(),
                access,
                self.connect_timeout,
            )
        };
        match open(&access) {
            Ok(stream) => Ok(stream),
            Err(OpenError::Other(e)) => Err(e),
            Err(OpenError::Unauthorized(_)) => {
                let access = self.renewed(generation)?;
                open(&access).map_err(|e| match e {
                    OpenError::Unauthorized(m) => Error::Unauthorized(m),
                    OpenError::Other(e) => e,
                })
            }
        }
    }
}

/// Percent-encodes a path segment or query value (RFC 3986 unreserved
/// characters and `:` stay).
pub(crate) fn encode(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'.' | b'_' | b'~' | b':') {
            out.push(b as char);
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

/// BUG-116: rustls deprecated its ring provider (no post-quantum key
/// exchange); kept on purpose until aws-lc-rs builds on every platform
/// (ADR «TLS: ring до перехода на aws-lc-rs»).
#[allow(deprecated)]
fn ring_provider() -> rustls::crypto::CryptoProvider {
    rustls::crypto::ring::default_provider()
}

#[cfg(test)]
mod tests {
    use super::*;

    /// BUG-717: only a device that never signed in waits for the server.
    #[test]
    fn a_server_too_old_for_devices_says_so() {
        assert_eq!(told(NOT_SIGNED_IN.into(), true), TOO_OLD);
        assert_eq!(told(NOT_SIGNED_IN.into(), false), NOT_SIGNED_IN);
        assert_eq!(told("session revoked".into(), true), "session revoked");
    }

    #[test]
    fn addresses() {
        assert_eq!(
            normalize_address("nas.local").unwrap(),
            "https://nas.local:8487"
        );
        assert_eq!(
            normalize_address(" https://NAS.local/web/ ").unwrap(),
            "https://nas.local:8487"
        );
        assert_eq!(
            normalize_address("192.168.1.5:9000").unwrap(),
            "https://192.168.1.5:9000"
        );
        assert_eq!(
            normalize_address("http://192.168.1.5:8487").unwrap(),
            "http://192.168.1.5:8487"
        );
        assert_eq!(
            normalize_address("[fe80::1]").unwrap(),
            "https://[fe80::1]:8487"
        );
        assert_eq!(
            normalize_address("[fe80::1]:1").unwrap(),
            "https://[fe80::1]:1"
        );
        assert_eq!(
            normalize_address("fd00::5").unwrap(),
            "https://[fd00::5]:8487"
        );
        assert!(normalize_address("ftp://nas").is_err());
        assert!(normalize_address("https://user:pw@nas").is_err());
        assert!(normalize_address("nas:http").is_err());
        assert!(normalize_address("").is_err());
    }

    #[test]
    fn encoding() {
        assert_eq!(encode("tmdb:movie:603"), "tmdb:movie:603");
        assert_eq!(encode("дюна 2"), "%D0%B4%D1%8E%D0%BD%D0%B0%202");
        assert_eq!(encode("a/b?c&d"), "a%2Fb%3Fc%26d");
    }

    #[test]
    fn tokens_do_not_print() {
        let t = Tokens {
            access_token: "secret-a".into(),
            expires_in: 900,
            refresh_token: "secret-r".into(),
            device_id: None,
        };
        let shown = format!("{t:?}");
        assert!(!shown.contains("secret"), "{shown}");
    }
}
