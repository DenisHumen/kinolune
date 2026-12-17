// SPDX-License-Identifier: MPL-2.0
//! AniDB UDP API client (<https://wiki.anidb.net/UDP_API_Definition>):
//! `FILE` by ed2k + size with the user's account.
//!
//! **Rules we keep** (AniDB bans clients that break them):
//! - one packet every [`PACKET_INTERVAL`] (four seconds, AniDB's long-term
//!   limit) and a little more ([`PACKET_SLACK`]), whatever the caller does: [`AnidbUdp`] is a queue — calls
//!   from several threads wait for their turn under one lock;
//! - one session: `AUTH` once, reused until AniDB says it expired (`501`,
//!   `506`), then one new `AUTH`; [`AnidbUdp::logout`] ends it;
//! - `555 BANNED`: no packet at all until the ban pause is over
//!   ([`BAN_PAUSE`], doubled on each repeat up to a day); `6xx` (server
//!   busy, out of service): a shorter pause. The pause holds every caller
//!   ([`AnidbError::Paused`]) and can be persisted by the caller
//!   ([`AnidbUdp::paused_until`], [`AnidbUdp::restore_pause`]);
//! - `500 LOGIN FAILED`, `503`/`504` (client outdated or banned): the
//!   client stops for good until the account or the app changes;
//! - a lost reply is resent once after the interval; a second loss pauses
//!   the client ([`LOST_REPLY_PAUSE`]): AniDB drops packets silently when
//!   it thinks we flood it;
//! - every request carries a `tag`; replies with another tag (late answers
//!   to an earlier packet) are ignored.
//!
//! The password goes only into the `AUTH` packet; it is never logged
//! (logs name the command, never the packet).

use std::io;
use std::net::{ToSocketAddrs, UdpSocket};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use super::{AnidbAccount, ClientId};
use crate::clock::Clock;

/// AniDB's UDP API endpoint.
pub const DEFAULT_SERVER: &str = "api.anidb.net:9000";

/// Minimum time between two packets: AniDB's long-term limit of one
/// packet every four seconds.
pub const PACKET_INTERVAL: Duration = Duration::from_secs(4);

/// What the client waits on top of [`PACKET_INTERVAL`]. AniDB counts from
/// arrival to arrival: a packet that was late on its way stands closer to
/// the next one than they were sent, and that alone must not look like a
/// flood.
pub const PACKET_SLACK: Duration = Duration::from_millis(500);

/// How long to wait for a reply.
pub const REPLY_TIMEOUT: Duration = Duration::from_secs(20);

/// Pause after the first `555 BANNED`; doubled on each repeat.
pub const BAN_PAUSE: Duration = Duration::from_secs(60 * 60);

/// Longest ban pause.
pub const MAX_BAN_PAUSE: Duration = Duration::from_secs(24 * 60 * 60);

/// Pause after `602 SERVER BUSY` / `604 TIMEOUT`.
pub const BUSY_PAUSE: Duration = Duration::from_secs(5 * 60);

/// Pause after `600`/`601` (AniDB is down).
pub const OUTAGE_PAUSE: Duration = Duration::from_secs(30 * 60);

/// Pause after two replies in a row were lost.
pub const LOST_REPLY_PAUSE: Duration = Duration::from_secs(30 * 60);

/// `fmask` of our `FILE` requests: `aid`, `eid`, `gid` and the other
/// episodes of a multi-episode file (byte 1: bits 6, 5, 4, 2).
pub const FILE_FMASK: &str = "7400000000";

/// `amask` of our `FILE` requests: anime total episodes, year, type;
/// romaji, kanji and English name; episode number and English episode
/// name.
pub const FILE_AMASK: &str = "B0E0C000";

/// Failures of the UDP client.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum AnidbError {
    /// AniDB refused the user name or password (`500`). Nothing more is
    /// sent until the account changes.
    #[error("AniDB refused the login")]
    BadCredentials,
    /// AniDB refused the client (`503` outdated, `504` banned client).
    #[error("AniDB refused the client: {0}")]
    ClientRejected(String),
    /// AniDB banned us (`555`) or is busy or down; nothing is sent before
    /// `until_unix`.
    #[error("AniDB paused until {until_unix}: {reason}")]
    Paused {
        /// End of the pause, Unix seconds.
        until_unix: u64,
        /// AniDB's words, or ours for lost replies.
        reason: String,
        /// `true` for a `555 BANNED`.
        banned: bool,
    },
    /// No reply, twice.
    #[error("AniDB did not answer")]
    Timeout,
    /// Socket failure.
    #[error("UDP: {0}")]
    Io(String),
    /// A reply we cannot use (unknown code, malformed data).
    #[error("AniDB protocol: {0}")]
    Protocol(String),
}

/// Sends and receives datagrams to the AniDB server.
pub trait UdpTransport: Send {
    /// Sends one datagram.
    fn send(&mut self, packet: &[u8]) -> io::Result<()>;
    /// The next datagram, or `None` when `timeout` passed without one.
    fn recv(&mut self, timeout: Duration) -> io::Result<Option<Vec<u8>>>;
}

/// The live transport: a UDP socket connected to the server.
///
/// AniDB asks clients to keep their local port across sessions (NAT
/// mappings); pass a fixed `local_port` when the app has one, `0` lets the
/// OS choose.
#[derive(Debug)]
pub struct StdUdpTransport {
    socket: UdpSocket,
}

impl StdUdpTransport {
    /// Binds `local_port` (`0`: any) and connects to `server`
    /// (`host:port`).
    pub fn connect(server: &str, local_port: u16) -> io::Result<Self> {
        let addr = server
            .to_socket_addrs()?
            .next()
            .ok_or_else(|| io::Error::new(io::ErrorKind::NotFound, "no address"))?;
        let bind = if addr.is_ipv4() {
            format!("0.0.0.0:{local_port}")
        } else {
            format!("[::]:{local_port}")
        };
        let socket = UdpSocket::bind(bind)?;
        socket.connect(addr)?;
        Ok(Self { socket })
    }
}

impl UdpTransport for StdUdpTransport {
    fn send(&mut self, packet: &[u8]) -> io::Result<()> {
        self.socket.send(packet).map(|_| ())
    }

    fn recv(&mut self, timeout: Duration) -> io::Result<Option<Vec<u8>>> {
        self.socket
            .set_read_timeout(Some(timeout.max(Duration::from_millis(1))))?;
        let mut buf = vec![0u8; 2048];
        match self.socket.recv(&mut buf) {
            Ok(n) => {
                buf.truncate(n);
                Ok(Some(buf))
            }
            Err(e)
                if matches!(
                    e.kind(),
                    io::ErrorKind::WouldBlock | io::ErrorKind::TimedOut
                ) =>
            {
                Ok(None)
            }
            Err(e) => Err(e),
        }
    }
}

/// Settings of the UDP client.
#[derive(Debug, Clone)]
pub struct UdpConfig {
    /// Registered client name and version.
    pub client: ClientId,
    /// Minimum time between packets; never below [`PACKET_INTERVAL`] in
    /// live builds.
    pub packet_interval: Duration,
    /// How long to wait for a reply.
    pub reply_timeout: Duration,
}

impl Default for UdpConfig {
    fn default() -> Self {
        Self {
            client: ClientId::default(),
            packet_interval: PACKET_INTERVAL + PACKET_SLACK,
            reply_timeout: REPLY_TIMEOUT,
        }
    }
}

/// Type of an AniDB episode number.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum EpisodeType {
    /// `05`.
    Regular,
    /// `S1`: special.
    Special,
    /// `C1`: opening or ending (credits).
    Credit,
    /// `T1`: trailer.
    Trailer,
    /// `P1`: parody.
    Parody,
    /// `O1`: other.
    Other,
}

/// An AniDB episode number (`epno`): `05`, `S1`, `C2`…
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct EpisodeNumber {
    /// Type of the episode.
    pub kind: EpisodeType,
    /// Number within the type.
    pub number: u32,
}

impl EpisodeNumber {
    /// Parses AniDB's `epno`.
    pub fn parse(s: &str) -> Option<Self> {
        let s = s.trim();
        let (kind, digits) = match s.chars().next()? {
            'S' | 's' => (EpisodeType::Special, &s[1..]),
            'C' | 'c' => (EpisodeType::Credit, &s[1..]),
            'T' | 't' => (EpisodeType::Trailer, &s[1..]),
            'P' | 'p' => (EpisodeType::Parody, &s[1..]),
            'O' | 'o' => (EpisodeType::Other, &s[1..]),
            _ => (EpisodeType::Regular, s),
        };
        Some(Self {
            kind,
            number: digits.parse().ok()?,
        })
    }
}

/// What AniDB knows about a file (`220 FILE` with [`FILE_FMASK`] and
/// [`FILE_AMASK`]).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct AnidbFile {
    /// AniDB file id.
    pub fid: u32,
    /// Anime id.
    pub aid: u32,
    /// Episode id.
    pub eid: u32,
    /// Release group id; 0 if unknown.
    pub gid: u32,
    /// Further episodes of a multi-episode file (eids).
    pub other_eids: Vec<u32>,
    /// Episodes of the anime; 0 if unknown.
    pub anime_episodes: u32,
    /// `2023` or `2023-2024`.
    pub year: String,
    /// `TV Series`, `OVA`, `Movie`…
    pub anime_type: String,
    /// Romaji name of the anime.
    pub romaji_name: String,
    /// Kanji name of the anime.
    pub kanji_name: String,
    /// English name of the anime.
    pub english_name: String,
    /// Episode number (`05`, `S1`).
    pub epno: String,
    /// English episode name.
    pub episode_name: String,
}

impl AnidbFile {
    /// The parsed episode number.
    pub fn episode(&self) -> Option<EpisodeNumber> {
        EpisodeNumber::parse(&self.epno)
    }

    /// First year of the anime.
    pub fn first_year(&self) -> Option<u32> {
        self.year.get(..4)?.parse().ok()
    }

    /// The best display name: English, else romaji, else kanji.
    pub fn title(&self) -> &str {
        [&self.english_name, &self.romaji_name, &self.kanji_name]
            .into_iter()
            .find(|s| !s.trim().is_empty())
            .map_or("", |s| s.as_str())
    }

    fn parse(fields: &[&str]) -> Result<Self, AnidbError> {
        if fields.len() < 13 {
            return Err(AnidbError::Protocol(format!(
                "FILE: {} fields, expected 13",
                fields.len()
            )));
        }
        let num = |i: usize| -> Result<u32, AnidbError> {
            let f = fields[i].trim();
            if f.is_empty() {
                return Ok(0);
            }
            f.parse()
                .map_err(|_| AnidbError::Protocol(format!("FILE: field {i} is not a number")))
        };
        let text = |i: usize| unescape(fields[i]);
        Ok(Self {
            fid: num(0)?,
            aid: num(1)?,
            eid: num(2)?,
            gid: num(3)?,
            other_eids: fields[4]
                .split('\'')
                .filter_map(|p| p.split(',').next()?.trim().parse().ok())
                .collect(),
            anime_episodes: num(5)?,
            year: text(6),
            anime_type: text(7),
            romaji_name: text(8),
            kanji_name: text(9),
            english_name: text(10),
            epno: text(11),
            episode_name: text(12),
        })
    }
}

/// Escapes a request value: `&` → `&amp;`, newline → `<br />`.
fn escape(value: &str) -> String {
    value.replace('&', "&amp;").replace('\n', "<br />")
}

/// Undoes AniDB's escaping in a reply field: `` ` `` stands for `'`,
/// `<br />` for a newline.
fn unescape(field: &str) -> String {
    field.replace('`', "'").replace("<br />", "\n")
}

/// One parsed reply.
#[derive(Debug, Clone, PartialEq, Eq)]
struct Reply {
    code: u16,
    /// The rest of the first line after the code.
    head: String,
    /// Following lines.
    data: Vec<String>,
}

fn parse_reply(raw: &[u8], tag: &str) -> Option<Result<Reply, AnidbError>> {
    let text = String::from_utf8_lossy(raw);
    let mut lines = text.split('\n').map(|l| l.trim_end_matches('\r'));
    let first = lines.next()?;
    let rest = first.strip_prefix(tag)?.strip_prefix(' ')?;
    let (code, head) = rest.split_once(' ').unwrap_or((rest, ""));
    let Ok(code) = code.parse() else {
        return Some(Err(AnidbError::Protocol("reply without a code".into())));
    };
    Some(Ok(Reply {
        code,
        head: head.to_owned(),
        data: lines.filter(|l| !l.is_empty()).map(str::to_owned).collect(),
    }))
}

struct State {
    transport: Box<dyn UdpTransport>,
    session: Option<String>,
    last_sent: Option<Duration>,
    paused_until: u64,
    pause_reason: String,
    pause_banned: bool,
    bans: u32,
    stopped: Option<AnidbError>,
    tag: u64,
}

/// The AniDB UDP client: one per account and device, shared by all its
/// callers (`Send + Sync`).
pub struct AnidbUdp {
    account: AnidbAccount,
    config: UdpConfig,
    clock: Arc<dyn Clock>,
    state: Mutex<State>,
}

impl std::fmt::Debug for AnidbUdp {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("AnidbUdp")
            .field("account", &self.account)
            .field("config", &self.config)
            .finish_non_exhaustive()
    }
}

/// A lookup of files by ed2k + size; implemented by [`AnidbUdp`] and by
/// test doubles of callers (catalog, server).
pub trait AnidbFileLookup: Send + Sync {
    /// The file AniDB knows under `ed2k` (32 lowercase hex digits) and
    /// `size`; `Ok(None)` if AniDB has no such file.
    fn file_by_hash(&self, size: u64, ed2k: &str) -> Result<Option<AnidbFile>, AnidbError>;

    /// End of a pause in Unix seconds, if one is running: no lookup is
    /// sent before it.
    fn paused_until(&self) -> Option<u64> {
        None
    }

    /// A pause persisted by the caller (it outlives a restart): nothing is
    /// sent before `until_unix`.
    fn hold_until(&self, until_unix: u64) {
        let _ = until_unix;
    }
}

impl AnidbUdp {
    /// A client for `account` over `transport`.
    pub fn new(
        account: AnidbAccount,
        config: UdpConfig,
        transport: Box<dyn UdpTransport>,
        clock: Arc<dyn Clock>,
    ) -> Self {
        Self {
            account,
            config,
            clock,
            state: Mutex::new(State {
                transport,
                session: None,
                last_sent: None,
                paused_until: 0,
                pause_reason: String::new(),
                pause_banned: false,
                bans: 0,
                stopped: None,
                tag: 0,
            }),
        }
    }

    /// The live client: [`StdUdpTransport`] to [`DEFAULT_SERVER`].
    pub fn connect(
        account: AnidbAccount,
        local_port: u16,
        clock: Arc<dyn Clock>,
    ) -> Result<Self, AnidbError> {
        let transport = StdUdpTransport::connect(DEFAULT_SERVER, local_port)
            .map_err(|e| AnidbError::Io(e.to_string()))?;
        Ok(Self::new(
            account,
            UdpConfig::default(),
            Box::new(transport),
            clock,
        ))
    }

    /// The account this client logs in with.
    pub fn account(&self) -> &AnidbAccount {
        &self.account
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// A pause the caller persisted (after a restart AniDB's ban still
    /// runs): no packet goes out before `until_unix`.
    pub fn restore_pause(&self, until_unix: u64, banned: bool) {
        let mut s = self.lock();
        if until_unix > s.paused_until {
            s.paused_until = until_unix;
            s.pause_banned = banned;
            s.pause_reason = if banned { "banned" } else { "paused" }.to_owned();
        }
    }

    /// `FILE` by `ed2k` + `size`.
    pub fn file(&self, size: u64, ed2k: &str) -> Result<Option<AnidbFile>, AnidbError> {
        let ed2k = ed2k.trim().to_ascii_lowercase();
        if ed2k.len() != 32 || !ed2k.bytes().all(|b| b.is_ascii_hexdigit()) {
            return Err(AnidbError::Protocol("ed2k must be 32 hex digits".into()));
        }
        let params = format!("size={size}&ed2k={ed2k}&fmask={FILE_FMASK}&amask={FILE_AMASK}");
        let mut s = self.lock();
        let reply = self.with_session(&mut s, "FILE", &params)?;
        match reply.code {
            220 => {
                let line = reply
                    .data
                    .first()
                    .ok_or_else(|| AnidbError::Protocol("220 FILE without data".into()))?;
                let fields: Vec<&str> = line.split('|').collect();
                AnidbFile::parse(&fields).map(Some)
            }
            // 322 MULTIPLE FILES FOUND cannot happen for ed2k + size; treat
            // as unknown rather than guess.
            320 | 322 => Ok(None),
            c => Err(AnidbError::Protocol(format!("FILE: unexpected {c}"))),
        }
    }

    /// Ends the session (`LOGOUT`), if one is open. Waits its turn in the
    /// queue like any packet.
    pub fn logout(&self) {
        let mut s = self.lock();
        let Some(session) = s.session.take() else {
            return;
        };
        if self.check_pause(&s).is_err() {
            return;
        }
        let _ = self.exchange(&mut s, "LOGOUT", &format!("s={session}"));
    }

    fn check_pause(&self, s: &State) -> Result<(), AnidbError> {
        if let Some(e) = &s.stopped {
            return Err(e.clone());
        }
        if self.clock.unix_secs() < s.paused_until {
            return Err(AnidbError::Paused {
                until_unix: s.paused_until,
                reason: s.pause_reason.clone(),
                banned: s.pause_banned,
            });
        }
        Ok(())
    }

    fn pause(&self, s: &mut State, by: Duration, reason: String, banned: bool) -> AnidbError {
        s.paused_until = self.clock.unix_secs() + by.as_secs();
        s.pause_reason = reason.clone();
        s.pause_banned = banned;
        s.session = None;
        tracing::warn!(target: "pa_metadata::anidb", banned, secs = by.as_secs(), "AniDB UDP paused: {reason}");
        AnidbError::Paused {
            until_unix: s.paused_until,
            reason,
            banned,
        }
    }

    /// Sends `command` with the session, logging in first or again when
    /// the session is missing or expired.
    fn with_session(
        &self,
        s: &mut State,
        command: &str,
        params: &str,
    ) -> Result<Reply, AnidbError> {
        for attempt in 0..2 {
            let session = match s.session.clone() {
                Some(k) => k,
                None => self.auth(s)?,
            };
            let reply = self.exchange(s, command, &format!("{params}&s={session}"))?;
            match reply.code {
                // LOGIN FIRST, INVALID SESSION: the session expired.
                501 | 506 if attempt == 0 => s.session = None,
                _ => return self.common(s, reply),
            }
        }
        Err(AnidbError::Protocol("session refused twice".into()))
    }

    fn auth(&self, s: &mut State) -> Result<String, AnidbError> {
        let c = &self.config.client;
        let params = format!(
            "user={}&pass={}&protover=3&client={}&clientver={}&enc=UTF8",
            escape(&self.account.username),
            escape(self.account.password()),
            escape(&c.name),
            c.version
        );
        let reply = self.exchange(s, "AUTH", &params)?;
        match reply.code {
            200 | 201 => {
                let session = reply
                    .head
                    .split(' ')
                    .next()
                    .filter(|k| !k.is_empty() && k.bytes().all(|b| b.is_ascii_alphanumeric()))
                    .ok_or_else(|| AnidbError::Protocol("LOGIN ACCEPTED without session".into()))?
                    .to_owned();
                if reply.code == 201 {
                    tracing::info!(target: "pa_metadata::anidb", "AniDB: a newer client version is registered");
                }
                s.session = Some(session.clone());
                Ok(session)
            }
            500 => {
                s.stopped = Some(AnidbError::BadCredentials);
                Err(AnidbError::BadCredentials)
            }
            503 | 504 => {
                let e = AnidbError::ClientRejected(format!("{} {}", reply.code, reply.head));
                s.stopped = Some(e.clone());
                Err(e)
            }
            _ => self
                .common(s, reply)
                .and(Err(AnidbError::Protocol("AUTH: unexpected reply".into()))),
        }
    }

    /// Codes every command may get.
    fn common(&self, s: &mut State, reply: Reply) -> Result<Reply, AnidbError> {
        match reply.code {
            555 => {
                let reason = reply
                    .data
                    .first()
                    .cloned()
                    .unwrap_or_else(|| reply.head.clone());
                let factor = 1u32 << s.bans.min(5);
                s.bans = s.bans.saturating_add(1);
                let by = (BAN_PAUSE * factor).min(MAX_BAN_PAUSE);
                Err(self.pause(s, by, format!("BANNED {reason}"), true))
            }
            602 | 604 => Err(self.pause(s, BUSY_PAUSE, reply.head, false)),
            600 | 601 => Err(self.pause(s, OUTAGE_PAUSE, reply.head, false)),
            504 => {
                let e = AnidbError::ClientRejected(format!("504 {}", reply.head));
                s.stopped = Some(e.clone());
                Err(e)
            }
            _ => Ok(reply),
        }
    }

    /// Sends one packet in its turn and waits for the reply with the same
    /// tag; one resend on a lost reply.
    fn exchange(&self, s: &mut State, command: &str, params: &str) -> Result<Reply, AnidbError> {
        for attempt in 0..2 {
            self.check_pause(s)?;
            // Our turn in the queue.
            let now = self.clock.monotonic();
            if let Some(last) = s.last_sent {
                let next = last + self.config.packet_interval;
                if next > now {
                    self.clock.sleep(next - now);
                }
            }
            s.tag += 1;
            let tag = format!("t{}", s.tag);
            let packet = format!("{command} {params}&tag={tag}");
            s.last_sent = Some(self.clock.monotonic());
            tracing::debug!(target: "pa_metadata::anidb", command, attempt, "AniDB UDP send");
            s.transport
                .send(packet.as_bytes())
                .map_err(|e| AnidbError::Io(e.to_string()))?;
            loop {
                match s.transport.recv(self.config.reply_timeout) {
                    Ok(Some(raw)) => match parse_reply(&raw, &tag) {
                        Some(r) => return r,
                        // A late reply to an earlier packet.
                        None => continue,
                    },
                    Ok(None) => break,
                    Err(e) => return Err(AnidbError::Io(e.to_string())),
                }
            }
        }
        // AniDB drops packets of clients it thinks flood it: back off.
        let _ = self.pause(s, LOST_REPLY_PAUSE, "two replies lost".to_owned(), false);
        Err(AnidbError::Timeout)
    }
}

impl AnidbFileLookup for AnidbUdp {
    fn file_by_hash(&self, size: u64, ed2k: &str) -> Result<Option<AnidbFile>, AnidbError> {
        self.file(size, ed2k)
    }

    fn paused_until(&self) -> Option<u64> {
        let s = self.lock();
        (s.paused_until > self.clock.unix_secs()).then_some(s.paused_until)
    }

    fn hold_until(&self, until_unix: u64) {
        self.restore_pause(until_unix, false);
    }
}

impl Drop for AnidbUdp {
    fn drop(&mut self) {
        // AniDB asks clients to log out instead of letting sessions expire.
        // No wait in the queue here: only if our turn has already come.
        let s = self.state.get_mut().unwrap_or_else(|e| e.into_inner());
        let Some(session) = s.session.take() else {
            return;
        };
        let due = s
            .last_sent
            .is_none_or(|last| self.clock.monotonic() >= last + self.config.packet_interval);
        if due && self.clock.unix_secs() >= s.paused_until {
            let _ = s.transport.send(format!("LOGOUT s={session}").as_bytes());
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn episode_numbers() {
        assert_eq!(
            EpisodeNumber::parse("05"),
            Some(EpisodeNumber {
                kind: EpisodeType::Regular,
                number: 5
            })
        );
        assert_eq!(
            EpisodeNumber::parse("S2").map(|e| e.kind),
            Some(EpisodeType::Special)
        );
        assert_eq!(EpisodeNumber::parse("C"), None);
    }

    #[test]
    fn escaping() {
        assert_eq!(escape("a&b\nc"), "a&amp;b<br />c");
        assert_eq!(unescape("Kino`s Journey<br />x"), "Kino's Journey\nx");
    }

    #[test]
    fn replies_match_their_tag() {
        let r = parse_reply(b"t3 220 FILE\n1|2|3", "t3").unwrap().unwrap();
        assert_eq!(r.code, 220);
        assert_eq!(r.data, vec!["1|2|3".to_owned()]);
        assert!(parse_reply(b"t2 220 FILE\n1", "t3").is_none());
        assert!(parse_reply(b"t30 220 FILE\n1", "t3").is_none());
    }

    #[test]
    fn file_fields() {
        let f = AnidbFile::parse(&[
            "312498",
            "17617",
            "271400",
            "9090",
            "271401,100'271402,100",
            "28",
            "2023-2024",
            "TV Series",
            "Sousou no Frieren",
            "葬送のフリーレン",
            "Frieren",
            "05",
            "Phantoms of the Dead",
        ])
        .unwrap();
        assert_eq!(f.aid, 17617);
        assert_eq!(f.other_eids, vec![271401, 271402]);
        assert_eq!(f.first_year(), Some(2023));
        assert_eq!(f.title(), "Frieren");
        assert_eq!(f.episode().unwrap().number, 5);
    }
}
