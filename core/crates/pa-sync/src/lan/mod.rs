// SPDX-License-Identifier: MPL-2.0
//! LAN P2P transport of sync (SYNC-006, feature `lan`): devices of one
//! family find each other over mDNS (`_alpha-sync._tcp`, ADR-0019), elect a
//! hub and speak [`proto`](crate::proto) over WebSocket on TLS 1.3 bound to
//! the pairing keys ([`tls`]). No project servers: the hub is whichever
//! device of the user is on (server, desktop, TV, phone — [`election`]).
//!
//! Every [`LanNode`] listens and keeps a [`Journal`](crate::proto::Journal)
//! of every op it has seen, and dials the elected hub. If devices disagree
//! about the hub for a moment (one has not seen a peer yet), ops still flow:
//! each node relays between its upstream and its downstream links, and
//! `op_id` / HLC deduplication stops loops. When the hub's link breaks
//! (closed socket, or no frame for [`LanConfig::dead_after`]) the device
//! marks it dead and dials the next best one, while it keeps retrying the
//! dead one in the background with capped exponential backoff
//! ([`LanConfig::dead_retry`]); a hub that answers again (for example one
//! restarted at the same address) takes over at once. On a new hub it pushes every
//! op the hub has not acknowledged and pulls what it lacks, so the family
//! converges whatever the order of failures.
//!
//! The node does not own the library: it reports [`LanEvent`]s, and the app
//! applies received ops ([`Replica::receive`](crate::Replica::receive),
//! [`library::apply`](crate::library)), acks its outbox on
//! [`LanEvent::Acked`], and shows "continue on this device" from
//! [`LanEvent::Playback`]. On start the app publishes its outbox
//! ([`outbox::due`](crate::outbox::due)) with [`LanNode::publish`].
//!
//! [`backend::LanBackend`] is the same node behind the common
//! [`SyncBackend`](crate::backend::SyncBackend) interface (SUB-004).
//!
//! [`pair`] runs pairing by QR code or 6-digit code between two apps, and
//! [`service::SyncService`] ties identity, family, pairing and the node
//! together for one app (UI-019).

pub mod backend;
pub mod election;
pub mod folder_trust;
pub mod join;
pub mod join_away;
pub mod pair;
pub mod requests;
pub mod server;
pub mod service;
pub mod tls;

mod conn;
mod state;

use std::net::SocketAddr;
use std::sync::atomic::Ordering;
use std::sync::{Arc, Weak};
use std::time::{Duration, Instant};

use pa_discovery::{Announcement, DeviceClass, DiscoveryEvent, PeerTxt, ServiceKind};
use pa_pairing::Family;
use tokio::net::TcpListener;
use tokio::sync::mpsc;
use tokio::task::{JoinHandle, JoinSet};

use crate::chat::ChatFrame;
use crate::input::InputFrame;
use crate::music::MusicFrame;
use crate::proto::{AccountMark, Message, PROTOCOL_VERSION, PlaybackUpdate, Takeover};
use crate::remote::RemoteFrame;
use crate::skew::ClusterTime;
use crate::twitch_watch::TwitchWatchFrame;
use crate::upload::UploadFrame;
use crate::{Error, Op, OpId};
use conn::Served;
use election::Hub;
use server::ServerAddress;
use state::{Shared, Source};

/// Most inbound links (handshakes included) a node keeps at once.
pub const MAX_LINKS: usize = 256;

/// Settings of a [`LanNode`].
#[derive(Debug, Clone)]
pub struct LanConfig {
    /// Device class for the hub election and TXT `dev`.
    pub class: DeviceClass,
    /// Display name for TXT `name`.
    pub name: Option<String>,
    /// Where to listen; port 0 picks a free one (announced over mDNS).
    pub bind: SocketAddr,
    /// A WebSocket ping is sent this often on every link.
    pub ping_interval: Duration,
    /// A link with no frame for this long is dead.
    pub dead_after: Duration,
    /// A dead hub is not elected again for this long, unless it re-announces
    /// with a new address or completes a handshake with this device (a
    /// background retry, or it dialed us). Also the longest delay between
    /// background retries.
    pub dead_cooldown: Duration,
    /// First delay before a dead hub is retried in the background; it
    /// doubles after each failed retry, up to [`dead_cooldown`](Self::dead_cooldown).
    pub dead_retry: Duration,
    /// Limit for TCP connect, TLS, WebSocket upgrade and `hello`/`auth`.
    pub handshake_timeout: Duration,
    /// How long the last `pb.update` per title is replayed to devices that
    /// connect (docs/api/sync-protocol.md §4, item 5).
    pub playback_ttl: Duration,
    /// How often the election is re-evaluated.
    pub tick: Duration,
    /// How often a link of protocol 2 runs anti-entropy (SYNC-017): the
    /// version vector, the holes still open and the state digest.
    pub anti_entropy: Duration,
    /// How often a link measures the clock offset to its peer (SYNC-018);
    /// the first measurement is right after the handshake.
    pub measure: Duration,
    /// The cluster time the offsets go to ([`ClusterTime::global`] unless a
    /// test simulates a node with another clock).
    pub time: ClusterTime,
    /// When the library of this device last lost user data (Unix ms,
    /// LIB-030), 0: never. Told to the peers in `hello`.
    pub restored: u64,
    /// Ways to the user's servers when none of their addresses answers
    /// (away from home); `None`: only the addresses.
    pub routes: Option<server::ServerRoutes>,
    /// The longest delay between two questions to `routes`: each may open a
    /// tunnel, and a phone away from home has a battery.
    pub routes_retry: Duration,
}

impl LanConfig {
    /// Defaults for a device of `class`: a free port on every interface,
    /// a 2 s ping and a 6 s dead timeout, so a lost hub is replaced in
    /// well under 10 s.
    pub fn new(class: DeviceClass) -> Self {
        Self {
            class,
            name: None,
            bind: SocketAddr::from(([0, 0, 0, 0], 0)),
            ping_interval: Duration::from_secs(2),
            dead_after: Duration::from_secs(6),
            dead_cooldown: Duration::from_secs(20),
            dead_retry: Duration::from_secs(1),
            handshake_timeout: Duration::from_secs(5),
            playback_ttl: Duration::from_secs(600),
            tick: Duration::from_millis(250),
            anti_entropy: Duration::from_millis(crate::nodelog::DIGEST_INTERVAL_MS),
            measure: Duration::from_millis(crate::skew::MEASURE_INTERVAL_MS),
            time: ClusterTime::global().clone(),
            restored: 0,
            routes: None,
            routes_retry: Duration::from_secs(120),
        }
    }
}

/// What the node reports to the app.
#[derive(Debug, Clone, PartialEq)]
pub enum LanEvent {
    /// A new op from another device: apply it.
    Op(Op),
    /// The hub holds our op: remove it from the outbox. A LAN hub keeps its
    /// journal in memory, so an op acked here is lost only if the hub and
    /// every device it reached restart before passing it on. In a family
    /// with a server only the server's word counts (SYNC-023): it may be
    /// out of reach while the hub is not.
    Acked(OpId),
    /// What another device is playing now (instant resume).
    Playback(PlaybackUpdate),
    /// Another device started playing a title: pause it here if allowed.
    Takeover(Takeover),
    /// A frame of a remote input session of another device (UI-027).
    Input(InputFrame),
    /// A music handoff frame of another device (MUS-015).
    Music(MusicFrame),
    /// A watched Twitch stream of another device (TWI-038).
    TwitchWatch(TwitchWatchFrame),
    /// History of chat of another device (TWI-053).
    Chat(ChatFrame),
    /// A player's state or a command of a remote (UI-050).
    Remote(RemoteFrame),
    /// Live upload progress, a subscription or a cancel request of
    /// another device (LIB-028).
    Upload(UploadFrame),
    /// The hub answered a `pull` in full: every op of the answer was
    /// reported before this.
    Pulled,
    /// [`LanNode::mark`]: everything reported before it has been read.
    Mark(u64),
    /// The hub changed: `Some(id)` is connected, `None` means this device
    /// is the hub (or alone).
    HubChanged(Option<String>),
    /// The link to the user's server with this id (SYNC-023) is up or gone.
    ServerLink(String, bool),
    /// The server `new` of the family answered where `old` was (SUB-043):
    /// the user set it up anew.
    ServerReplaced { old: String, new: String },
    /// The roster or the family key changed: save the family.
    FamilyChanged,
    /// This device was revoked: forget the family; the node stops talking.
    Revoked,
}

/// One device in LAN sync. Dropping it closes every link.
pub struct LanNode {
    shared: Arc<Shared>,
    local_addr: SocketAddr,
    _listener: AbortOnDrop,
    _supervisor: AbortOnDrop,
    _servers: AbortOnDrop,
}

impl LanNode {
    /// Starts listening and electing. Events go to the returned receiver.
    pub async fn start(
        config: LanConfig,
        family: Family,
    ) -> std::io::Result<(Self, mpsc::UnboundedReceiver<LanEvent>)> {
        let listener = TcpListener::bind(config.bind).await?;
        let local_addr = listener.local_addr()?;
        let (events, rx) = mpsc::unbounded_channel();
        let shared = Arc::new(Shared::new(config, family, events)?);
        let listener = AbortOnDrop(tokio::spawn(accept_loop(Arc::clone(&shared), listener)));
        let supervisor = AbortOnDrop(tokio::spawn(supervise(Arc::downgrade(&shared))));
        let servers = AbortOnDrop(tokio::spawn(supervise_servers(Arc::downgrade(&shared))));
        Ok((
            Self {
                shared,
                local_addr,
                _listener: listener,
                _supervisor: supervisor,
                _servers: servers,
            },
            rx,
        ))
    }

    /// Listening address (the port to announce).
    pub fn local_addr(&self) -> SocketAddr {
        self.local_addr
    }

    /// This device's id.
    pub fn device_id(&self) -> &str {
        &self.shared.device_id
    }

    /// TXT of this device's `_alpha-sync._tcp` announcement; `fp` is the
    /// pairing fingerprint of its signing key.
    pub fn peer_txt(&self) -> PeerTxt {
        PeerTxt {
            id: self.shared.device_id.clone(),
            protocol_version: u32::from(PROTOCOL_VERSION),
            device_class: self.shared.config.class,
            name: self.shared.config.name.clone(),
            fingerprint: Some(
                self.shared
                    .with_family(|f| f.identity().public().fingerprint()),
            ),
            family: Some(self.shared.with_family(|f| f.family_id().to_owned())),
        }
    }

    /// The mDNS announcement of this device (publish it with
    /// `pa_discovery::Advertiser`).
    pub fn announcement(&self, instance: impl Into<String>) -> Announcement {
        Announcement::peer(instance, self.local_addr.port(), &self.peer_txt())
    }

    /// A peer is visible at `addr` (from discovery or configured by hand).
    pub fn peer_up(&self, device_id: &str, class: DeviceClass, addr: SocketAddr) {
        self.shared.peer_up(device_id, class, addr);
    }

    /// A peer went away.
    pub fn peer_down(&self, device_id: &str) {
        self.shared.peer_down(device_id);
    }

    /// Where the user's server `device_id`, a member of the family, is
    /// (SYNC-023): the node keeps a link to it at the first address that
    /// answers, or else by a way of [`LanConfig::routes`]. No address:
    /// only the latter.
    pub fn set_server(&self, device_id: &str, addresses: Vec<ServerAddress>) {
        self.shared.lock().set_server(device_id, addresses);
    }

    /// `device_id` is no server of the family any more.
    pub fn forget_server(&self, device_id: &str) {
        self.shared.lock().forget_server(device_id);
    }

    /// This device is in another network now: the servers are looked for
    /// anew, at home first.
    pub fn network_changed(&self) {
        self.shared.network.fetch_add(1, Ordering::Relaxed);
    }

    /// Feeds `_alpha-sync._tcp` results of a `pa_discovery::Discovery`
    /// subscription into the election, on a thread that ends with the
    /// subscription or the node.
    pub fn watch_discovery(
        &self,
        events: std::sync::mpsc::Receiver<DiscoveryEvent>,
    ) -> std::thread::JoinHandle<()> {
        let weak = Arc::downgrade(&self.shared);
        std::thread::spawn(move || watch(&weak, &events))
    }

    /// Sends a locally recorded op ([`Replica::record`](crate::Replica::record)).
    pub fn publish(&self, op: &Op) -> Result<(), Error> {
        let frame = crate::proto::OpFrame::plain(op)?;
        self.shared.lock().on_op(frame, Source::App);
        Ok(())
    }

    /// Sends what this device is playing now (every second and on pause,
    /// seek, stop, background).
    pub fn playback(&self, update: PlaybackUpdate) -> Result<(), Error> {
        let raw = crate::proto::encode(&Message::PbUpdate(update.clone()))?;
        self.shared
            .lock()
            .on_playback(&raw, Message::PbUpdate(update), Source::App);
        Ok(())
    }

    /// Announces that this device started playing a title.
    pub fn takeover(&self, takeover: Takeover) -> Result<(), Error> {
        let raw = crate::proto::encode(&Message::PbTakeover(takeover.clone()))?;
        self.shared
            .lock()
            .on_playback(&raw, Message::PbTakeover(takeover), Source::App);
        Ok(())
    }

    /// Sends a frame of a remote input session (UI-027).
    pub fn input(&self, frame: InputFrame) -> Result<(), Error> {
        let raw = crate::proto::encode(&Message::Input(frame.clone()))?;
        self.shared.lock().on_input(&raw, frame, Source::App);
        Ok(())
    }

    /// Sends a music handoff frame (MUS-015).
    pub fn music(&self, frame: MusicFrame) -> Result<(), Error> {
        let raw = crate::proto::encode(&Message::Music(frame.clone()))?;
        self.shared.lock().on_music(&raw, frame, Source::App);
        Ok(())
    }

    /// Sends a watched Twitch stream frame (TWI-038).
    pub fn twitch_watch(&self, frame: TwitchWatchFrame) -> Result<(), Error> {
        let raw = crate::proto::encode(&Message::TwitchWatch(frame.clone()))?;
        self.shared.lock().on_twitch_watch(&raw, frame, Source::App);
        Ok(())
    }

    /// Sends a frame about the history of chat (TWI-053).
    pub fn chat(&self, frame: ChatFrame) -> Result<(), Error> {
        let raw = crate::proto::encode(&Message::Chat(frame.clone()))?;
        self.shared.lock().on_chat(&raw, frame, Source::App);
        Ok(())
    }

    /// Sends a frame of a remote (UI-050): a state or a command.
    pub fn remote(&self, frame: RemoteFrame) -> Result<(), Error> {
        let raw = crate::proto::encode(&Message::Remote(frame.clone()))?;
        self.shared.lock().on_remote(&raw, frame, Source::App);
        Ok(())
    }

    /// Tells the user's server `server` who is signed in here (SUB-044).
    /// Only this server gets it; nothing happens when it is not connected.
    pub fn tell_account(&self, server: &str, mark: AccountMark) {
        self.shared.lock().tell_account(server, mark);
    }

    /// Sends an upload frame (LIB-028): progress, a subscription or a
    /// cancel request. Ephemeral: relayed once, never stored.
    pub fn upload(&self, frame: UploadFrame) -> Result<(), Error> {
        let raw = crate::proto::encode(&Message::Upload(frame.clone()))?;
        self.shared.lock().on_upload(&raw, frame, Source::App);
        Ok(())
    }

    /// `up` frames this node received and sent so far (LIB-028).
    pub fn upload_traffic(&self) -> crate::upload::Traffic {
        self.shared.lock().upload_traffic
    }

    /// Pulls what the hub and the servers have and this device lacks, and
    /// waits for the answers at most `timeout` (SYNC-003: before a title starts). `true`
    /// when the hub answered in time or there is no hub to ask (this device
    /// is the hub or alone); received ops arrive as [`LanEvent::Op`] first.
    pub async fn refresh(&self, timeout: Duration) -> bool {
        let answers = self.shared.lock().request_pull();
        let all = async {
            let mut ok = true;
            for answer in answers {
                ok &= answer.await.is_ok();
            }
            ok
        };
        tokio::time::timeout(timeout, all).await.unwrap_or(false)
    }

    /// Reports [`LanEvent::Mark`] after all that was reported so far.
    pub fn mark(&self, mark: u64) {
        self.shared.lock().mark(mark);
    }

    /// The last `pb.update` of other devices per title, as long as relays
    /// replay it ([`LanConfig::playback_ttl`]); whether it is still current
    /// is up to [`handoff`](crate::handoff).
    pub fn playback_updates(&self) -> Vec<PlaybackUpdate> {
        self.shared.lock().playback_updates()
    }

    /// The connected hub; `None` if this device is the hub or alone.
    pub fn hub(&self) -> Option<String> {
        self.shared.lock().hub.clone()
    }

    /// Whether this device has a hub or a server to pull from.
    pub fn is_linked_up(&self) -> bool {
        self.shared.lock().is_linked_up()
    }

    /// Device ids of the live links (upstream and downstream).
    pub fn links(&self) -> Vec<String> {
        self.shared.lock().link_ids()
    }

    /// The library lost user data at `ms` while the node runs (LIB-030).
    pub fn set_restored(&self, ms: u64) {
        self.shared.lock().set_restored(ms);
    }

    /// When the library of a peer last lost user data (Unix ms), 0: never,
    /// or the peer was not linked yet.
    pub fn peer_restored(&self, device_id: &str) -> u64 {
        self.shared.lock().peer_restored(device_id)
    }

    /// The journal of this node as wire frames (`op` messages), oldest
    /// first: what it holds and relays. For diagnostics and tests (SYNC-010
    /// checks that no secret is in it).
    pub fn journal_frames(&self) -> Vec<String> {
        self.shared.lock().journal_frames()
    }

    /// Reads the family (to save it after [`LanEvent::FamilyChanged`]).
    pub fn with_family<R>(&self, f: impl FnOnce(&Family) -> R) -> R {
        self.shared.with_family(f)
    }
}

/// Aborts a task when dropped.
struct AbortOnDrop(JoinHandle<()>);

impl Drop for AbortOnDrop {
    fn drop(&mut self) {
        self.0.abort();
    }
}

async fn accept_loop(shared: Arc<Shared>, listener: TcpListener) {
    // Dropping the set (the node is gone) aborts every accepted link.
    let mut links = JoinSet::new();
    loop {
        while links.try_join_next().is_some() {}
        let Ok((tcp, _)) = listener.accept().await else {
            tokio::time::sleep(Duration::from_millis(100)).await;
            continue;
        };
        if links.len() >= MAX_LINKS {
            continue;
        }
        let shared = Arc::clone(&shared);
        links.spawn(async move {
            if let Err(e) = conn::accept(shared, tcp).await {
                tracing::debug!(error = %e, "lan sync: inbound link closed");
            }
        });
    }
}

/// Keeps one upstream link to the elected hub, and retries a dead hub that
/// would beat it in the background.
async fn supervise(weak: Weak<Shared>) {
    // The hub dialed, at which address, and the link task.
    let mut upstream: Option<(String, SocketAddr, AbortOnDrop)> = None;
    // A background retry of a dead hub: same shape. If its handshake
    // succeeds, the hub is revived and the retry becomes the upstream.
    let mut retry: Option<(String, SocketAddr, AbortOnDrop)> = None;
    loop {
        let Some(shared) = weak.upgrade() else { return };
        let tick = shared.config.tick;
        let now = Instant::now();
        if let Some((id, addr, task)) = &upstream
            && task.0.is_finished()
        {
            // Only that address is dead: the hub may have come back at
            // another one before this tick noticed the link was gone.
            shared
                .lock()
                .election
                .mark_dead(id, *addr, now, now + shared.config.dead_cooldown);
            upstream = None;
        }
        if let Some((id, addr, task)) = &retry
            && task.0.is_finished()
        {
            // Ignored if the retry got through first (the hub is alive).
            shared.lock().election.retry_failed(id, *addr, now);
            retry = None;
        }
        let want = shared.lock().election.hub(now);
        match want {
            Hub::Me => {
                upstream = None;
                shared.lock().set_hub(None);
            }
            Hub::Peer { device_id, addr } => {
                // A new hub, or the same one at a new address (restarted):
                // dropping the old task closes its link.
                if upstream
                    .as_ref()
                    .is_none_or(|(id, at, _)| *id != device_id || *at != addr)
                {
                    let task = match retry.take() {
                        Some((id, at, task)) if id == device_id && at == addr => task,
                        other => {
                            retry = other;
                            AbortOnDrop(tokio::spawn(conn::dial(
                                Arc::clone(&shared),
                                device_id.clone(),
                                addr,
                            )))
                        }
                    };
                    upstream = Some((device_id, addr, task));
                }
            }
        }
        // A retry is dropped once its peer moved or left, or is alive but
        // no longer the one to elect (a better hub appeared). A retry that
        // just got through is kept: the next tick adopts it. Tasks are
        // dropped outside the lock (their links unregister under it).
        let stale = retry.as_ref().is_some_and(|(id, addr, _)| {
            let state = shared.lock();
            let e = &state.election;
            let there = e.peers().get(id).is_some_and(|p| p.addr == *addr);
            let wanted = e.is_dead(id, now)
                || matches!(e.hub(now), Hub::Peer { device_id, .. } if device_id == *id);
            !(there && wanted)
        });
        if stale {
            retry = None;
        }
        if retry.is_none() {
            let due = shared.lock().election.retry_due(now);
            if let Some((id, addr)) = due {
                let task = tokio::spawn(conn::dial(Arc::clone(&shared), id.clone(), addr));
                retry = Some((id, addr, AbortOnDrop(task)));
            }
        }
        drop(shared);
        tokio::time::sleep(tick).await;
    }
}

/// Keeps a link to every server of the family (SYNC-023). A server that
/// does not answer is tried again after [`LanConfig::dead_retry`], then
/// twice as long each time, at most [`LanConfig::dead_cooldown`]; at once
/// when its address changes. [`LanConfig::routes`] are asked less often
/// ([`LanConfig::routes_retry`]).
async fn supervise_servers(weak: Weak<Shared>) {
    struct Kept {
        addresses: Vec<ServerAddress>,
        link: Option<JoinHandle<Served>>,
        failures: u32,
        retry_at: Instant,
        /// The last link went by a way of `routes`: they come first.
        away: bool,
        /// The running dial may ask for `routes`.
        asked: bool,
        no_routes: u32,
        routes_at: Instant,
    }
    impl Drop for Kept {
        fn drop(&mut self) {
            if let Some(link) = &self.link {
                link.abort();
            }
        }
    }
    let mut kept: std::collections::HashMap<String, Kept> = std::collections::HashMap::new();
    let mut network = 0;
    loop {
        let Some(shared) = weak.upgrade() else { return };
        let current = shared.network.load(Ordering::Relaxed);
        if current != network {
            network = current;
            // The old links lead through a network that is gone, or through
            // a relay although the server is next door now.
            kept.clear();
        }
        let (tick, now) = (shared.config.tick, Instant::now());
        let backoff = election::Backoff {
            first: shared.config.dead_retry,
            max: shared.config.dead_cooldown,
        };
        let routes_backoff = election::Backoff {
            first: shared.config.dead_retry,
            max: shared.config.routes_retry,
        };
        let (want, linked) = {
            let state = shared.lock();
            (state.servers().clone(), state.link_ids())
        };
        kept.retain(|id, _| want.contains_key(id));
        for (id, addresses) in want {
            let k = kept.entry(id.clone()).or_insert_with(|| Kept {
                addresses: Vec::new(),
                link: None,
                failures: 0,
                retry_at: now,
                away: false,
                asked: false,
                no_routes: 0,
                routes_at: now,
            });
            if let Some(link) = k.link.take_if(|l| l.is_finished()) {
                let served = link.await.unwrap_or(Served::No);
                k.away = served == Served::Away;
                if served == Served::No {
                    k.failures = k.failures.saturating_add(1);
                    if k.asked {
                        k.no_routes = k.no_routes.saturating_add(1);
                        k.routes_at = now + routes_backoff.delay(k.no_routes);
                    }
                } else {
                    k.failures = 1;
                    k.no_routes = 0;
                    k.routes_at = now;
                }
                k.retry_at = now + backoff.delay(k.failures);
            }
            if k.addresses != addresses {
                k.addresses.clone_from(&addresses);
                // A working link stays, whatever the new address is.
                if !linked.contains(&id) {
                    if let Some(link) = k.link.take() {
                        link.abort();
                    }
                    k.failures = 0;
                    k.retry_at = now;
                }
            }
            if k.link.is_none() && k.retry_at <= now {
                let routes = shared.config.routes.clone().filter(|_| k.routes_at <= now);
                k.asked = routes.is_some();
                if addresses.is_empty() && !k.asked {
                    continue;
                }
                let first = std::mem::take(&mut k.away);
                let dial = conn::dial_server(Arc::clone(&shared), id, addresses, routes, first);
                k.link = Some(tokio::spawn(dial));
            }
        }
        drop(shared);
        tokio::time::sleep(tick).await;
    }
}

fn watch(weak: &Weak<Shared>, events: &std::sync::mpsc::Receiver<DiscoveryEvent>) {
    use std::collections::HashMap;
    use std::sync::mpsc::RecvTimeoutError;
    // Lost events carry only the instance name.
    let mut ids: HashMap<String, String> = HashMap::new();
    loop {
        let event = match events.recv_timeout(Duration::from_millis(500)) {
            Ok(event) => event,
            Err(RecvTimeoutError::Timeout) => {
                if weak.strong_count() == 0 {
                    return;
                }
                continue;
            }
            Err(RecvTimeoutError::Disconnected) => return,
        };
        let Some(shared) = weak.upgrade() else { return };
        match event {
            DiscoveryEvent::Found(s) | DiscoveryEvent::Updated(s)
                if s.kind == ServiceKind::SyncPeer =>
            {
                let Ok(txt) = s.peer_txt() else { continue };
                let compatible = txt.protocol_version.abs_diff(u32::from(PROTOCOL_VERSION)) <= 1;
                if let (true, Some(ip)) = (compatible, s.primary_address()) {
                    ids.insert(s.instance.to_lowercase(), txt.id.clone());
                    shared.peer_up(&txt.id, txt.device_class, SocketAddr::new(ip, s.port));
                }
            }
            DiscoveryEvent::Lost {
                kind: ServiceKind::SyncPeer,
                instance,
            } => {
                if let Some(id) = ids.remove(&instance.to_lowercase()) {
                    shared.peer_down(&id);
                }
            }
            _ => {}
        }
    }
}
