// SPDX-License-Identifier: MPL-2.0
//! State of a LAN node shared by its links: the journal, the links, cursors
//! and the routing of ops and playback messages between them.

use std::collections::{HashMap, HashSet};
use std::net::SocketAddr;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::Instant;

use pa_discovery::DeviceClass;
use pa_model::MediaKey;
use pa_pairing::{Family, FamilyUpdate};
use tokio::sync::mpsc;

use super::conn::Proof;
use super::election::{Backoff, Election};
use super::server::ServerAddress;
use super::{LanConfig, LanEvent};
use crate::OpId;
use crate::chat::ChatFrame;
use crate::hlc::Hlc;
use crate::input::{InputAction, InputFrame};
use crate::music::MusicFrame;
use crate::nodelog::{Adoption, BasePacer, Inserted, NodeLog, Range};
use crate::proto::{
    AccountMark, Ack, Change, Cursor, DigestFrame, ErrorFrame, Hello, MAX_PULL_LIMIT, Message,
    OpFrame, PlaybackUpdate, ProtoRange, Pull, Role, VvFrame, code, encode, negotiate,
};
use crate::remote::RemoteFrame;
use crate::twitch_watch::TwitchWatchFrame;
use crate::upload::UploadFrame;

/// Frames to a link's writer; `None` closes the link.
pub(crate) type LinkTx = mpsc::UnboundedSender<Option<String>>;

/// Where a message came from.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Source {
    App,
    Link(u64),
}

/// Which way a link goes.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum Side {
    /// We dialed the hub `hub_id`.
    Up { hub_id: String },
    /// We dialed the user's server `hub_id` (SYNC-023), besides the hub.
    Server { hub_id: String },
    /// A device dialed us.
    Down,
}

impl Side {
    /// The hub at the other end; `None` when this device is the hub.
    pub(crate) fn hub_id(&self) -> Option<&str> {
        match self {
            Self::Up { hub_id } | Self::Server { hub_id } => Some(hub_id),
            Self::Down => None,
        }
    }
}

struct Link {
    device_id: String,
    side: Side,
    tx: LinkTx,
    /// Journal id of the hub (upstream links only).
    log: Option<String>,
    /// The other side accepted the link. A dialer checks the hub's `auth`
    /// before the hub checks its own, so an upstream link counts only once
    /// the hub has sent something other than an `error` (it always answers
    /// our `pull`); a downstream link is accepted by us.
    accepted: bool,
    /// Protocol version agreed on the link; 2 and up run anti-entropy.
    version: u16,
    /// The compacted part of the peer's logs, while it comes (SYNC-019).
    adoption: Adoption,
    /// When the peer got our base.
    base_sent: BasePacer,
}

pub(crate) struct Shared {
    pub(crate) config: LanConfig,
    pub(crate) device_id: String,
    pub(crate) tls_server: Arc<rustls::ServerConfig>,
    pub(crate) tls_client: Arc<rustls::ClientConfig>,
    state: Mutex<State>,
    /// Counts the networks this device has been in
    /// ([`LanNode::network_changed`](super::LanNode::network_changed)).
    pub(crate) network: std::sync::atomic::AtomicU64,
}

/// A `pb.update` as received.
struct Cached {
    at: Instant,
    raw: String,
    update: PlaybackUpdate,
}

pub(crate) struct State {
    pub(crate) family: Family,
    pub(crate) election: Election,
    pub(crate) hub: Option<String>,
    revoked: bool,
    playback_ttl: std::time::Duration,
    events: mpsc::UnboundedSender<LanEvent>,
    /// Every op this node has seen; also what it serves as a hub.
    journal: crate::proto::Journal,
    /// The node logs (SYNC-017). In memory like the journal, so this
    /// node's own origin is the journal id of this run, not the device id:
    /// a restarted node starts a new log instead of forking its old one.
    nodes: NodeLog,
    links: HashMap<u64, Link>,
    next_link: u64,
    /// Our cursor in each hub's journal, by hub device id.
    cursors: HashMap<String, Cursor>,
    /// Ops each hub journal (by log id) is known to hold.
    acked: HashMap<String, HashSet<OpId>>,
    /// Last `pb.update` per title (and its frame), replayed to new links.
    playback: HashMap<(String, MediaKey), Cached>,
    /// Waiting for the hub's answer to a `pull` (SYNC-003, before playing).
    pull_waiters: Vec<(u64, tokio::sync::oneshot::Sender<()>)>,
    /// Where the family's servers are (SYNC-023), by device id.
    servers: HashMap<String, Vec<ServerAddress>>,
    /// Servers that let this device in since [`State::take_served`].
    served: HashSet<String>,
    /// Servers another one answered for since [`State::take_moved`].
    moved: HashSet<String>,
    /// Newest stamp per message type and title: drops repeats and loops.
    seen: HashMap<(bool, String, MediaKey), Hlc>,
    /// Open input requests by session (UI-027), replayed to new links.
    inputs: HashMap<String, CachedInput>,
    /// `input` frames already routed: drops repeats and loops.
    seen_inputs: HashSet<(String, Hlc)>,
    /// `music` frames already routed (MUS-015): drops repeats and loops.
    seen_music: HashSet<(String, Hlc)>,
    seen_twitch: HashSet<Hlc>,
    /// The same for `chat` frames (TWI-053).
    seen_chat: HashSet<Hlc>,
    /// `remote` frames already routed (UI-050).
    seen_remote: HashSet<Hlc>,
    /// `up` frames already routed (LIB-028), by sender stamp.
    seen_uploads: HashSet<Hlc>,
    /// Traffic of `up` frames on this node (LIB-028 load measure).
    pub(crate) upload_traffic: crate::upload::Traffic,
    /// Offsets to the peers go here (SYNC-018).
    time: crate::skew::ClusterTime,
    /// When our library last lost user data (LIB-030), 0: never.
    restored: u64,
    /// The same of the peers, from their `hello`.
    peers_restored: HashMap<String, u64>,
}

/// An open `input` request as received.
struct CachedInput {
    raw: String,
    frame: InputFrame,
}

/// Most entries of [`State::seen_inputs`] before it starts over.
const MAX_SEEN_INPUTS: usize = 4096;

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

fn frame(msg: &Message) -> Option<String> {
    encode(msg).ok()
}

impl Shared {
    pub(crate) fn new(
        config: LanConfig,
        family: Family,
        events: mpsc::UnboundedSender<LanEvent>,
    ) -> std::io::Result<Self> {
        let device_id = family.identity().device_id().to_owned();
        let log = crate::nodelog::new_run_log();
        let nodes = NodeLog::new(log.clone()).map_err(super::tls::io_err)?;
        let journal = crate::proto::Journal::new(log).map_err(super::tls::io_err)?;
        let backoff = Backoff {
            first: config.dead_retry,
            max: config.dead_cooldown,
        };
        let state = State {
            election: Election::new(device_id.clone(), config.class).with_backoff(backoff),
            family,
            hub: None,
            revoked: false,
            playback_ttl: config.playback_ttl,
            events,
            journal,
            nodes,
            links: HashMap::new(),
            next_link: 1,
            cursors: HashMap::new(),
            acked: HashMap::new(),
            playback: HashMap::new(),
            pull_waiters: Vec::new(),
            servers: HashMap::new(),
            served: HashSet::new(),
            moved: HashSet::new(),
            seen: HashMap::new(),
            inputs: HashMap::new(),
            seen_inputs: HashSet::new(),
            seen_music: HashSet::new(),
            seen_twitch: HashSet::new(),
            seen_chat: HashSet::new(),
            seen_remote: HashSet::new(),
            seen_uploads: HashSet::new(),
            upload_traffic: crate::upload::Traffic::default(),
            time: config.time.clone(),
            restored: config.restored,
            peers_restored: HashMap::new(),
        };
        Ok(Self {
            tls_server: Arc::new(super::tls::server_config()?),
            tls_client: Arc::new(super::tls::client_config()?),
            config,
            device_id,
            state: Mutex::new(state),
            network: std::sync::atomic::AtomicU64::new(0),
        })
    }

    pub(crate) fn lock(&self) -> MutexGuard<'_, State> {
        lock(&self.state)
    }

    pub(crate) fn with_family<R>(&self, f: impl FnOnce(&Family) -> R) -> R {
        f(&self.lock().family)
    }

    pub(crate) fn peer_up(&self, device_id: &str, class: DeviceClass, addr: SocketAddr) {
        self.lock().election.upsert(device_id, class, addr);
    }

    pub(crate) fn peer_down(&self, device_id: &str) {
        self.lock().election.remove(device_id);
    }
}

impl State {
    fn emit(&self, event: LanEvent) {
        let _ = self.events.send(event);
    }

    pub(crate) fn set_hub(&mut self, hub: Option<String>) {
        if self.hub != hub {
            self.hub.clone_from(&hub);
            self.emit(LanEvent::HubChanged(hub));
        }
    }

    pub(crate) fn journal_frames(&self) -> Vec<String> {
        self.journal
            .iter()
            .filter_map(|f| serde_json::to_string(f).ok())
            .collect()
    }

    pub(crate) fn link_ids(&self) -> Vec<String> {
        let mut ids: Vec<String> = self
            .links
            .values()
            // A server may still refuse this device.
            .filter(|l| l.accepted || !matches!(l.side, Side::Server { .. }))
            .map(|l| l.device_id.clone())
            .collect();
        ids.sort();
        ids
    }

    /// Our `hello` on a link of `side`.
    pub(crate) fn hello(&self, side: &Side, nonce: String) -> Hello {
        let (role, cursor) = match side.hub_id() {
            Some(hub_id) => (Role::Device, self.cursors.get(hub_id).cloned()),
            None => (Role::Hub, None),
        };
        Hello {
            proto: ProtoRange::LOCAL,
            device_id: self.family.identity().device_id().to_owned(),
            role,
            cursor,
            head: Some(self.journal.head()),
            nonce: Some(nonce),
            vv: Some(self.nodes.vector().fit()),
            restored: (self.restored > 0).then_some(self.restored),
        }
    }

    /// Our library lost user data at `ms` (LIB-030). The links are made
    /// again: the peers learn it from our `hello`.
    pub(crate) fn set_restored(&mut self, ms: u64) {
        if self.restored == ms {
            return;
        }
        self.restored = ms;
        // A server keeps the ops but does not send them again on its own
        // (SYNC-023): the app gets back what came in this run, too.
        for f in self.journal.iter() {
            if let Ok(op) = f.open() {
                self.emit(LanEvent::Op(op));
            }
        }
        for link in self.links.values() {
            let _ = link.tx.send(None);
        }
    }

    /// When the library of `device_id` last lost user data, by its `hello`.
    pub(crate) fn peer_restored(&self, device_id: &str) -> u64 {
        self.peers_restored.get(device_id).copied().unwrap_or(0)
    }

    /// Checks a peer's `auth` against the roster.
    pub(crate) fn verify(&self, proof: &Proof<'_>, sig: &str) -> Result<(), pa_pairing::Error> {
        if self.revoked {
            return Err(pa_pairing::Error::Revoked(proof.peer.to_owned()));
        }
        Self::verify_in(&self.family, proof, sig)
    }

    fn verify_in(family: &Family, proof: &Proof<'_>, sig: &str) -> Result<(), pa_pairing::Error> {
        let me = family.identity().device_id();
        let Proof {
            peer,
            peer_nonce,
            own_nonce,
        } = proof;
        pa_pairing::auth::verify(family.roster(), peer, me, peer_nonce, own_nonce, sig).map(|_| ())
    }

    /// The `family` message for a peer that was removed and has proved that
    /// it is the one (BUG-641): it learns of it instead of looking for a
    /// family that is silent.
    pub(crate) fn removal_notice(&self, proof: &Proof<'_>, sig: &str) -> Option<Message> {
        if self.revoked {
            return None;
        }
        let Proof {
            peer,
            peer_nonce,
            own_nonce,
        } = proof;
        let me = self.family.identity().device_id();
        pa_pairing::auth::verify_removed(self.family.roster(), peer, me, peer_nonce, own_nonce, sig)
            .then(|| self.removed(peer))?
    }

    fn removed(&self, device_id: &str) -> Option<Message> {
        let body = self.family.removal_notice(device_id)?.to_json();
        Some(Message::Family(crate::proto::Family { body }))
    }

    /// SUB-043: checks an unknown peer again with the roster it brought
    /// (`body` of its `family` message). Every record in it is signed by a
    /// member, so a stranger cannot vouch for itself; it is taken over only
    /// when the peer proves to be one of those it names.
    pub(crate) fn verify_by_roster(&mut self, proof: &Proof<'_>, sig: &str, body: &str) -> bool {
        if self.revoked {
            return false;
        }
        let Ok(update) = FamilyUpdate::from_json(body) else {
            return false;
        };
        let mut family = self.family.duplicate();
        if family.apply_update(&update).is_err() || Self::verify_in(&family, proof, sig).is_err() {
            return false;
        }
        tracing::info!(peer = proof.peer, "lan sync: a new member of the family");
        self.family = family;
        self.spread_family(None);
        true
    }

    /// SUB-043: `new` answered at the address of the server `old` and is
    /// verified. `false` when it is no server of the family. The address is
    /// the one of `new` from now on.
    pub(crate) fn replace_server(&mut self, old: &str, new: &str) -> bool {
        let is_server = self
            .family
            .roster()
            .active()
            .any(|m| m.device_id == new && m.kind == pa_pairing::DeviceKind::Server);
        if is_server {
            tracing::info!(
                old,
                new,
                "sync: another server at the address of a known one"
            );
            self.moved.insert(old.to_owned());
            self.emit(LanEvent::ServerReplaced {
                old: old.to_owned(),
                new: new.to_owned(),
            });
        }
        is_server
    }

    /// Whether another server answered for `device_id` since the last call.
    pub(crate) fn take_moved(&mut self, device_id: &str) -> bool {
        self.moved.remove(device_id)
    }

    /// Adds a link that passed the handshake and sends what it needs first.
    pub(crate) fn register(&mut self, side: Side, peer: &Hello, tx: LinkTx) -> u64 {
        let id = self.next_link;
        self.next_link += 1;
        if let Some(ms) = peer.restored {
            self.peers_restored.insert(peer.device_id.clone(), ms);
        }
        let log = match &side {
            Side::Up { .. } | Side::Server { .. } => peer.head.as_ref().map(|h| h.log.clone()),
            Side::Down => None,
        };
        let mut link = Link {
            device_id: peer.device_id.clone(),
            side: side.clone(),
            tx,
            log,
            accepted: side == Side::Down,
            version: negotiate(ProtoRange::LOCAL, peer.proto).unwrap_or(1),
            adoption: Adoption::default(),
            base_sent: BasePacer::default(),
        };
        // Before everything else (SUB-043): a peer that does not know this
        // device yet waits for the roster. Whoever dials learns from the
        // hub, and the hub from them: this device may have admitted or
        // removed one the hub has not heard of (a server never meets them).
        if let Ok(update) = self.family.update_for(&peer.device_id) {
            Self::send(
                &link.tx,
                &Message::Family(crate::proto::Family {
                    body: update.to_json(),
                }),
            );
        }
        // SYNC-017: the log entries the peer lacks, by its vector.
        if link.version >= 2
            && let Some(vv) = &peer.vv
        {
            for msg in self.nodes.catch_up(vv, &mut link.base_sent) {
                Self::send(&link.tx, &msg);
            }
        }
        match &side {
            Side::Up { hub_id } | Side::Server { hub_id } => {
                // Push what this hub journal lacks, then pull what we lack.
                let acked = link.log.as_ref().and_then(|l| self.acked.get(l));
                for f in self.journal.iter() {
                    if acked.is_none_or(|a| !a.contains(&f.op_id)) {
                        let up = OpFrame {
                            seq: None,
                            ..f.clone()
                        };
                        Self::send(&link.tx, &Message::Op(up));
                    }
                }
                let cursor = self
                    .cursors
                    .get(hub_id)
                    .filter(|c| Some(&c.log) == link.log.as_ref())
                    .cloned();
                Self::send(
                    &link.tx,
                    &Message::Pull(Pull {
                        cursor,
                        limit: MAX_PULL_LIMIT,
                    }),
                );
                // BUG-430: what was said while the old link broke is lost with
                // it; a pause would stay unheard. The hub takes each once.
                self.tell_playback(&link.tx);
                // The hub becomes ours once it answers (`accept`).
                self.links.insert(id, link);
            }
            Side::Down => {
                // The device dialed us and passed `auth`: it is up. If it
                // was marked dead (say it restarted at the same address),
                // it is electable again.
                self.election.revive(&peer.device_id, Instant::now());
                self.tell_playback(&link.tx);
                // UI-027: a phone that connects (back from the background)
                // still gets the open request.
                let now = crate::hlc::system_ms();
                self.inputs.retain(|_, c| c.frame.is_current(now));
                for c in self.inputs.values() {
                    let _ = link.tx.send(Some(c.raw.clone()));
                }
                let head = self.journal.head();
                if peer.cursor.as_ref() != Some(&head) {
                    Self::send(&link.tx, &Message::Change(Change { head }));
                }
                self.links.insert(id, link);
            }
        }
        id
    }

    /// The live positions this node knows, for a link that just came up.
    fn tell_playback(&mut self, tx: &LinkTx) {
        let ttl = self.playback_ttl;
        self.playback.retain(|_, c| c.at.elapsed() < ttl);
        for c in self.playback.values() {
            let _ = tx.send(Some(c.raw.clone()));
        }
    }

    pub(crate) fn unregister(&mut self, id: u64) {
        let Some(link) = self.links.remove(&id) else {
            return;
        };
        // The answer will not come: waiters see a closed channel.
        self.pull_waiters.retain(|(from, _)| *from != id);
        if matches!(link.side, Side::Server { .. }) && link.accepted {
            self.emit(LanEvent::ServerLink(link.device_id.clone(), false));
        }
        if let Side::Up { hub_id } = link.side {
            // A replaced link may end after the new one is up: to the same
            // hub at a new address, or to a dead hub that answered a retry.
            // The hub is then whichever upstream link is left.
            if self.hub.as_ref() == Some(&hub_id) {
                let ups: Vec<&String> = self
                    .links
                    .values()
                    .filter_map(|l| match &l.side {
                        Side::Up { hub_id } if l.accepted => Some(hub_id),
                        _ => None,
                    })
                    .collect();
                if !ups.contains(&&hub_id) {
                    let left = ups.first().map(|h| (*h).clone());
                    self.set_hub(left);
                }
            }
        }
    }

    /// Asks the hub and the servers for what this device lacks (SYNC-003:
    /// before playing). A receiver fires when its hub has answered in full;
    /// none when there is nobody to ask (this device is the hub, or alone).
    pub(crate) fn request_pull(&mut self) -> Vec<tokio::sync::oneshot::Receiver<()>> {
        let mut answers = Vec::new();
        for (id, link) in &self.links {
            let Some(hub_id) = link.side.hub_id() else {
                continue;
            };
            let cursor = self
                .cursors
                .get(hub_id)
                .filter(|c| Some(&c.log) == link.log.as_ref())
                .cloned();
            let (done, rx) = tokio::sync::oneshot::channel();
            self.pull_waiters.push((*id, done));
            Self::send(
                &link.tx,
                &Message::Pull(Pull {
                    cursor,
                    limit: MAX_PULL_LIMIT,
                }),
            );
            answers.push(rx);
        }
        answers
    }

    pub(crate) fn mark(&self, mark: u64) {
        self.emit(LanEvent::Mark(mark));
    }

    /// Whether the family has a server: the only member that keeps ops.
    fn has_server(&self) -> bool {
        let me = self.family.identity().device_id();
        self.family
            .roster()
            .active()
            .any(|m| m.kind == pa_pairing::DeviceKind::Server && m.device_id != me)
    }

    pub(crate) fn is_linked_up(&self) -> bool {
        self.links.values().any(|l| l.side.hub_id().is_some())
    }

    /// Where the server `device_id` is; empty: not known.
    pub(crate) fn set_server(&mut self, device_id: &str, addresses: Vec<ServerAddress>) {
        self.servers.insert(device_id.to_owned(), addresses);
    }

    /// No link to the server `device_id` any more.
    pub(crate) fn forget_server(&mut self, device_id: &str) {
        self.servers.remove(device_id);
    }

    pub(crate) fn servers(&self) -> &HashMap<String, Vec<ServerAddress>> {
        &self.servers
    }

    /// Whether `device_id` let this device in since the last call.
    pub(crate) fn take_served(&mut self, device_id: &str) -> bool {
        self.served.remove(device_id)
    }

    /// The last `pb.update` of another device per title, newest replay
    /// window only.
    pub(crate) fn playback_updates(&self) -> Vec<PlaybackUpdate> {
        let me = self.family.identity().device_id();
        self.playback
            .values()
            .filter(|c| c.at.elapsed() < self.playback_ttl && c.update.hlc.device != me)
            .map(|c| c.update.clone())
            .collect()
    }

    fn send(tx: &LinkTx, msg: &Message) {
        if let Some(text) = frame(msg) {
            let _ = tx.send(Some(text));
        }
    }

    fn send_error(tx: &LinkTx, code: &str, op_id: Option<OpId>) {
        Self::send(
            tx,
            &Message::Error(ErrorFrame {
                code: code.to_owned(),
                message: None,
                op_id,
            }),
        );
    }

    /// Tells the user's server `server` who is signed in here (SUB-044), if
    /// it is connected and has let this device in.
    pub(crate) fn tell_account(&self, server: &str, mark: AccountMark) {
        let link = self
            .links
            .values()
            .find(|l| l.accepted && matches!(&l.side, Side::Server { hub_id } if hub_id == server));
        if let Some(link) = link {
            Self::send(&link.tx, &Message::AccountMark(mark));
        }
    }

    /// Stores an op and routes it to every other link. Returns its `seq`
    /// in our journal, or `None` when the frame was refused (a damaged log
    /// entry: not acked, asked for again).
    pub(crate) fn on_op(&mut self, frame: OpFrame, source: Source) -> Option<u64> {
        let mut frame = OpFrame { seq: None, ..frame };
        // SYNC-017: the place of the op in its origin's log.
        let mut entry_new = false;
        match self.nodes.insert_frame(&frame) {
            None | Some(Inserted::Duplicate) => {}
            Some(Inserted::New { .. }) => entry_new = true,
            Some(Inserted::Gap { missing }) => {
                entry_new = true;
                self.want(&missing);
            }
            Some(Inserted::Corrupt { want }) => {
                self.want(&want);
                return None;
            }
            // The op itself is fine; only its claimed place is not.
            Some(Inserted::Conflict { .. } | Inserted::Dropped) => frame.log = None,
        }
        if frame.log.is_none() && !self.journal.contains(&frame.op_id) {
            // An op of the app or of a protocol-1 peer: this node vouches
            // for it in its own log.
            frame.log = self.nodes.append_frame(&frame).frame().log;
            entry_new = true;
        }
        Some(self.route_op(frame, source, entry_new))
    }

    /// Journals an op whose place in the logs is settled, hands it to the
    /// app and to every other link if it is new.
    fn route_op(&mut self, frame: OpFrame, source: Source, entry_new: bool) -> u64 {
        let (seq, new) = self.journal.append(&frame);
        if !new && !entry_new {
            return seq;
        }
        if new
            && source != Source::App
            && let Ok(op) = frame.open()
        {
            self.emit(LanEvent::Op(op));
        }
        for (id, link) in &self.links {
            if Source::Link(*id) == source {
                continue;
            }
            let out = match link.side {
                Side::Down => OpFrame {
                    seq: Some(seq),
                    ..frame.clone()
                },
                Side::Up { .. } | Side::Server { .. } => frame.clone(),
            };
            Self::send(&link.tx, &Message::Op(out));
        }
        seq
    }

    /// Asks every link of protocol 2 for a range of a log (a hole or a
    /// damaged entry): any member may have it.
    fn want(&self, range: &Range) {
        for link in self.links.values().filter(|l| l.version >= 2) {
            Self::send(&link.tx, &Message::Want(range.clone()));
        }
    }

    /// Periodic anti-entropy on link `id` (SYNC-017): our vector (the peer
    /// sends what we lack), the holes still open and our state digest.
    pub(crate) fn anti_entropy(&self, id: u64) {
        let Some(link) = self.links.get(&id).filter(|l| l.version >= 2) else {
            return;
        };
        Self::send(
            &link.tx,
            &Message::Vv(VvFrame {
                vv: self.nodes.vector().fit(),
            }),
        );
        for gap in self.nodes.gaps() {
            Self::send(&link.tx, &Message::Want(gap));
        }
        Self::send(
            &link.tx,
            &Message::Digest(DigestFrame {
                digest: self.nodes.digest(),
                reply: false,
            }),
        );
    }

    /// A peer's digest: the ops of differing partitions go to the peer and
    /// to the app again (an op applied wrongly is applied once more), and
    /// a first digest gets ours back.
    fn on_digest(&mut self, tx: &LinkTx, frame: &DigestFrame) {
        let mine = self.nodes.digest();
        let diff = mine.diff(&frame.digest);
        if diff.is_empty() {
            return;
        }
        for e in self.nodes.entries_in(&diff) {
            if let Some(op) = e.open() {
                self.emit(LanEvent::Op(op));
            }
            Self::send(tx, &Message::Op(e.frame()));
        }
        if !frame.reply {
            Self::send(
                tx,
                &Message::Digest(DigestFrame {
                    digest: mine,
                    reply: true,
                }),
            );
        }
    }

    /// Routes `pb.update` / `pb.takeover` (as the original `raw` frame) to
    /// every other link, once per stamp.
    pub(crate) fn on_playback(&mut self, raw: &str, msg: Message, source: Source) {
        let (is_update, profile, key, hlc) = match &msg {
            Message::PbUpdate(u) => (true, &u.profile, &u.key, &u.hlc),
            Message::PbTakeover(t) => (false, &t.profile, &t.key, &t.hlc),
            _ => return,
        };
        let slot = (is_update, profile.clone(), key.clone());
        if self.seen.get(&slot).is_some_and(|seen| seen >= hlc) {
            return;
        }
        self.seen.insert(slot, hlc.clone());
        if let Message::PbUpdate(u) = &msg {
            self.playback.insert(
                (profile.clone(), key.clone()),
                Cached {
                    at: Instant::now(),
                    raw: raw.to_owned(),
                    update: u.clone(),
                },
            );
        }
        for (id, link) in &self.links {
            if Source::Link(*id) != source {
                let _ = link.tx.send(Some(raw.to_owned()));
            }
        }
        if source != Source::App {
            self.emit(match msg {
                Message::PbUpdate(u) => LanEvent::Playback(u),
                Message::PbTakeover(t) => LanEvent::Takeover(t),
                _ => unreachable!("matched above"),
            });
        }
    }

    /// Routes an `input` frame (as the original `raw` frame) to every other
    /// link, once per sender stamp, and keeps open requests for new links
    /// (UI-027). Never stored in the journal.
    pub(crate) fn on_input(&mut self, raw: &str, frame: InputFrame, source: Source) {
        if self.seen_inputs.len() >= MAX_SEEN_INPUTS {
            self.seen_inputs.clear();
        }
        if !self
            .seen_inputs
            .insert((frame.session.clone(), frame.hlc.clone()))
        {
            return;
        }
        match frame.action {
            InputAction::Request => {
                self.inputs.insert(
                    frame.session.clone(),
                    CachedInput {
                        raw: raw.to_owned(),
                        frame: frame.clone(),
                    },
                );
            }
            InputAction::Cancel | InputAction::Submit => {
                self.inputs.remove(&frame.session);
            }
            _ => {}
        }
        for (id, link) in &self.links {
            if Source::Link(*id) != source {
                let _ = link.tx.send(Some(raw.to_owned()));
            }
        }
        if source != Source::App && frame.hlc.device != self.family.identity().device_id() {
            self.emit(LanEvent::Input(frame));
        }
    }

    /// Routes a `music` frame (MUS-015) to every other link, once per
    /// sender stamp. Never stored and never replayed: a handoff is for a
    /// device that is online now.
    pub(crate) fn on_music(&mut self, raw: &str, frame: MusicFrame, source: Source) {
        if self.seen_music.len() >= MAX_SEEN_INPUTS {
            self.seen_music.clear();
        }
        if !self
            .seen_music
            .insert((frame.session.clone(), frame.hlc.clone()))
        {
            return;
        }
        for (id, link) in &self.links {
            if Source::Link(*id) != source {
                let _ = link.tx.send(Some(raw.to_owned()));
            }
        }
        if source != Source::App && frame.hlc.device != self.family.identity().device_id() {
            self.emit(LanEvent::Music(frame));
        }
    }

    /// Routes a `tw` frame (TWI-038) to every other link, once per sender
    /// stamp. Never stored and never replayed: the watching device resends
    /// its state while it plays.
    pub(crate) fn on_twitch_watch(&mut self, raw: &str, frame: TwitchWatchFrame, source: Source) {
        if self.seen_twitch.len() >= MAX_SEEN_INPUTS {
            self.seen_twitch.clear();
        }
        if !self.seen_twitch.insert(frame.hlc.clone()) {
            return;
        }
        for (id, link) in &self.links {
            if Source::Link(*id) != source {
                let _ = link.tx.send(Some(raw.to_owned()));
            }
        }
        if source != Source::App && frame.hlc.device != self.family.identity().device_id() {
            self.emit(LanEvent::TwitchWatch(frame));
        }
    }

    /// Routes a `chat` frame (TWI-053) to every other link, once per sender
    /// stamp. Never stored: what was missed is found by comparing.
    pub(crate) fn on_chat(&mut self, raw: &str, frame: ChatFrame, source: Source) {
        if self.seen_chat.len() >= MAX_SEEN_INPUTS {
            self.seen_chat.clear();
        }
        if !self.seen_chat.insert(frame.hlc.clone()) {
            return;
        }
        for (id, link) in &self.links {
            if Source::Link(*id) != source {
                let _ = link.tx.send(Some(raw.to_owned()));
            }
        }
        if source != Source::App && frame.hlc.device != self.family.identity().device_id() {
            self.emit(LanEvent::Chat(frame));
        }
    }

    /// Routes a `remote` frame (UI-050) to every other link, once per sender
    /// stamp. Never stored and never replayed: a button pressed while the
    /// device was away does nothing.
    pub(crate) fn on_remote(&mut self, raw: &str, frame: RemoteFrame, source: Source) {
        if self.seen_remote.len() >= MAX_SEEN_INPUTS {
            self.seen_remote.clear();
        }
        if !self.seen_remote.insert(frame.hlc.clone()) {
            return;
        }
        for (id, link) in &self.links {
            if Source::Link(*id) != source {
                let _ = link.tx.send(Some(raw.to_owned()));
            }
        }
        if source != Source::App && frame.hlc.device != self.family.identity().device_id() {
            self.emit(LanEvent::Remote(frame));
        }
    }

    /// Routes an `up` frame (LIB-028) to every other link, once per sender
    /// stamp. Never stored and never replayed: progress is only for who is
    /// online now; the durable steps are `upload.event` ops.
    pub(crate) fn on_upload(&mut self, raw: &str, frame: UploadFrame, source: Source) {
        if self.seen_uploads.len() >= MAX_SEEN_INPUTS {
            self.seen_uploads.clear();
        }
        if !self.seen_uploads.insert(frame.hlc.clone()) {
            return;
        }
        let len = raw.len() as u64;
        if source != Source::App {
            self.upload_traffic.recv_frames += 1;
            self.upload_traffic.recv_bytes += len;
        }
        for (id, link) in &self.links {
            if Source::Link(*id) != source {
                let _ = link.tx.send(Some(raw.to_owned()));
                self.upload_traffic.sent_frames += 1;
                self.upload_traffic.sent_bytes += len;
            }
        }
        if source != Source::App && frame.hlc.device != self.family.identity().device_id() {
            self.emit(LanEvent::Upload(frame));
        }
    }

    /// Asks the peer of link `id` for its clock (SYNC-018).
    pub(crate) fn measure(&self, id: u64) {
        if let Some(link) = self.links.get(&id) {
            let ask = crate::proto::TimeFrame::ask(self.time.physical_ms());
            Self::send(&link.tx, &Message::Time(ask));
        }
    }

    /// A `time` frame of link `id` that came at `at` (physical ms): answers
    /// an ask, adds the sample of an answer.
    fn on_time(&self, id: u64, t: crate::proto::TimeFrame, at: u64) {
        let Some(link) = self.links.get(&id) else {
            return;
        };
        if let Some(answer) = t.answer(at, self.time.physical_ms()) {
            Self::send(&link.tx, &Message::Time(answer));
        } else if let Some(sample) = t.sample(at) {
            self.time.sample(&link.device_id, sample, at);
        }
    }

    /// Handles one message of link `id`.
    pub(crate) fn on_message(&mut self, id: u64, raw: &str, msg: Message) {
        let at = self.time.physical_ms();
        let Some(link) = self.links.get_mut(&id) else {
            return;
        };
        // A hub that refuses us sends an `error` before it closes.
        if !link.accepted && !matches!(msg, Message::Error(_)) {
            link.accepted = true;
            if let Side::Server { hub_id } = &link.side {
                let id = hub_id.clone();
                self.served.insert(id.clone());
                self.emit(LanEvent::ServerLink(id, true));
            } else if let Side::Up { hub_id } = &link.side {
                // The hub accepted us: it is up (a background retry of a
                // dead hub got through) and it is our hub now.
                let hub = hub_id.clone();
                self.election.revive(&hub, Instant::now());
                self.set_hub(Some(hub));
            }
        }
        let Some(link) = self.links.get(&id) else {
            return;
        };
        let (tx, side, log) = (link.tx.clone(), link.side.clone(), link.log.clone());
        match msg {
            Message::Op(f) => {
                if let (Some(hub_id), Some(log), Some(seq)) = (side.hub_id(), &log, f.seq) {
                    self.acked.entry(log.clone()).or_default().insert(f.op_id);
                    let cursor = self.cursors.entry(hub_id.to_owned()).or_insert(Cursor {
                        log: log.clone(),
                        seq: 0,
                    });
                    if cursor.log == *log && cursor.seq + 1 == seq {
                        cursor.seq = seq;
                    }
                    // Our own op, brought to the server by another device.
                    if matches!(side, Side::Server { .. })
                        && f.open()
                            .is_ok_and(|op| op.hlc.device == self.family.identity().device_id())
                    {
                        self.emit(LanEvent::Acked(f.op_id));
                    }
                }
                let op_id = f.op_id;
                let kept = self
                    .links
                    .get_mut(&id)
                    .is_some_and(|l| l.adoption.takes(&f));
                let stored = if kept {
                    Some(self.route_op(OpFrame { seq: None, ..f }, Source::Link(id), false))
                } else {
                    self.on_op(f, Source::Link(id))
                };
                let Some(seq) = stored else {
                    return;
                };
                if side == Side::Down {
                    Self::send(
                        &tx,
                        &Message::Ack(Ack {
                            op_id,
                            seq: Some(seq),
                        }),
                    );
                }
            }
            Message::Ack(a) => {
                if let Some(log) = log {
                    self.acked.entry(log).or_default().insert(a.op_id);
                    // A LAN hub forgets on restart: with a server in the
                    // family the op waits in the outbox for the server.
                    if matches!(side, Side::Server { .. }) || !self.has_server() {
                        self.emit(LanEvent::Acked(a.op_id));
                    }
                }
            }
            Message::Change(c) => {
                if let Some(hub_id) = side.hub_id() {
                    let cursor = self.cursors.get(hub_id).filter(|k| k.log == c.head.log);
                    if cursor.is_none_or(|k| k.seq < c.head.seq) {
                        Self::send(
                            &tx,
                            &Message::Pull(Pull {
                                cursor: cursor.cloned(),
                                limit: MAX_PULL_LIMIT,
                            }),
                        );
                    }
                }
            }
            Message::Pull(p) => {
                let (frames, end) = self.journal.pull(&p);
                for f in frames {
                    Self::send(&tx, &Message::Op(f));
                }
                Self::send(&tx, &Message::PullEnd(end));
            }
            Message::PullEnd(end) => {
                if let Some(hub_id) = side.hub_id() {
                    let more = end.more;
                    let cursor = end.cursor;
                    self.cursors.insert(hub_id.to_owned(), cursor.clone());
                    if !more {
                        self.emit(LanEvent::Pulled);
                        for (_, done) in self.pull_waiters.extract_if(.., |(from, _)| *from == id) {
                            let _ = done.send(());
                        }
                    }
                    if more {
                        Self::send(
                            &tx,
                            &Message::Pull(Pull {
                                cursor: Some(cursor),
                                limit: MAX_PULL_LIMIT,
                            }),
                        );
                    }
                }
            }
            msg @ (Message::PbUpdate(_) | Message::PbTakeover(_)) => {
                self.on_playback(raw, msg, Source::Link(id));
            }
            Message::Family(f) => self.on_family(id, &f.body),
            Message::Vv(v) => {
                if let Some(link) = self.links.get_mut(&id) {
                    for msg in self.nodes.catch_up(&v.vv, &mut link.base_sent) {
                        Self::send(&tx, &msg);
                    }
                }
            }
            Message::Base(b) => {
                if let Some(link) = self.links.get_mut(&id)
                    && link.adoption.frame(&b)
                {
                    // Cleared registers need no word to the app: tombstones
                    // go only after every device has synced past them.
                    self.nodes.adopt(&std::mem::take(&mut link.adoption));
                }
            }
            Message::Want(r) => {
                for e in self.nodes.range(&r) {
                    Self::send(&tx, &Message::Op(e.frame()));
                }
            }
            Message::Digest(d) => self.on_digest(&tx, &d),
            Message::Time(t) => self.on_time(id, t, at),
            Message::Input(f) => self.on_input(raw, f, Source::Link(id)),
            Message::Music(f) => self.on_music(raw, f, Source::Link(id)),
            Message::TwitchWatch(f) => self.on_twitch_watch(raw, f, Source::Link(id)),
            Message::Chat(f) => self.on_chat(raw, f, Source::Link(id)),
            Message::Remote(f) => self.on_remote(raw, f, Source::Link(id)),
            Message::Upload(f) => self.on_upload(raw, f, Source::Link(id)),
            Message::Error(e) if e.code == code::UNAUTHORIZED => {
                let _ = tx.send(None);
            }
            _ => {}
        }
    }

    /// The family changed: tells the app and every link but `from`, and
    /// drops the links of revoked devices.
    fn spread_family(&self, from: Option<u64>) {
        self.emit(LanEvent::FamilyChanged);
        for (id, link) in &self.links {
            match self.family.update_for(&link.device_id) {
                Ok(update) if Some(*id) != from => Self::send(
                    &link.tx,
                    &Message::Family(crate::proto::Family {
                        body: update.to_json(),
                    }),
                ),
                Ok(_) => {}
                Err(_) => {
                    if let Some(notice) = self.removed(&link.device_id) {
                        Self::send(&link.tx, &notice);
                    }
                    Self::send_error(&link.tx, code::UNAUTHORIZED, None);
                    let _ = link.tx.send(None);
                }
            }
        }
    }

    fn on_family(&mut self, from: u64, body: &str) {
        let Ok(update) = FamilyUpdate::from_json(body) else {
            return;
        };
        match self.family.apply_update(&update) {
            Ok(report) if report.roster.changed() || report.key_rotated => {
                self.spread_family(Some(from));
            }
            Ok(_) => {}
            Err(pa_pairing::Error::Revoked(_)) => {
                self.revoked = true;
                self.emit(LanEvent::Revoked);
                for link in self.links.values() {
                    let _ = link.tx.send(None);
                }
            }
            Err(e) => tracing::debug!(error = %e, "lan sync: family update rejected"),
        }
    }
}

#[cfg(test)]
mod tests {
    use pa_pairing::{DeviceIdentity, DeviceKind};

    use super::*;
    use crate::proto::{ProtoRange, decode};
    use crate::{Op, OpBody};

    fn hello(device_id: &str) -> Hello {
        Hello {
            proto: ProtoRange::LOCAL,
            device_id: device_id.into(),
            role: Role::Device,
            cursor: None,
            head: None,
            nonce: None,
            vv: None,
            restored: None,
        }
    }

    fn op(n: u128, body: OpBody) -> Op {
        Op {
            op_id: OpId(uuid::Uuid::from_u128(n)),
            hlc: Hlc {
                wall_ms: 1_763_000_000_000,
                counter: 0,
                device: "phone".into(),
            },
            aliases: Vec::new(),
            body,
        }
    }

    /// The messages a link was sent.
    fn sent(rx: &mut mpsc::UnboundedReceiver<Option<String>>) -> Vec<Message> {
        let mut out = Vec::new();
        while let Ok(Some(frame)) = rx.try_recv() {
            out.push(decode(&frame).unwrap());
        }
        out
    }

    /// SYNC-023: the hub's journal is in memory. While the family's server
    /// is out of reach, an op the hub took stays in the outbox.
    #[test]
    fn with_a_server_only_its_ack_clears_the_outbox() {
        let identity = DeviceIdentity::generate("phone").unwrap();
        let server = DeviceIdentity::generate("server").unwrap();
        let mut family = Family::found(identity, "phone", DeviceKind::Phone, 1).unwrap();
        family
            .admit("server", "Server", DeviceKind::Server, server.public(), 2)
            .unwrap();
        let (events, mut app) = mpsc::unbounded_channel();
        let shared = Shared::new(LanConfig::new(DeviceClass::Mobile), family, events).unwrap();
        let mut state = shared.lock();
        let up = |id: &str, log: &str| Hello {
            head: Some(Cursor {
                log: log.into(),
                seq: 0,
            }),
            ..hello(id)
        };
        let (tx, _hub_rx) = mpsc::unbounded_channel();
        let hub = state.register(
            Side::Up {
                hub_id: "tv".into(),
            },
            &up("tv", "log-tv"),
            tx,
        );
        let (tx, _server_rx) = mpsc::unbounded_channel();
        let home = state.register(
            Side::Server {
                hub_id: "server".into(),
            },
            &up("server", "log-server"),
            tx,
        );
        let acks = |app: &mut mpsc::UnboundedReceiver<LanEvent>| {
            std::iter::from_fn(|| app.try_recv().ok())
                .filter(|e| matches!(e, LanEvent::Acked(_)))
                .count()
        };
        let id = OpId(uuid::Uuid::from_u128(7));
        let ack = Message::Ack(Ack {
            op_id: id,
            seq: Some(1),
        });
        state.on_message(hub, &encode(&ack).unwrap(), ack.clone());
        assert_eq!(acks(&mut app), 0, "the hub may forget it");
        state.on_message(home, &encode(&ack).unwrap(), ack.clone());
        assert_eq!(acks(&mut app), 1);
    }

    /// BUG-430: a position sent while the link to the server broke goes to it
    /// again over the next link, a pause above all: no beat follows it.
    #[test]
    fn a_new_link_to_the_server_hears_the_last_position() {
        let identity = DeviceIdentity::generate("tv").unwrap();
        let family = Family::found(identity, "tv", DeviceKind::Tv, 1).unwrap();
        let (events, _app) = mpsc::unbounded_channel();
        let shared = Shared::new(LanConfig::new(DeviceClass::Tv), family, events).unwrap();
        let mut state = shared.lock();
        let up = Hello {
            head: Some(Cursor {
                log: "log-server".into(),
                seq: 0,
            }),
            ..hello("server")
        };
        let side = || Side::Server {
            hub_id: "server".into(),
        };
        let (tx, broken) = mpsc::unbounded_channel();
        let old = state.register(side(), &up, tx);
        drop(broken);
        let pause = Message::PbUpdate(PlaybackUpdate {
            aliases: Vec::new(),
            profile: "default".into(),
            key: "tmdb:movie:603".parse().unwrap(),
            position_ms: 61_000,
            duration_ms: None,
            rate: 1.0,
            state: crate::proto::PlayState::Paused,
            hlc: Hlc {
                wall_ms: 1_763_000_000_000,
                counter: 0,
                device: "tv".into(),
            },
            ttl_ms: None,
        });
        let raw = encode(&pause).unwrap();
        state.on_playback(&raw, pause.clone(), Source::App);
        state.unregister(old);

        for side in [
            side(),
            Side::Up {
                hub_id: "server".into(),
            },
        ] {
            let (tx, mut rx) = mpsc::unbounded_channel();
            let id = state.register(side, &up, tx);
            let told = sent(&mut rx);
            assert_eq!(told.iter().filter(|m| **m == pause).count(), 1, "{told:?}");
            state.unregister(id);
        }
    }

    /// SYNC-013: a node of an older build does not know the new op kinds.
    /// It keeps such an op in its journal, passes it on to the other
    /// devices and acknowledges it, but never hands it to its app; the ops
    /// it knows keep flowing. An unknown kind here is exactly what an older
    /// build sees of `category.upsert`.
    #[test]
    fn an_op_of_an_unknown_kind_is_relayed_and_acked_but_not_applied() {
        let identity = DeviceIdentity::generate("pc").unwrap();
        let family = Family::found(identity, "pc", DeviceKind::Desktop, 1).unwrap();
        let (events, mut app) = mpsc::unbounded_channel();
        let shared = Shared::new(LanConfig::new(DeviceClass::Desktop), family, events).unwrap();
        let mut state = shared.lock();
        let (phone_tx, mut phone) = mpsc::unbounded_channel();
        let (tv_tx, mut tv) = mpsc::unbounded_channel();
        let from_phone = state.register(Side::Down, &hello("phone"), phone_tx);
        state.register(Side::Down, &hello("tv"), tv_tx);
        sent(&mut phone);
        sent(&mut tv);

        let label = op(
            1,
            OpBody::CategoryUpsert {
                profile: "default".into(),
                category: "c1".into(),
                name: "To watch".into(),
            },
        );
        let mut frame = OpFrame::plain(&label).unwrap();
        frame.payload.body = frame
            .payload
            .body
            .replace("\"op\":\"category.upsert\"", "\"op\":\"category.v9\"");
        assert!(frame.open().is_err(), "this build cannot read it");
        let raw = encode(&Message::Op(frame.clone())).unwrap();
        state.on_message(from_phone, &raw, decode(&raw).unwrap());

        let to_phone = sent(&mut phone);
        assert!(
            matches!(to_phone.as_slice(), [Message::Ack(a)] if a.op_id == label.op_id),
            "{to_phone:?}"
        );
        let to_tv = sent(&mut tv);
        assert!(
            matches!(to_tv.as_slice(), [Message::Op(f)] if f.payload == frame.payload),
            "relayed unchanged: {to_tv:?}"
        );
        assert_eq!(state.journal_frames().len(), 1);
        while let Ok(event) = app.try_recv() {
            assert!(!matches!(event, LanEvent::Op(_)), "not applied: {event:?}");
        }

        // A known op after it reaches the app as before.
        let watched = op(
            2,
            OpBody::Watched {
                profile: "default".into(),
                key: "tmdb:movie:603".parse().unwrap(),
            },
        );
        let raw = encode(&Message::Op(OpFrame::plain(&watched).unwrap())).unwrap();
        state.on_message(from_phone, &raw, decode(&raw).unwrap());
        let mut got = Vec::new();
        while let Ok(event) = app.try_recv() {
            if let LanEvent::Op(op) = event {
                got.push(op);
            }
        }
        assert_eq!(got, [watched]);
        assert_eq!(sent(&mut tv).len(), 1);
    }

    /// SYNC-017: a link of protocol 2 gets what its `hello.vv` lacks, as
    /// log entries; a link of protocol 1 keeps the cursor path; a damaged
    /// entry is not acked and is asked for again; an intact one reaches a
    /// protocol-1 device as a plain op.
    #[test]
    fn protocol_2_links_run_anti_entropy_and_protocol_1_links_keep_working() {
        use crate::nodelog::{NodeLog, VersionVector};
        use crate::proto::Payload;

        let identity = DeviceIdentity::generate("pc").unwrap();
        let family = Family::found(identity, "pc", DeviceKind::Desktop, 1).unwrap();
        let (events, _app) = mpsc::unbounded_channel();
        let shared = Shared::new(LanConfig::new(DeviceClass::Desktop), family, events).unwrap();
        let mut state = shared.lock();
        let watched = |n: u128, key: &str| {
            op(
                n,
                OpBody::Watched {
                    profile: "default".into(),
                    key: key.parse().unwrap(),
                },
            )
        };
        for n in 1..=2 {
            let o = watched(n, "tmdb:movie:603");
            state.on_op(OpFrame::plain(&o).unwrap(), Source::App);
        }
        assert_eq!(state.nodes.len(), 2, "the node vouches for its app's ops");

        let (phone_tx, mut phone) = mpsc::unbounded_channel();
        let mut v2 = hello("phone");
        v2.vv = Some(VersionVector::default());
        let from_phone = state.register(Side::Down, &v2, phone_tx);
        let logged = sent(&mut phone)
            .into_iter()
            .filter(|m| matches!(m, Message::Op(f) if f.log.is_some()))
            .count();
        assert_eq!(logged, 2);

        let (tv_tx, mut tv) = mpsc::unbounded_channel();
        let mut v1 = hello("tv");
        v1.proto = ProtoRange { min: 1, max: 1 };
        state.register(Side::Down, &v1, tv_tx);
        let to_tv = sent(&mut tv);
        assert!(
            to_tv.iter().any(|m| matches!(m, Message::Change(_))),
            "{to_tv:?}"
        );
        assert!(!to_tv.iter().any(|m| matches!(m, Message::Op(_))));

        // The phone's own log; entry 1 arrives damaged.
        let mut phone_log = NodeLog::new("phone-run").unwrap();
        let o = watched(3, "tmdb:movie:604");
        let entry = phone_log.append_local(o.op_id, Payload::plain(&o).unwrap());
        let mut bad = entry.frame();
        bad.payload.body = bad.payload.body.replace("604", "605");
        let raw = encode(&Message::Op(bad)).unwrap();
        state.on_message(from_phone, &raw, decode(&raw).unwrap());
        let to_phone = sent(&mut phone);
        assert!(!to_phone.iter().any(|m| matches!(m, Message::Ack(_))));
        assert!(
            to_phone
                .iter()
                .any(|m| matches!(m, Message::Want(r) if r.origin == "phone-run" && r.from == 1)),
            "{to_phone:?}"
        );
        assert!(sent(&mut tv).is_empty(), "nothing stored, nothing relayed");

        let raw = encode(&Message::Op(entry.frame())).unwrap();
        state.on_message(from_phone, &raw, decode(&raw).unwrap());
        assert!(
            sent(&mut phone)
                .iter()
                .any(|m| matches!(m, Message::Ack(a) if a.op_id == o.op_id))
        );
        let to_tv = sent(&mut tv);
        assert!(
            matches!(to_tv.as_slice(), [Message::Op(f)] if f.open().unwrap() == o),
            "{to_tv:?}"
        );
        assert_eq!(state.nodes.vector().get("phone-run"), 1);

        // Periodic anti-entropy on the protocol-2 link only.
        state.anti_entropy(from_phone);
        let msgs = sent(&mut phone);
        assert!(msgs.iter().any(|m| matches!(m, Message::Vv(_))));
        assert!(msgs.iter().any(|m| matches!(m, Message::Digest(_))));
    }

    /// SYNC-019: a hub that compacted its journal sends where its logs go
    /// on and the entries it kept. The app gets each once, the node holds
    /// all of it without holes and hands it on the same way.
    #[test]
    fn a_node_goes_on_from_the_base_of_a_compacted_hub() {
        use crate::nodelog::{BasePacer, NodeLog, VersionVector};
        use crate::proto::Payload;

        let watched = |n: u128, key: &str| {
            op(
                n,
                OpBody::Watched {
                    profile: "default".into(),
                    key: key.parse().unwrap(),
                },
            )
        };
        let mut hub = NodeLog::new("hub").unwrap();
        let ops = [
            watched(1, "tmdb:movie:1"),
            watched(2, "tmdb:movie:1"),
            watched(3, "tmdb:movie:2"),
        ];
        for o in &ops {
            hub.append_local(o.op_id, Payload::plain(o).unwrap());
        }
        let held = hub.vector();
        assert_eq!(hub.compact(&held, &held, 1, u64::MAX).folded, 3);

        let identity = DeviceIdentity::generate("pc").unwrap();
        let family = Family::found(identity, "pc", DeviceKind::Desktop, 1).unwrap();
        let (events, mut app) = mpsc::unbounded_channel();
        let shared = Shared::new(LanConfig::new(DeviceClass::Desktop), family, events).unwrap();
        let mut state = shared.lock();
        let (hub_tx, mut to_hub) = mpsc::unbounded_channel();
        let mut hello_hub = hello("hub");
        hello_hub.vv = Some(held.clone());
        let link = state.register(Side::Down, &hello_hub, hub_tx);
        for msg in hub.catch_up(&VersionVector::default(), &mut BasePacer::default()) {
            let raw = encode(&msg).unwrap();
            state.on_message(link, &raw, decode(&raw).unwrap());
        }
        let applied = std::iter::from_fn(|| app.try_recv().ok())
            .filter(|e| matches!(e, LanEvent::Op(_)))
            .count();
        assert_eq!(applied, 2);
        let answers = sent(&mut to_hub);
        assert!(!answers.iter().any(|m| matches!(m, Message::Want(_))));
        assert_eq!(state.nodes.vector().get("hub"), 3);
        assert!(state.nodes.gaps().is_empty());

        let (tv_tx, mut tv) = mpsc::unbounded_channel();
        let mut hello_tv = hello("tv");
        hello_tv.vv = Some(VersionVector::default());
        state.register(Side::Down, &hello_tv, tv_tx);
        let kinds: Vec<bool> = sent(&mut tv)
            .iter()
            .filter_map(|m| match m {
                Message::Base(b) => Some(b.done),
                _ => None,
            })
            .collect();
        assert_eq!(kinds, [false, true]);
    }
}
