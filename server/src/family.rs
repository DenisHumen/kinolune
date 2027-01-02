// SPDX-License-Identifier: MPL-2.0
//! Family of equal servers (SRV-022, ADR-0193 «Семья серверов»).
//!
//! Servers with the same family key (`[family] key`) are one family: each
//! keeps its own files, user state (progress, watched, lists, profiles of
//! devices) and accounts are shared by all of them, and none is a leader.
//!
//! - **Who is in the family**: whoever knows the key. Members find each
//!   other by mDNS (TXT `fam` = [`FamilyKey::id`], which names the family
//!   without revealing the key) and by `[family] peers`.
//! - **Links**: every member connects to the sync hub (`/api/v1/sync`) of
//!   every other member it knows, as a node of protocol 2 ([`Links`]). The
//!   handshake is mutual: each side proves the key with an HMAC over both
//!   ids, both nonces and the fingerprint of the hub's TLS certificate
//!   ([`FamilyKey::proof`]), so a man in the middle with another
//!   certificate fails both ways and peers need no pinning. A family
//!   `hello` is told apart by its longer nonce ([`is_family_nonce`]).
//! - **User state**: the ops of the node logs (SYNC-017) flow both ways —
//!   version vectors on connect and every `[sync] exchange_secs`, then every new
//!   op as it comes. An op that arrives is journaled, written into the
//!   library and passed on to the devices and the other members of this
//!   server; a duplicate is recognised by its `op_id` and goes no further.
//!   So any topology works and switching any member off only removes
//!   links.
//! - **Accounts**: a `family.accounts` frame ([`AccountsFrame`]) with every
//!   account and tombstone of the sender goes over the same connection
//!   after the handshake and after every change; the receiver merges it
//!   ([`crate::auth::Auth::merge_accounts`]). Devices never get it.
//! - **Who holds what** (SYNC-019): `family.cluster` frames
//!   ([`pa_sync::cluster::ClusterFrame`]) go the same way after the
//!   handshake and every `[sync] exchange_secs`; they decide what the journals may
//!   forget. Clocks are measured with `time` at the same pace.

use std::collections::HashMap;
use std::sync::Arc;
use std::time::Duration;

use futures_util::{SinkExt as _, StreamExt as _};
use pa_discovery::Fingerprint;
use pa_sync::cluster::ClusterFrame;
use pa_sync::nodelog::{Adoption, BasePacer};
use pa_sync::proto::{
    self, Auth as AuthFrame, Hello, Message, ProtoRange, Role, TimeFrame, VvFrame,
};
use serde::{Deserialize, Serialize};
use sha2::{Digest as _, Sha256};
use tokio::io::{AsyncRead, AsyncWrite};
use tokio::sync::{broadcast, mpsc, watch};
use tokio_tungstenite::WebSocketStream;
use tokio_tungstenite::tungstenite::Message as WsMessage;

use crate::auth::Auth;
use crate::auth::store::Accounts;
use crate::stream::{ct_eq, hmac};
use crate::sync::{Hub, Stored};

/// Shortest family key, in characters.
pub const MIN_KEY_LEN: usize = 16;
/// TXT key of the family id in the mDNS announcement.
pub const TXT_FAMILY: &str = "fam";
/// `t` of the accounts frame.
pub const FRAME_ACCOUNTS: &str = "family.accounts";
/// Length of the nonce of a family `hello` (hex); device nonces are 64.
pub const FAMILY_NONCE_LEN: usize = 96;
/// Longest wait before connecting again to a member that is away.
pub const MAX_RETRY: Duration = Duration::from_secs(30);

const CONNECT_TIMEOUT: Duration = Duration::from_secs(5);
const HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(10);
const KEY_DOMAIN: &[u8] = b"kinolune.family.key.v1\0";
const ID_DOMAIN: &[u8] = b"kinolune.family.id.v1\0";
const AUTH_DOMAIN: &[u8] = b"kinolune.family.auth.v1\0";

fn hex(bytes: &[u8]) -> String {
    use std::fmt::Write as _;
    bytes.iter().fold(String::new(), |mut s, b| {
        let _ = write!(s, "{b:02x}");
        s
    })
}

/// Which side of a family connection signs a proof.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Side {
    /// The hub that was connected to.
    Hub,
    /// The member that connected.
    Node,
}

impl Side {
    fn label(self) -> &'static str {
        match self {
            Self::Hub => "hub",
            Self::Node => "node",
        }
    }
}

/// The shared secret of a family.
#[derive(Clone)]
pub struct FamilyKey([u8; 32]);

impl std::fmt::Debug for FamilyKey {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("FamilyKey(<secret>)")
    }
}

impl FamilyKey {
    /// The key of the secret the owner put into `[family] key`.
    pub fn new(secret: &str) -> Self {
        let digest = Sha256::new()
            .chain_update(KEY_DOMAIN)
            .chain_update(secret.trim().as_bytes())
            .finalize();
        let mut key = [0; 32];
        key.copy_from_slice(&digest);
        Self(key)
    }

    /// Public id of the family (TXT `fam`): 16 hex characters, the same on
    /// every member, the key cannot be recovered from it.
    pub fn id(&self) -> String {
        let digest = Sha256::new()
            .chain_update(ID_DOMAIN)
            .chain_update(self.0)
            .finalize();
        hex(&digest[..8])
    }

    /// `auth.sig` of `signer` for `verifier`: HMAC over the side of the
    /// signer, both ids, both nonces (the signer's `hello` first) and the
    /// fingerprint of the hub's certificate (empty without TLS). The side
    /// keeps a hub's proof from being replayed as a connecting member's.
    pub fn proof(
        &self,
        side: Side,
        signer: &str,
        verifier: &str,
        signer_nonce: &str,
        verifier_nonce: &str,
        fingerprint: &str,
    ) -> String {
        let mut message = AUTH_DOMAIN.to_vec();
        for part in [
            side.label(),
            signer,
            verifier,
            signer_nonce,
            verifier_nonce,
            fingerprint,
        ] {
            message.extend_from_slice(&(part.len() as u64).to_be_bytes());
            message.extend_from_slice(part.as_bytes());
        }
        hex(&hmac(&self.0, &message))
    }

    /// Checks a [`FamilyKey::proof`] in constant time.
    #[allow(clippy::too_many_arguments)]
    pub fn verify(
        &self,
        sig: &str,
        side: Side,
        signer: &str,
        verifier: &str,
        signer_nonce: &str,
        verifier_nonce: &str,
        fingerprint: &str,
    ) -> bool {
        let expected = self.proof(
            side,
            signer,
            verifier,
            signer_nonce,
            verifier_nonce,
            fingerprint,
        );
        ct_eq(expected.as_bytes(), sig.as_bytes())
    }
}

/// A fresh nonce for a family `hello` ([`FAMILY_NONCE_LEN`] hex).
pub fn family_nonce() -> String {
    let mut bytes = [0u8; FAMILY_NONCE_LEN / 2];
    getrandom::fill(&mut bytes).expect("system random source");
    hex(&bytes)
}

/// Whether a `hello.nonce` is one of a family member.
pub fn is_family_nonce(nonce: &str) -> bool {
    nonce.len() == FAMILY_NONCE_LEN
}

/// This server as a member of its family.
pub struct Member {
    key: FamilyKey,
    /// Fingerprint of our certificate (empty without TLS).
    fingerprint: String,
    auth: Auth,
    /// Other members we are linked with now or were (SRV-025), by server
    /// id.
    presence: std::sync::Mutex<HashMap<String, Presence>>,
}

/// What this server knows about another member (SRV-025).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Presence {
    /// `host:port` we link to, if we link to it (not when it links to us).
    pub address: Option<String>,
    /// Open connections with it, both ways.
    pub links: u32,
    /// When a connection with it last ended or began (Unix ms).
    pub last_seen_ms: i64,
}

/// Holds a member as connected; dropping it ends that ([`Member::present`]).
pub struct PresenceGuard {
    member: Arc<Member>,
    id: String,
}

impl Drop for PresenceGuard {
    fn drop(&mut self) {
        let mut all = self.member.presence_lock();
        if let Some(p) = all.get_mut(&self.id) {
            p.links = p.links.saturating_sub(1);
            p.last_seen_ms = crate::sync::now_ms();
        }
    }
}

impl Member {
    /// This server in the family of `key`.
    pub fn new(key: FamilyKey, fingerprint: Option<Fingerprint>, auth: Auth) -> Self {
        Self {
            key,
            fingerprint: fingerprint.map(|f| f.to_string()).unwrap_or_default(),
            auth,
            presence: std::sync::Mutex::new(HashMap::new()),
        }
    }

    fn presence_lock(&self) -> std::sync::MutexGuard<'_, HashMap<String, Presence>> {
        self.presence
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    /// Marks the member `server_id` as connected (reached at `address`, if
    /// we linked to it) until the guard is dropped.
    pub fn present(self: &Arc<Self>, server_id: &str, address: Option<&str>) -> PresenceGuard {
        {
            let mut all = self.presence_lock();
            let p = all.entry(server_id.to_owned()).or_default();
            p.links += 1;
            p.last_seen_ms = crate::sync::now_ms();
            if let Some(a) = address {
                p.address = Some(a.to_owned());
            }
        }
        PresenceGuard {
            member: Arc::clone(self),
            id: server_id.to_owned(),
        }
    }

    /// The other members this server has been linked with, by server id.
    pub fn presence(&self) -> HashMap<String, Presence> {
        self.presence_lock().clone()
    }

    /// Forgets a member that is not connected; `false` if it is.
    pub fn forget(&self, server_id: &str) -> bool {
        let mut all = self.presence_lock();
        if all.get(server_id).is_some_and(|p| p.links > 0) {
            return false;
        }
        all.remove(server_id);
        true
    }

    /// The family key.
    pub fn key(&self) -> &FamilyKey {
        &self.key
    }

    /// Fingerprint of our certificate, as bound into the proofs of
    /// connections to our hub.
    pub fn fingerprint(&self) -> &str {
        &self.fingerprint
    }

    /// The accounts of this server.
    pub fn auth(&self) -> &Auth {
        &self.auth
    }

    /// The accounts frame of this server. Blocking.
    pub fn accounts_frame(&self) -> Option<String> {
        accounts_frame(&self.auth)
    }

    /// Merges an accounts frame from another member. Blocking.
    pub fn merge_frame(&self, frame: &AccountsFrame) {
        if let Err(e) = self.auth.merge_accounts(&frame.accounts) {
            tracing::warn!(error = %e, "family: accounts not merged");
        }
    }
}

/// The accounts frame of `auth`. Blocking.
fn accounts_frame(auth: &Auth) -> Option<String> {
    {
        match auth.export_accounts() {
            Ok(accounts) => serde_json::to_string(&AccountsFrame::new(accounts)).ok(),
            Err(e) => {
                tracing::warn!(error = %e, "family: accounts not read");
                None
            }
        }
    }
}

/// `family.accounts`: every account and tombstone of the sender.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AccountsFrame {
    /// [`FRAME_ACCOUNTS`].
    pub t: String,
    /// The accounts.
    #[serde(flatten)]
    pub accounts: Accounts,
}

impl AccountsFrame {
    /// The frame of `accounts`.
    pub fn new(accounts: Accounts) -> Self {
        Self {
            t: FRAME_ACCOUNTS.to_owned(),
            accounts,
        }
    }

    /// Parses `text` if it is an accounts frame.
    pub fn parse(text: &str) -> Option<Self> {
        serde_json::from_str::<Self>(text)
            .ok()
            .filter(|f| f.t == FRAME_ACCOUNTS)
    }
}

/// Another member to connect to.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct Peer {
    /// `host:port`.
    pub address: String,
    /// HTTPS (the default) or plain HTTP.
    pub tls: bool,
}

impl Peer {
    /// A peer from `[family] peers`: `host:port`, `https://host:port` or
    /// `http://host:port`; the default port is 8487, without a scheme the
    /// peer speaks what we do (`tls`).
    pub fn parse(text: &str, tls: bool) -> Option<Self> {
        let default_tls = tls;
        let text = text.trim().trim_end_matches('/');
        let (tls, rest) = if let Some(rest) = text.strip_prefix("https://") {
            (true, rest)
        } else if let Some(rest) = text.strip_prefix("http://") {
            (false, rest)
        } else {
            (default_tls, text)
        };
        if rest.is_empty() || rest.contains('/') {
            return None;
        }
        let has_port = match rest.rsplit_once(':') {
            Some((host, port)) => {
                !host.is_empty() && !port.is_empty() && port.bytes().all(|b| b.is_ascii_digit())
                    // A bare IPv6 address has colons too.
                    && (!host.contains(':') || host.ends_with(']'))
            }
            None => false,
        };
        let address = if has_port {
            rest.to_owned()
        } else {
            format!("{rest}:{}", crate::config::DEFAULT_PORT)
        };
        Some(Self { address, tls })
    }
}

/// Why a link ended.
#[derive(Debug, thiserror::Error)]
enum LinkError {
    #[error("connect: {0}")]
    Connect(String),
    #[error("websocket: {0}")]
    Socket(#[from] tokio_tungstenite::tungstenite::Error),
    #[error("{0}")]
    Protocol(&'static str),
    #[error("not in our family")]
    Refused,
}

/// The links of this server to the other members; stop them with
/// [`Links::stop`].
pub struct Links {
    stop: watch::Sender<bool>,
    add: mpsc::UnboundedSender<(String, Peer)>,
    manager: tokio::task::JoinHandle<()>,
}

impl Links {
    /// Starts a link to each of `peers` and to every member that
    /// [`Links::add`] names later.
    pub fn start(hub: Hub, member: Arc<Member>, peers: Vec<Peer>) -> Self {
        let (stop, stopped) = watch::channel(false);
        let (add, mut added) = mpsc::unbounded_channel::<(String, Peer)>();
        for peer in peers {
            let _ = add.send((peer.address.clone(), peer));
        }
        let manager = tokio::spawn(async move {
            let mut links: HashMap<String, tokio::task::JoinHandle<()>> = HashMap::new();
            let mut stopped_rx = stopped.clone();
            loop {
                tokio::select! {
                    next = added.recv() => {
                        let Some((key, peer)) = next else { break };
                        if links.get(&key).is_some_and(|h| !h.is_finished()) {
                            continue;
                        }
                        tracing::info!(peer = %peer.address, "family: linking to a member");
                        let task = tokio::spawn(link(
                            hub.clone(),
                            Arc::clone(&member),
                            peer,
                            stopped.clone(),
                        ));
                        links.insert(key, task);
                    }
                    () = async { let _ = stopped_rx.wait_for(|s| *s).await; } => break,
                }
            }
            for (_, task) in links {
                let _ = task.await;
            }
        });
        Self { stop, add, manager }
    }

    /// Links to `peer` (known as `key`, e.g. its server id) unless a link
    /// is already running.
    pub fn add(&self, key: String, peer: Peer) {
        let _ = self.add.send((key, peer));
    }

    /// A sender for [`Links::add`] from other tasks.
    pub fn adder(&self) -> mpsc::UnboundedSender<(String, Peer)> {
        self.add.clone()
    }

    /// Closes every link and waits for them.
    pub async fn stop(self) {
        self.stop.send_replace(true);
        let _ = self.manager.await;
    }
}

/// Keeps one link up: connects, serves, waits and connects again.
async fn link(hub: Hub, member: Arc<Member>, peer: Peer, mut stop: watch::Receiver<bool>) {
    let mut wait = Duration::from_millis(500);
    loop {
        if *stop.borrow() {
            return;
        }
        let started = std::time::Instant::now();
        let result = tokio::select! {
            r = session(&hub, &member, &peer, stop.clone()) => r,
            () = async { let _ = stop.wait_for(|s| *s).await; } => return,
        };
        match result {
            Ok(()) => tracing::info!(peer = %peer.address, "family: link closed"),
            Err(LinkError::Refused) => {
                tracing::warn!(peer = %peer.address, "family: the peer is not in our family");
                wait = MAX_RETRY;
            }
            Err(e) => tracing::debug!(peer = %peer.address, error = %e, "family: link down"),
        }
        if started.elapsed() > Duration::from_secs(30) {
            wait = Duration::from_millis(500);
        }
        tokio::select! {
            () = tokio::time::sleep(wait) => {}
            () = async { let _ = stop.wait_for(|s| *s).await; } => return,
        }
        wait = (wait * 2).min(MAX_RETRY);
    }
}

/// Accepts any certificate: the family proof binds the fingerprint that
/// this connection saw (handshake signatures are still checked).
#[derive(Debug)]
struct AnyCertificate(Arc<rustls::crypto::CryptoProvider>);

impl rustls::client::danger::ServerCertVerifier for AnyCertificate {
    fn verify_server_cert(
        &self,
        _end_entity: &rustls::pki_types::CertificateDer<'_>,
        _intermediates: &[rustls::pki_types::CertificateDer<'_>],
        _server_name: &rustls::pki_types::ServerName<'_>,
        _ocsp_response: &[u8],
        _now: rustls::pki_types::UnixTime,
    ) -> Result<rustls::client::danger::ServerCertVerified, rustls::Error> {
        Ok(rustls::client::danger::ServerCertVerified::assertion())
    }

    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &rustls::pki_types::CertificateDer<'_>,
        dss: &rustls::DigitallySignedStruct,
    ) -> Result<rustls::client::danger::HandshakeSignatureValid, rustls::Error> {
        rustls::crypto::verify_tls12_signature(
            message,
            cert,
            dss,
            &self.0.signature_verification_algorithms,
        )
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &rustls::pki_types::CertificateDer<'_>,
        dss: &rustls::DigitallySignedStruct,
    ) -> Result<rustls::client::danger::HandshakeSignatureValid, rustls::Error> {
        rustls::crypto::verify_tls13_signature(
            message,
            cert,
            dss,
            &self.0.signature_verification_algorithms,
        )
    }

    fn supported_verify_schemes(&self) -> Vec<rustls::SignatureScheme> {
        self.0.signature_verification_algorithms.supported_schemes()
    }
}

fn client_config() -> Result<rustls::ClientConfig, rustls::Error> {
    let provider = Arc::new(ring_provider());
    Ok(
        rustls::ClientConfig::builder_with_provider(Arc::clone(&provider))
            .with_safe_default_protocol_versions()?
            .dangerous()
            .with_custom_certificate_verifier(Arc::new(AnyCertificate(provider)))
            .with_no_client_auth(),
    )
}

/// One connection to a member's hub.
async fn session(
    hub: &Hub,
    member: &Arc<Member>,
    peer: &Peer,
    stop: watch::Receiver<bool>,
) -> Result<(), LinkError> {
    let tcp = tokio::time::timeout(
        CONNECT_TIMEOUT,
        tokio::net::TcpStream::connect(&peer.address),
    )
    .await
    .map_err(|_| LinkError::Connect("timed out".into()))?
    .map_err(|e| LinkError::Connect(e.to_string()))?;
    let _ = tcp.set_nodelay(true);
    let host = peer
        .address
        .rsplit_once(':')
        .map_or(peer.address.as_str(), |(h, _)| h);
    if peer.tls {
        let config = client_config().map_err(|e| LinkError::Connect(e.to_string()))?;
        let name = rustls::pki_types::ServerName::try_from(
            host.trim_start_matches('[')
                .trim_end_matches(']')
                .to_owned(),
        )
        .unwrap_or_else(|_| {
            rustls::pki_types::ServerName::try_from("localhost").expect("a valid name")
        });
        let tls = tokio::time::timeout(
            CONNECT_TIMEOUT,
            tokio_rustls::TlsConnector::from(Arc::new(config)).connect(name, tcp),
        )
        .await
        .map_err(|_| LinkError::Connect("TLS timed out".into()))?
        .map_err(|e| LinkError::Connect(e.to_string()))?;
        let fingerprint = tls
            .get_ref()
            .1
            .peer_certificates()
            .and_then(|c| c.first())
            .map(|c| Fingerprint::of_der(c).to_string())
            .unwrap_or_default();
        let url = format!("wss://{}{}", peer.address, crate::sync::PATH);
        let (ws, _) = tokio_tungstenite::client_async(url, tls).await?;
        run(hub, member, ws, &fingerprint, &peer.address, stop).await
    } else {
        let url = format!("ws://{}{}", peer.address, crate::sync::PATH);
        let (ws, _) = tokio_tungstenite::client_async(url, tcp).await?;
        run(hub, member, ws, "", &peer.address, stop).await
    }
}

async fn send<S>(ws: &mut WebSocketStream<S>, msg: &Message) -> Result<(), LinkError>
where
    S: AsyncRead + AsyncWrite + Unpin,
{
    let text = proto::encode(msg).map_err(|_| LinkError::Protocol("encode"))?;
    ws.send(WsMessage::Text(text.into())).await?;
    Ok(())
}

/// Next text frame; `None` when the hub closed.
async fn recv<S>(ws: &mut WebSocketStream<S>) -> Result<Option<String>, LinkError>
where
    S: AsyncRead + AsyncWrite + Unpin,
{
    while let Some(msg) = ws.next().await {
        match msg? {
            WsMessage::Text(text) => return Ok(Some(text.as_str().to_owned())),
            WsMessage::Close(_) => return Ok(None),
            _ => {}
        }
    }
    Ok(None)
}

async fn recv_message<S>(ws: &mut WebSocketStream<S>) -> Result<Option<Message>, LinkError>
where
    S: AsyncRead + AsyncWrite + Unpin,
{
    loop {
        let Some(text) = recv(ws).await? else {
            return Ok(None);
        };
        if let Ok(msg) = proto::decode(&text) {
            return Ok(Some(msg));
        }
    }
}

/// The family handshake as the connecting side, then the exchange.
async fn run<S>(
    hub: &Hub,
    member: &Arc<Member>,
    mut ws: WebSocketStream<S>,
    fingerprint: &str,
    address: &str,
    mut stop: watch::Receiver<bool>,
) -> Result<(), LinkError>
where
    S: AsyncRead + AsyncWrite + Unpin,
{
    // Subscribe first: nothing published during the handshake is lost.
    let mut frames = hub.frames();
    let mut accounts = member.auth.account_changes();
    let me = hub.hub_id().to_owned();
    let nonce = family_nonce();
    let theirs = tokio::time::timeout(HANDSHAKE_TIMEOUT, async {
        loop {
            match recv_message(&mut ws).await? {
                Some(Message::Hello(h)) => return Ok(h),
                Some(_) => {}
                None => return Err(LinkError::Protocol("closed before hello")),
            }
        }
    })
    .await
    .map_err(|_| LinkError::Protocol("no hello"))??;
    let hub_nonce = theirs.nonce.clone().ok_or(LinkError::Refused)?;
    send(
        &mut ws,
        &Message::Hello(Hello {
            proto: ProtoRange::LOCAL,
            device_id: me.clone(),
            role: Role::Hub,
            cursor: None,
            head: None,
            nonce: Some(nonce.clone()),
            vv: Some(hub.vector()),
            restored: None,
        }),
    )
    .await?;
    let sig = tokio::time::timeout(HANDSHAKE_TIMEOUT, async {
        loop {
            match recv_message(&mut ws).await? {
                Some(Message::Auth(a)) => return Ok(a.sig),
                Some(Message::Error(_)) | None => return Err(LinkError::Refused),
                Some(_) => {}
            }
        }
    })
    .await
    .map_err(|_| LinkError::Protocol("no auth"))??;
    let peer_id = theirs.device_id.clone();
    if !member.key.verify(
        &sig,
        Side::Hub,
        &peer_id,
        &me,
        &hub_nonce,
        &nonce,
        fingerprint,
    ) {
        let _ = ws.close(None).await;
        return Err(LinkError::Refused);
    }
    let sig = member
        .key
        .proof(Side::Node, &me, &peer_id, &nonce, &hub_nonce, fingerprint);
    send(&mut ws, &Message::Auth(AuthFrame { sig })).await?;
    tracing::info!(peer = %peer_id, "family: linked");
    let _presence = member.present(&peer_id, Some(address));

    // What the member lacks, then our accounts and the member list.
    let mut remote = Remote {
        version: proto::negotiate(ProtoRange::LOCAL, theirs.proto).unwrap_or(1),
        id: peer_id,
        link_id: hub.next_conn_id(),
        adoption: Adoption::default(),
        base_sent: BasePacer::default(),
    };
    let link_id = remote.link_id;
    if let Some(vv) = &theirs.vv {
        for msg in hub.catch_up(vv, &mut remote.base_sent) {
            send(&mut ws, &msg).await?;
        }
        hub.heard(&remote.id, remote.version, vv).await;
    }
    send_accounts(&mut ws, member).await?;
    send_cluster(&mut ws, hub).await?;

    let mut anti_entropy = tokio::time::interval(hub.exchange_every());
    anti_entropy.tick().await;
    loop {
        tokio::select! {
            text = recv(&mut ws) => {
                let Some(text) = text? else { return Ok(()) };
                handle(hub, member, &mut ws, &mut remote, &text).await?;
            }
            frame = frames.recv() => match frame {
                Ok(event) if event.from != link_id => {
                    // Ops only; playback and the rest are for devices.
                    if let Ok(Message::Op(op)) = proto::decode(event.frame.as_str()) {
                        send(&mut ws, &Message::Op(proto::OpFrame { seq: None, ..op })).await?;
                    }
                }
                Ok(_) => {}
                Err(broadcast::error::RecvError::Lagged(_)) => {
                    // Start over: the handshake exchanges vectors again.
                    return Err(LinkError::Protocol("fell behind"));
                }
                Err(broadcast::error::RecvError::Closed) => return Ok(()),
            },
            changed = accounts.recv() => match changed {
                Ok(()) | Err(broadcast::error::RecvError::Lagged(_)) => {
                    send_accounts(&mut ws, member).await?;
                }
                Err(broadcast::error::RecvError::Closed) => return Ok(()),
            },
            _ = anti_entropy.tick() => {
                send(&mut ws, &Message::Vv(VvFrame { vv: hub.vector() })).await?;
                for gap in hub.gaps() {
                    send(&mut ws, &Message::Want(gap)).await?;
                }
                send_cluster(&mut ws, hub).await?;
            }
            () = async { let _ = stop.wait_for(|s| *s).await; } => {
                let _ = ws.close(None).await;
                return Ok(());
            }
        }
    }
}

async fn send_accounts<S>(ws: &mut WebSocketStream<S>, member: &Member) -> Result<(), LinkError>
where
    S: AsyncRead + AsyncWrite + Unpin,
{
    let auth = member.auth.clone();
    let frame = tokio::task::spawn_blocking(move || accounts_frame(&auth))
        .await
        .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()));
    if let Some(frame) = frame {
        ws.send(WsMessage::Text(frame.into())).await?;
    }
    Ok(())
}

/// The member at the other end of a link.
struct Remote {
    id: String,
    version: u16,
    /// Our id of this link among the connections of the hub.
    link_id: u64,
    /// The compacted part of its logs, while it comes (SYNC-019).
    adoption: Adoption,
    /// When it got ours.
    base_sent: BasePacer,
}

/// Who is in the family and what each holds (SYNC-019), and a question
/// about the member's clock (SYNC-018).
async fn send_cluster<S>(ws: &mut WebSocketStream<S>, hub: &Hub) -> Result<(), LinkError>
where
    S: AsyncRead + AsyncWrite + Unpin,
{
    for frame in hub.cluster_frames() {
        ws.send(WsMessage::Text(frame.into())).await?;
    }
    let ask = TimeFrame::ask(pa_sync::hlc::system_ms());
    send(ws, &Message::Time(ask)).await
}

/// A frame from the member's hub.
async fn handle<S>(
    hub: &Hub,
    member: &Member,
    ws: &mut WebSocketStream<S>,
    remote: &mut Remote,
    text: &str,
) -> Result<(), LinkError>
where
    S: AsyncRead + AsyncWrite + Unpin,
{
    // When the answer about the clock came, before decoding.
    let came_ms = pa_sync::hlc::system_ms();
    let msg = match proto::decode(text) {
        Ok(msg) => msg,
        Err(_) => return Ok(()),
    };
    match msg {
        Message::Op(frame) => match hub
            .ingest(frame, remote.link_id, None, &mut remote.adoption)
            .await
        {
            Ok(Stored::Kept { gap: Some(gap), .. }) => send(ws, &Message::Want(gap)).await?,
            Ok(Stored::Refused(want)) => send(ws, &Message::Want(want)).await?,
            Ok(Stored::Kept { .. } | Stored::Known(_)) => {}
            Err(e) => tracing::warn!(error = %e, "family: op not stored"),
        },
        Message::Want(range) => {
            for e in hub.range(&range) {
                send(ws, &Message::Op(e.frame())).await?;
            }
        }
        Message::Vv(v) => {
            for msg in hub.catch_up(&v.vv, &mut remote.base_sent) {
                send(ws, &msg).await?;
            }
            hub.heard(&remote.id, remote.version, &v.vv).await;
        }
        Message::Base(b) => {
            if remote.adoption.frame(&b) {
                let adoption = std::mem::take(&mut remote.adoption);
                if let Err(e) = hub.adopt(adoption).await {
                    tracing::error!(error = %e, "family: base not stored");
                }
            }
        }
        Message::Time(t) => {
            if let Some(sample) = t.sample(came_ms) {
                pa_sync::skew::ClusterTime::global().sample(&remote.id, sample, came_ms);
            }
        }
        Message::Unknown => {
            if let Some(frame) = ClusterFrame::parse(text) {
                hub.take_cluster(&frame).await;
            } else if let Some(frame) = AccountsFrame::parse(text) {
                let auth = member.auth.clone();
                tokio::task::spawn_blocking(move || {
                    if let Err(e) = auth.merge_accounts(&frame.accounts) {
                        tracing::warn!(error = %e, "family: accounts not merged");
                    }
                })
                .await
                .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()));
            }
        }
        Message::Error(e) if e.code == proto::code::UNAUTHORIZED => return Err(LinkError::Refused),
        _ => {}
    }
    Ok(())
}

/// Finds members of the family on the LAN (mDNS TXT `fam`) and hands them
/// to `links`. Runs on its own thread until `stop`.
pub fn discover(
    mdns: &pa_discovery::MdnsConfig,
    own_id: &str,
    family_id: String,
    links: mpsc::UnboundedSender<(String, Peer)>,
    mut stop: watch::Receiver<bool>,
) -> Result<(), String> {
    use pa_discovery::{Discovery, DiscoveryEvent, MdnsBackend, ServiceKind};
    let backend = MdnsBackend::with_config(mdns.clone()).map_err(|e| e.to_string())?;
    let mut discovery = Discovery::new(backend, [own_id.to_owned()]);
    discovery
        .browse([ServiceKind::Server])
        .map_err(|e| e.to_string())?;
    let events = discovery.subscribe();
    let own_id = own_id.to_owned();
    std::thread::Builder::new()
        .name("family-discovery".into())
        .spawn(move || {
            loop {
                if *stop.borrow_and_update() {
                    break;
                }
                match events.recv_timeout(Duration::from_millis(500)) {
                    Ok(DiscoveryEvent::Found(s) | DiscoveryEvent::Updated(s)) => {
                        let Some(id) = s.txt.get("id") else { continue };
                        if id == own_id || s.txt.get(TXT_FAMILY) != Some(family_id.as_str()) {
                            continue;
                        }
                        let Some(ip) = s.primary_address() else {
                            continue;
                        };
                        let peer = Peer {
                            address: std::net::SocketAddr::new(ip, s.port).to_string(),
                            tls: s.txt.get("fp").is_some(),
                        };
                        tracing::info!(server = id, address = %peer.address, "family: member found on the LAN");
                        if links.send((format!("id:{id}"), peer)).is_err() {
                            break;
                        }
                    }
                    Ok(_) | Err(std::sync::mpsc::RecvTimeoutError::Timeout) => {}
                    Err(std::sync::mpsc::RecvTimeoutError::Disconnected) => break,
                }
            }
            discovery.shutdown();
        })
        .map_err(|e| e.to_string())?;
    Ok(())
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

    #[test]
    fn proofs_bind_ids_nonces_and_the_certificate() {
        let key = FamilyKey::new("correct horse battery staple");
        let h = Side::Hub;
        let sig = key.proof(h, "a", "b", "n1", "n2", "sha256:00");
        assert_eq!(sig.len(), 64);
        assert!(key.verify(&sig, h, "a", "b", "n1", "n2", "sha256:00"));
        assert!(!key.verify(&sig, Side::Node, "a", "b", "n1", "n2", "sha256:00"));
        assert!(!key.verify(&sig, h, "b", "a", "n1", "n2", "sha256:00"));
        assert!(!key.verify(&sig, h, "a", "b", "n2", "n1", "sha256:00"));
        assert!(!key.verify(&sig, h, "a", "b", "n1", "n2", "sha256:01"));
        let other = FamilyKey::new("another family key");
        assert!(!other.verify(&sig, h, "a", "b", "n1", "n2", "sha256:00"));
        // Length prefixes: moving a character between parts changes it.
        assert_ne!(
            key.proof(h, "ab", "c", "", "", ""),
            key.proof(h, "a", "bc", "", "", "")
        );
    }

    #[test]
    fn family_id_is_stable_and_does_not_show_the_key() {
        let a = FamilyKey::new("  correct horse battery staple ");
        let b = FamilyKey::new("correct horse battery staple");
        assert_eq!(a.id(), b.id(), "surrounding spaces do not count");
        assert_eq!(a.id().len(), 16);
        assert!(!a.id().contains("horse"));
        assert_ne!(a.id(), FamilyKey::new("another family key").id());
        assert!(!format!("{a:?}").contains("horse"));
    }

    #[test]
    fn family_nonces_are_told_apart_from_device_nonces() {
        let n = family_nonce();
        assert!(is_family_nonce(&n));
        assert!(n.bytes().all(|b| b.is_ascii_hexdigit()));
        assert!(!is_family_nonce(&"a".repeat(64)));
    }

    #[test]
    fn peers_parse() {
        let p = |s| Peer::parse(s, true);
        assert_eq!(
            p("nas.local"),
            Some(Peer {
                address: "nas.local:8487".into(),
                tls: true
            })
        );
        assert_eq!(
            p("http://10.0.0.5:9000/"),
            Some(Peer {
                address: "10.0.0.5:9000".into(),
                tls: false
            })
        );
        assert_eq!(
            p("https://[fd00::1]:8487").unwrap().address,
            "[fd00::1]:8487"
        );
        assert_eq!(p("[fd00::1]").unwrap().address, "[fd00::1]:8487");
        assert!(!Peer::parse("nas:1", false).unwrap().tls);
        assert_eq!(p(""), None);
        assert_eq!(p("nas/path"), None);
    }

    #[test]
    fn accounts_frames_round_trip() {
        let frame = AccountsFrame::new(Accounts::default());
        let text = serde_json::to_string(&frame).unwrap();
        assert!(text.contains("\"t\":\"family.accounts\""));
        assert!(AccountsFrame::parse(&text).is_some());
        assert!(AccountsFrame::parse(r#"{"t":"op"}"#).is_none());
        // Devices see an unknown message and ignore it.
        assert!(matches!(proto::decode(&text), Ok(Message::Unknown)));
    }
}
