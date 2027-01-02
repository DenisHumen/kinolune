// SPDX-License-Identifier: MPL-2.0
//! Remote access to the own Kinolune server (SRV-013, ADR-0225) for Dart.
//!
//! «Настройки → Сервер → Удалённый доступ» of one server: the switch (on by
//! default since SRV-029, [`CoreKinoluneRemote::automatic`]), the relay (none, the server's built-in relay, the user's
//! own, Kinolune+) and what stands in the way, through
//! [`CoreSources::kinolune_remote`] and friends. The library reaches the
//! server through `pa_sources::remote` (home network, direct address,
//! tunnel); [`CoreLibrary::kinolune_relay_play`] gives the player the
//! server's 4 Mbit/s copy while the traffic goes through a relay, and
//! [`CoreLibrary::kinolune_network_changed`] makes the next connection
//! choose its route again.
//!
//! [`install`] plugs the iroh tunnel and our relay's transport into
//! `pa-sources` (`pa-away`, shared with the Apple TV app, SUB-053). Our
//! relay is the only transport that asks the subscription (ADR-0136 §2);
//! the other ways are free and never ask.
//!
//! Calls block on the network unless said otherwise.

use std::sync::Arc;

use pa_sources::remote as r;
use pa_vfs::{Prepared, Variant, VfsPath};

use super::entitlements::AppEntitlements;
use super::library::CoreLibrary;
use super::sources::{CoreSources, SourcesError};

type SourcesResult<T> = Result<T, SourcesError>;

/// Plugs the tunnel and our relay into the source managers; once.
pub(crate) fn install() {
    pa_away::install(Arc::new(AppEntitlements));
}

/// Remote access of one own server, for the settings.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreKinoluneRemote {
    /// Nobody chose the switch and the relay (SRV-029): it is on, with the
    /// way the server runs. `enabled` and `relay` say what that is.
    pub automatic: bool,
    /// The person has to hear once that this server is reachable from
    /// outside the home by default now
    /// ([`CoreSources::kinolune_remote_told`]).
    pub tell_default: bool,
    /// The switch.
    pub enabled: bool,
    /// `none` (the home network and the direct address only), `builtin`
    /// (the server's relay), `custom` (the user's own relay) or `plus`
    /// (our relay, Kinolune+).
    pub relay: String,
    /// The user's own relay.
    pub relay_url: Option<String>,
    /// The server's address for outside the home.
    pub direct: Option<String>,
    /// The server's node id, once seen at home.
    pub node_id: Option<String>,
    /// The relay the server runs: `none`, `builtin`, `custom`,
    /// `kinolune-plus`.
    pub server_relay_mode: Option<String>,
    /// Its URL, if it has one.
    pub server_relay_url: Option<String>,
    /// The server answered at home without remote access.
    pub server_off: bool,
    /// The server waits for an app with Kinolune+ and contacts nobody.
    pub server_waiting: bool,
    /// The way used last in this run: `lan`, `direct`, `relay`,
    /// `our_relay`.
    pub transport: Option<String>,
    /// The traffic went through a relay.
    pub relayed: bool,
    /// The playback cap of that way, kbit/s.
    pub max_bitrate_kbps: Option<u32>,
    /// What stands in the way outside the home: `off`, `not_learned`,
    /// `server_off`, `no_path`, `no_server_relay`, `plus_inactive`,
    /// `waiting` (this account has Kinolune+, the server does not know it
    /// yet: open the app at home once),
    /// `no_tunnel`, `relay_limit_reached`, `relay_full` (our relay is used
    /// up for the month, BUG-349), `unreachable`.
    pub problem: Option<String>,
    /// Details of `unreachable`, for the log.
    pub problem_detail: Option<String>,
}

impl From<r::RemoteStatus> for CoreKinoluneRemote {
    fn from(s: r::RemoteStatus) -> Self {
        let automatic = !s.options.is_chosen();
        let tell_default = automatic && !s.options.told;
        let o = s.options.effective();
        Self {
            automatic,
            tell_default,
            server_waiting: o.server_waits(),
            enabled: o.enabled,
            relay: o.relay.as_str().into(),
            relay_url: o.relay_url,
            direct: o.direct,
            node_id: o.server.as_ref().map(|v| v.node_id.clone()),
            server_relay_mode: o.server.as_ref().map(|v| v.relay_mode.clone()),
            server_relay_url: o.server.and_then(|v| v.relay_url),
            server_off: o.server_off,
            transport: s.route.map(|r| r.transport.as_str().into()),
            relayed: s.route.is_some_and(|r| r.relayed),
            max_bitrate_kbps: s.route.and_then(|r| r.max_bitrate_kbps),
            problem: s.problem.as_ref().map(|p| p.code().into()),
            problem_detail: s.problem.as_ref().and_then(|p| p.detail()).map(Into::into),
        }
    }
}

/// The user's settings of remote access.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreKinoluneRemoteSettings {
    /// Back to the default: `enabled` and `relay` do not count, `direct`
    /// does.
    pub automatic: bool,
    pub enabled: bool,
    /// `none`, `builtin`, `custom` or `plus`.
    pub relay: String,
    pub relay_url: Option<String>,
    pub direct: Option<String>,
}

/// Something the system of a server wants its owner to know (DIST-073).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreSystemNotice {
    /// The same problem keeps its id.
    pub id: String,
    /// `info`, `warning` or `critical`.
    pub level: String,
    /// When it happened or got worse.
    pub at_ms: i64,
    pub title: String,
    pub body: String,
}

impl CoreSources {
    /// Remote access of Kinolune source `id` now. No network.
    pub fn kinolune_remote(&self, id: i64) -> SourcesResult<CoreKinoluneRemote> {
        Ok(self.inner.kinolune_remote(id)?.into())
    }

    /// Changes the settings of remote access of Kinolune source `id`.
    pub fn kinolune_set_remote(
        &self,
        id: i64,
        settings: CoreKinoluneRemoteSettings,
    ) -> SourcesResult<CoreKinoluneRemote> {
        let settings = r::RemoteSettings {
            auto: settings.automatic,
            enabled: settings.enabled,
            relay: r::RelayChoice::parse(&settings.relay)?,
            relay_url: settings.relay_url,
            direct: settings.direct,
        };
        let status = self.inner.set_kinolune_remote(id, settings)?;
        crate::shared::sources_changed(&self.db_path);
        Ok(status.into())
    }

    /// Checks remote access of Kinolune source `id` now: asks the server
    /// at home (remembering its node id and relay), then tries the ways.
    pub fn kinolune_check_remote(&self, id: i64) -> SourcesResult<CoreKinoluneRemote> {
        Ok(self.inner.check_kinolune_remote(id)?.into())
    }

    /// The person saw the line of [`CoreKinoluneRemote::tell_default`]; the
    /// other devices do not show it again. No network.
    pub fn kinolune_remote_told(&self, id: i64) -> SourcesResult<()> {
        self.inner.remote_told(id)?;
        crate::shared::sources_changed(&self.db_path);
        Ok(())
    }

    /// Access from outside the home as server `id` itself has it (SRV-029);
    /// `None`: the server must be updated first. For its owner, signed in
    /// with the password; `forbidden` for anybody else.
    pub fn kinolune_server_remote(&self, id: i64) -> SourcesResult<Option<CoreServerRemote>> {
        self.inner
            .kinolune_server_remote(id)
            .map(|s| s.map(Into::into))
            .map_err(server_answer)
    }

    /// What the system of server `id` wants its owner to know, in `language`,
    /// the newest first; `forbidden` for anybody but an administrator.
    pub fn kinolune_system_notices(
        &self,
        id: i64,
        language: String,
    ) -> SourcesResult<Vec<CoreSystemNotice>> {
        let list = self
            .inner
            .kinolune_system_notices(id)
            .map_err(server_answer)?;
        Ok(list
            .into_iter()
            .map(|n| {
                let (title, body) = n.words(&language);
                CoreSystemNotice {
                    title: title.into(),
                    body: body.into(),
                    id: n.id,
                    level: n.level,
                    at_ms: n.at_ms,
                }
            })
            .collect())
    }

    /// Switches it on the server, without a restart; null stays as it is.
    /// `relay`: `none`, `builtin`, `kinolune-plus`, the URL of the owner's
    /// relay, or `auto`. `invalid`: the server cannot use it, or its config
    /// file says otherwise ([`CoreServerRemote::enabled_from`]). What is
    /// switched off here stays off.
    pub fn kinolune_set_server_remote(
        &self,
        id: i64,
        enabled: Option<bool>,
        relay: Option<String>,
    ) -> SourcesResult<Option<CoreServerRemote>> {
        let set = self
            .inner
            .set_kinolune_server_remote(id, enabled, relay.as_deref())
            .map_err(server_answer)?;
        crate::shared::sources_changed(&self.db_path);
        Ok(set.map(Into::into))
    }

    /// Makes the server follow the default (SRV-029): switches access from
    /// outside the home on there when it is on here and nobody ever chose
    /// it on the server. Never against the owner or the config file, and
    /// only from the owner's app. True if it was switched on now.
    /// [`CoreSources::kinolune_add`] does it; for a server added earlier the
    /// app calls it when it comes to the front at home.
    pub fn kinolune_remote_follow(&self, id: i64) -> SourcesResult<bool> {
        let done = self.inner.kinolune_remote_follow(id)?;
        if done {
            crate::shared::sources_changed(&self.db_path);
        }
        Ok(done)
    }

    /// Lets the other devices of this family use the server without the
    /// password (SRV-029): they sign in with their device keys, watch, and
    /// manage nothing. False: the server is not in the family yet
    /// (`CoreSync::connect_server` first) or too old. The setup calls it
    /// after connecting the server; anywhere else the person is asked first.
    pub fn kinolune_let_family_in(&self, id: i64) -> SourcesResult<bool> {
        self.inner.let_family_in(id).map_err(server_answer)
    }

    /// Whether they may; null: the server is not in the family yet or too
    /// old. After a sign-in with the password the app asks when they may
    /// not: a new password on the server takes the permission back.
    pub fn kinolune_family_devices(&self, id: i64) -> SourcesResult<Option<CoreFamilyDevices>> {
        self.inner
            .family_devices(id)
            .map(|f| {
                f.map(|f| CoreFamilyDevices {
                    allowed: f.allowed,
                    can_change: f.can_change,
                })
            })
            .map_err(server_answer)
    }

    /// Takes it back: the other devices are signed out of the server.
    pub fn kinolune_keep_family_out(&self, id: i64) -> SourcesResult<bool> {
        self.inner.keep_family_out(id).map_err(server_answer)
    }

    /// This account has no Kinolune+ any more: the servers within reach
    /// leave our relay, unless another user of the server keeps it. Call it
    /// when the subscription ended, not on every start.
    pub fn kinolune_plus_relay_end(&self) -> SourcesResult<CorePlusRelayTold> {
        let done = self.inner.end_plus_relay()?;
        crate::shared::sources_changed(&self.db_path);
        Ok(CorePlusRelayTold {
            told: done.told,
            missed: done.missed,
        })
    }

    /// Our relay (SUB-011, Kinolune+): grants this device's relay node and
    /// the own servers that use our relay (`relay = "kinolune-plus"`,
    /// learned at home) for about a week, with a `relay` service token of
    /// `account_id` from `base_url` (the account backend). Without such a
    /// server nothing is sent. The app calls it at start, on coming to the
    /// front at most twice a day and after a server was checked. A granted
    /// server is told so ([`CorePlusRelayGrant::told`], SRV-029): one that
    /// waited connects to our relay from then on. A server out of reach is
    /// told next time, so the first time must be at home.
    ///
    /// `relay_not_ready`: we run no relay yet; nothing is wrong at home.
    ///
    /// A relay that is used up is an answer ([`CorePlusRelayGrant::refused`],
    /// BUG-349): it is left alone until the date the backend gave, only
    /// direct ways are tried, and the next call asks again.
    pub fn kinolune_plus_relay_grant(
        &self,
        base_url: String,
        account_id: String,
        service_token: String,
    ) -> SourcesResult<CorePlusRelayGrant> {
        let store = crate::api::secrets::store().map_err(|e| SourcesError {
            code: "secrets".into(),
            message: e.message,
        })?;
        let done = pa_away::grant(&self.inner, store, &base_url, account_id, service_token)
            .map_err(|e| match e {
                pa_away::GrantError::Sources(e) => SourcesError::from(e),
                pa_away::GrantError::Failed { code, message } => SourcesError {
                    code: code.into(),
                    message,
                },
            })?;
        if done.url.is_some() {
            crate::shared::sources_changed(&self.db_path);
        }
        Ok(CorePlusRelayGrant {
            device: done.device,
            servers: done.servers,
            url: done.url,
            expires_ms: done.expires_ms,
            refused: done.refused.map(|r| CorePlusRelayRefusal {
                reason: r.reason,
                used_bytes: r.used_bytes,
                limit_bytes: r.limit_bytes,
                resets_ms: r.resets_ms,
            }),
            told: done.told,
            waiting: done.waiting,
        })
    }
}

/// `forbidden` instead of the general code for "not the owner".
fn server_answer(e: pa_sources::Error) -> SourcesError {
    match e {
        pa_sources::Error::Server {
            kind: pa_vfs::ErrorKind::PermissionDenied,
            message,
        } => SourcesError {
            code: "forbidden".into(),
            message,
        },
        e => e.into(),
    }
}

/// Access from outside the home as the server has it (SRV-029).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreServerRemote {
    pub enabled: bool,
    /// `config` (its config file: read-only here), `owner` or `default`
    /// (nobody chose).
    pub enabled_from: String,
    /// `none`, `builtin`, `custom` or `kinolune-plus`.
    pub relay: String,
    /// The owner's relay with `custom`.
    pub relay_url: Option<String>,
    /// As `enabled_from`.
    pub relay_from: String,
    /// The server has a built-in relay to choose.
    pub builtin_available: bool,
    /// `off`, `waiting` (for an app with Kinolune+; contacts nobody),
    /// `running` or `failed`.
    pub state: String,
    /// The server's own address answers the internet. Without it a port
    /// forward or a DDNS address does not work: the server must be told so
    /// in its config (`clients = "any"`).
    pub internet_clients: bool,
    /// Names of the accounts whose Kinolune+ keeps the server on our relay.
    pub plus_users: Vec<String>,
}

/// Whether the other devices of the family use the server without the
/// password.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CoreFamilyDevices {
    pub allowed: bool,
    /// Signed in with the password here: it can be changed.
    pub can_change: bool,
}

impl From<r::RemoteServer> for CoreServerRemote {
    fn from(s: r::RemoteServer) -> Self {
        Self {
            enabled: s.enabled,
            enabled_from: s.enabled_from.as_str().into(),
            relay: s.relay,
            relay_url: s.relay_url,
            relay_from: s.relay_from.as_str().into(),
            builtin_available: s.builtin_available,
            state: s.state,
            internet_clients: s.internet_clients,
            plus_users: s.plus_users,
        }
    }
}

/// What [`CoreSources::kinolune_plus_relay_end`] did.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CorePlusRelayTold {
    pub told: u32,
    /// Servers out of reach or too old; they leave by themselves later.
    pub missed: u32,
}

/// Our relay is used up for now (BUG-349).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CorePlusRelayRefusal {
    /// `relay_limit_reached` (this account's traffic of the month) or
    /// `relay_full` (that of all subscribers together).
    pub reason: String,
    /// What the account used this month, bytes.
    pub used_bytes: Option<i64>,
    /// Its limit, bytes; the backend decides it.
    pub limit_bytes: Option<i64>,
    /// When the relay works again, ms since the epoch.
    pub resets_ms: Option<i64>,
}

/// What [`CoreSources::kinolune_plus_relay_grant`] did.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CorePlusRelayGrant {
    /// This device's node at our relay.
    pub device: String,
    /// Own servers granted (0: none uses our relay, nothing was sent).
    pub servers: u32,
    /// Our relay's URL, when granted.
    pub url: Option<String>,
    /// When the grant runs out, ms.
    pub expires_ms: Option<i64>,
    /// Our relay is used up for now: nothing was granted anew, what was
    /// granted before works again later by itself.
    pub refused: Option<CorePlusRelayRefusal>,
    /// Servers that heard of the grant just now (SRV-029).
    pub told: u32,
    /// Own servers that still wait: the app must be opened at home once.
    pub waiting: u32,
}

/// How the player plays a file of the own server.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct CoreRelayPlay {
    /// The traffic goes through a relay now.
    pub relayed: bool,
    /// The cap of the way, kbit/s.
    pub max_bitrate_kbps: Option<u32>,
    /// The path (same source) of the server's copy at the cap, when it is
    /// ready; the original plays otherwise (the server starts making the
    /// copy for the next time).
    pub path: Option<String>,
}

/// The way to the own server while a film plays (SRV-031).
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct CoreAway {
    /// Which way leads to the server is known. Without it `away` says
    /// nothing: the connection was lost and not made again yet (BUG-791).
    pub known: bool,
    /// Not in the home network: by a direct address or a tunnel.
    pub away: bool,
    /// How fast the server has been sending lately; `None`: little was read.
    pub link_kbps: Option<u32>,
}

/// Size of file `rel_path` of source `source_id` from its last scan.
fn size_in_library(catalog: &pa_catalog::Catalog, source_id: i64, rel_path: &str) -> Option<u64> {
    let rel_path = rel_path.trim_start_matches('/');
    let parts = catalog.play_parts(source_id, rel_path).ok()?;
    let file = parts.into_iter().find(|p| p.rel_path == rel_path)?;
    u64::try_from(file.size_bytes).ok().filter(|size| *size > 0)
}

impl CoreLibrary {
    /// How the server of source `source_id` is reached now and how fast it
    /// sends. Asks nothing over the network, except that after the device
    /// changed networks it may connect again; for other sources, not known.
    pub fn kinolune_away(&self, source_id: i64) -> CoreAway {
        let away = |i: r::RouteInfo| i.transport != pa_remote::Transport::Lan;
        let Some(route) = r::current_route(source_id) else {
            return CoreAway::default();
        };
        if !away(route) {
            return CoreAway {
                known: true,
                ..CoreAway::default()
            };
        }
        let vfs = self.opener().vfs(source_id).ok();
        // BUG-791: connecting again may have lost the way or found another.
        r::current_route(source_id).map_or_else(CoreAway::default, |route| CoreAway {
            known: true,
            away: away(route),
            link_kbps: vfs.and_then(|v| v.link_kbps()),
        })
    }

    /// Size of film `rel_path` of the own server `source_id` in bytes, as
    /// the library knows it, else as the server lists it; `None` for other
    /// sources or files.
    pub fn kinolune_file_size(&self, source_id: i64, rel_path: String) -> Option<u64> {
        let kinolune = self.catalog().sources().is_ok_and(|all| {
            all.iter()
                .any(|s| s.id == source_id && s.kind == "kinolune")
        });
        if !kinolune {
            return None;
        }
        // BUG-797: the server would list all its libraries for this.
        let known = size_in_library(&self.catalog(), source_id, &rel_path);
        if known.is_some() {
            return known;
        }
        let film = VfsPath::parse(&format!("/{}", rel_path.trim_start_matches('/'))).ok()?;
        let found = self.opener().vfs(source_id).ok()?.stat(&film).ok()?;
        (found.size > 0).then_some(found.size)
    }

    /// The path (same source) of the playlist of film `rel_path` made at
    /// `kbps` while it plays, with the audio stream `audio` (position among
    /// the audio streams; the default one without) and the subtitle stream
    /// `subtitle`: its text, or its pictures drawn into the video. Asks
    /// nothing.
    pub fn kinolune_live_path(
        &self,
        rel_path: String,
        kbps: u32,
        audio: Option<u32>,
        subtitle: Option<u32>,
    ) -> Option<String> {
        let film = VfsPath::parse(&format!("/{}", rel_path.trim_start_matches('/'))).ok()?;
        let path = pa_remote::live::live_path(&film, kbps, audio, subtitle).ok()?;
        Some(path.as_str().trim_start_matches('/').to_owned())
    }

    /// For file `rel_path` of source `source_id`: whether the own server
    /// is reached through a relay now and, if so, the path of its copy at
    /// the relay cap (SRV-013). Nothing for other sources. Never fails:
    /// the original plays when anything goes wrong.
    pub fn kinolune_relay_play(&self, source_id: i64, rel_path: String) -> CoreRelayPlay {
        let kinolune = self.catalog().sources().is_ok_and(|all| {
            all.iter()
                .any(|s| s.id == source_id && s.kind == "kinolune")
        });
        if !kinolune {
            return CoreRelayPlay::default();
        }
        // Connects if needed: the route is chosen with the connection.
        let Ok(vfs) = self.opener().vfs(source_id) else {
            return CoreRelayPlay::default();
        };
        let Some(route) = r::current_route(source_id) else {
            return CoreRelayPlay::default();
        };
        let Some(kbps) = route.max_bitrate_kbps.filter(|_| route.relayed) else {
            return CoreRelayPlay::default();
        };
        let path = VfsPath::parse(&format!("/{}", rel_path.trim_start_matches('/')))
            .ok()
            .and_then(
                |p| match vfs.prepare(&p, Variant::Optimized { bitrate_kbps: kbps }, true) {
                    Ok(Prepared::Ready(copy)) => {
                        Some(copy.as_str().trim_start_matches('/').to_owned())
                    }
                    _ => None,
                },
            );
        CoreRelayPlay {
            relayed: true,
            max_bitrate_kbps: Some(kbps),
            path,
        }
    }

    /// The device changed networks (Wi-Fi, mobile data, none): servers
    /// with remote access choose their route again on the next read.
    pub fn kinolune_network_changed(&self) {
        let had = r::any_route();
        r::network_changed();
        if had {
            self.opener().reset();
        }
        if let Some(sync) = self.sync_service() {
            sync.network_changed();
        }
    }
}

#[cfg(test)]
mod tests {
    use std::io::{BufRead as _, BufReader, Write as _};
    use std::net::TcpListener;
    use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
    use std::sync::{Mutex, MutexGuard, PoisonError};

    use pa_secrets::{MemoryStore, SecretString};
    use pa_sources::{NewSource, SourceKind, SourceManager};

    use super::*;

    /// The routes of the process are kept by source id: one test at a time.
    fn alone() -> MutexGuard<'static, ()> {
        static ALONE: Mutex<()> = Mutex::new(());
        ALONE.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn library(dir: &std::path::Path) -> (CoreLibrary, Arc<SourceManager>) {
        let db = dir.join("library.db");
        let lib = CoreLibrary::open(db.to_string_lossy().into()).unwrap();
        let manager = SourceManager::open(&db, Arc::new(MemoryStore::new())).unwrap();
        (lib, Arc::new(manager))
    }

    fn server_source(manager: &SourceManager, address: &str) -> i64 {
        let new = NewSource::new(SourceKind::Kinolune, "Home", address)
            .with_login("kira", SecretString::new("token"));
        manager.create(new).unwrap().id
    }

    /// Answers `/health` while the switch is on.
    fn health_server() -> (String, Arc<AtomicBool>) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let address = format!("http://{}", listener.local_addr().unwrap());
        let up = Arc::new(AtomicBool::new(true));
        let answers = Arc::clone(&up);
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { continue };
                let mut request = BufReader::new(stream.try_clone().unwrap());
                let mut line = String::new();
                while request.read_line(&mut line).is_ok_and(|n| n > 2) {
                    line.clear();
                }
                let (status, body) = if answers.load(Ordering::SeqCst) {
                    let service = pa_remote::SERVICE;
                    let major = pa_remote::API_MAJOR;
                    let api = format!(r#"{{"major":{major},"minor":0}}"#);
                    (
                        "200 OK",
                        format!(r#"{{"service":"{service}","version":"1.0.0","api":{api}}}"#),
                    )
                } else {
                    ("503 Service Unavailable", String::new())
                };
                let _ = write!(
                    stream,
                    "HTTP/1.1 {status}\r\ncontent-type: application/json\r\n\
                     content-length: {}\r\nconnection: close\r\n\r\n{body}",
                    body.len()
                );
            }
        });
        (address, up)
    }

    #[test]
    fn a_lost_way_is_not_the_home_network() {
        let _alone = alone();
        let dir = tempfile::tempdir().unwrap();
        let (lib, manager) = library(dir.path());
        let connector = pa_catalog::SourcesConnector::new(Arc::clone(&manager));
        lib.catalog().set_connector(Arc::new(connector));
        let (address, up) = health_server();
        // Nobody answers at the home address of this one.
        let away = server_source(&manager, "http://127.0.0.1:1");
        let settings = r::RemoteSettings {
            auto: false,
            enabled: true,
            relay: r::RelayChoice::None,
            relay_url: None,
            direct: Some(address.clone()),
        };
        manager.set_kinolune_remote(away, settings).unwrap();
        let unknown = CoreAway::default();
        assert!(!unknown.known);
        assert_eq!(lib.kinolune_away(away), unknown, "not reached yet");

        let outside = CoreAway {
            known: true,
            away: true,
            link_kbps: None,
        };
        lib.opener().vfs(away).unwrap();
        assert_eq!(lib.kinolune_away(away), outside);

        // BUG-791: the coverage is lost, and connecting again fails.
        up.store(false, Ordering::SeqCst);
        lib.kinolune_network_changed();
        assert_eq!(lib.kinolune_away(away), unknown);
        assert_eq!(lib.kinolune_away(away), unknown);

        // The player reads again.
        up.store(true, Ordering::SeqCst);
        lib.opener().vfs(away).unwrap();
        assert_eq!(lib.kinolune_away(away), outside);

        let home = server_source(&manager, &address);
        lib.opener().vfs(home).unwrap();
        let at_home = CoreAway {
            known: true,
            ..CoreAway::default()
        };
        assert_eq!(lib.kinolune_away(home), at_home);
    }

    /// Counts who wants to reach a server; nobody does.
    #[derive(Debug, Default)]
    struct NoServer(AtomicUsize);

    impl pa_catalog::Connector for NoServer {
        fn connect(
            &self,
            _: &pa_catalog::Source,
        ) -> Result<Arc<dyn pa_vfs::Vfs>, pa_catalog::Error> {
            self.0.fetch_add(1, Ordering::SeqCst);
            Err(pa_catalog::Error::Io("no server".into()))
        }
    }

    /// BUG-797: «Watch» does not wait for the list of the whole server.
    #[test]
    fn the_size_of_a_film_comes_from_the_library() {
        let dir = tempfile::tempdir().unwrap();
        let (lib, manager) = library(dir.path());
        let server = Arc::new(NoServer::default());
        lib.catalog().set_connector(server.clone());
        let id = server_source(&manager, "http://127.0.0.1:1");
        let conn = pa_library::open(dir.path().join("library.db")).unwrap();
        conn.execute(
            "INSERT INTO files (source_id, path, size_bytes, added_at_ms)
             VALUES (?1, '/Films/Film.mkv', 5000, 0), (?1, '/Films/Empty.mkv', 0, 0)",
            [id],
        )
        .unwrap();
        let size = |path: &str| lib.kinolune_file_size(id, path.into());
        assert_eq!(size("Films/Film.mkv"), Some(5000));
        assert_eq!(size("/Films/Film.mkv"), Some(5000));
        assert_eq!(server.0.load(Ordering::SeqCst), 0, "nothing was asked");
        // What the library does not know the server is asked for.
        assert_eq!(size("Films/Empty.mkv"), None);
        assert_eq!(size("Films/Other.mkv"), None);
        assert_eq!(server.0.load(Ordering::SeqCst), 2);
        let other = lib.kinolune_file_size(id + 1, "Films/Film.mkv".into());
        assert_eq!(other, None, "not the own server");
    }

    #[test]
    fn settings_round_trip_through_the_facade() {
        let _alone = alone();
        let dir = tempfile::tempdir().unwrap();
        let sources = CoreSources {
            inner: pa_sources::SourceManager::open(
                dir.path().join("library.db"),
                Arc::new(pa_secrets::MemoryStore::new()),
            )
            .unwrap(),
            backend: "memory".into(),
            fallback_reason: None,
            db_path: dir.path().join("library.db"),
        };
        let source = sources
            .inner
            .create(pa_sources::NewSource::new(
                pa_sources::SourceKind::Kinolune,
                "Home",
                "https://nas.local:8487",
            ))
            .unwrap();
        // Nobody chose: on, through our relay unless the server has its own.
        let first = sources.kinolune_remote(source.id).unwrap();
        assert!(first.automatic && first.enabled && first.tell_default);
        assert_eq!(first.relay, "plus");
        assert_eq!(first.problem.as_deref(), Some("not_learned"));
        sources.kinolune_remote_told(source.id).unwrap();
        let first = sources.kinolune_remote(source.id).unwrap();
        assert!(first.automatic && !first.tell_default);
        let settings = |automatic, enabled| CoreKinoluneRemoteSettings {
            automatic,
            enabled,
            relay: "none".into(),
            relay_url: None,
            direct: None,
        };
        let off = sources
            .kinolune_set_remote(source.id, settings(false, false))
            .unwrap();
        assert!(!off.automatic && !off.enabled);
        assert_eq!(off.relay, "none");
        assert_eq!(off.problem.as_deref(), Some("off"));
        let back = sources
            .kinolune_set_remote(source.id, settings(true, false))
            .unwrap();
        assert!(back.automatic && back.enabled);
        let on = sources
            .kinolune_set_remote(
                source.id,
                CoreKinoluneRemoteSettings {
                    automatic: false,
                    enabled: true,
                    relay: "builtin".into(),
                    relay_url: None,
                    direct: Some("home.example".into()),
                },
            )
            .unwrap();
        assert!(on.enabled);
        assert_eq!(on.relay, "builtin");
        assert_eq!(on.direct.as_deref(), Some("https://home.example:8487"));
        // Not seen at home yet: the node id is not known.
        assert_eq!(on.problem.as_deref(), Some("not_learned"));
        assert!(
            sources
                .kinolune_set_remote(
                    source.id,
                    CoreKinoluneRemoteSettings {
                        automatic: false,
                        enabled: true,
                        relay: "n0".into(),
                        relay_url: None,
                        direct: None,
                    },
                )
                .is_err()
        );
        // The source form keeps the remote settings.
        let mut input = super::super::sources::CoreSourceInput {
            kind: "kinolune".into(),
            name: "Home 2".into(),
            address: "https://nas.local:8487".into(),
            username: None,
            password: None,
            ssh_private_key: None,
            options: super::super::sources::CoreSourceOptions::default(),
            scan_into_library: true,
            auto_scan: true,
            enabled: true,
            sync: "off".into(),
        };
        input.options.smb_version = "any".into();
        sources.update(source.id, input).unwrap();
        assert!(sources.kinolune_remote(source.id).unwrap().enabled);
    }
}
