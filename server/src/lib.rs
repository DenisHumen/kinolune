// SPDX-License-Identifier: MPL-2.0
//! Kinolune media server (mode B, `docs/research/04` §1.5).
//!
//! One binary on top of the same core crates as the apps: `pa-runtime` for
//! the tokio runtime, data directories and settings, `pa-library` for the
//! library database (SQLite WAL, same schema and migrations as the client).
//! This crate adds the HTTP layer (axum), configuration, structured logs,
//! graceful shutdown and the sync hub ([`sync`], WebSocket at
//! [`sync::PATH`]). The HTTP API is described by OpenAPI 3.1 generated from
//! the handlers ([`api`], `docs/api/openapi.json`, SRV-002).
//!
//! Transport (SRV-004, ADR-0029): HTTPS by default with a self-signed
//! certificate ([`tls`]) whose fingerprint clients pin; the server announces
//! itself on mDNS as `_projectalpha._tcp` with that fingerprint in TXT `fp`
//! ([`announce`]). Plain HTTP only with `[tls] enabled = false`.
//!
//! Accounts and sign-in (SRV-003, [`auth`]): local users, PASETO access
//! tokens with rotating refresh tokens, PIN profiles on paired devices,
//! lockout after failed attempts; administration needs an administrator.
//!
//! [`Server::bind`] opens the databases, loads or creates the certificate and
//! binds the socket; [`Server::run`] announces the server, serves until the
//! shutdown future resolves, lets in-flight requests finish, withdraws the
//! announcement, closes sync connections and checkpoints the databases.

pub mod account;
pub mod activity;
pub mod anidb;
pub mod announce;
mod answers;
pub mod api;
pub mod auth;
pub mod compat;
pub mod config;
pub mod conns;
pub mod deletion;
pub mod discs;
pub mod events;
pub mod family;
pub mod family_admin;
#[cfg(feature = "fuzzing")]
pub mod fuzzing;
mod http;
pub mod install_count;
pub mod jobs;
pub mod join;
#[cfg(unix)]
pub mod keeper;
pub mod landlock;
mod language;
pub mod libraries;
pub mod logging;
mod machine;
pub mod media;
mod memory;
mod name;
pub mod net;
mod night_update;
pub mod notice;
pub mod os_update;
pub mod pairing;
pub mod places;
mod remote;
mod review;
mod room;
pub mod storage;
pub mod stream;
pub mod sync;
mod system;
mod system_notices;
pub mod tls;
pub mod transcode;
pub mod trickplay;
pub mod twitch;
mod upload;
pub mod web;

use std::future::{Future, IntoFuture as _};
use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use pa_catalog::drive::DiscShelf;
use pa_catalog::pa_disc_drive::{DiscDrives, SystemDrives};
use pa_discovery::{Fingerprint, Interfaces, MdnsConfig};
use pa_library::rusqlite::Connection;
use tokio::net::TcpListener;

pub use config::Config;

/// Server version reported by `/health`.
pub const VERSION: &str = env!("CARGO_PKG_VERSION");

/// Service name reported by `/health` (same as the NAS OS unit).
pub const SERVICE: &str = "alpha-media";

/// Error of server start-up and shutdown.
#[derive(Debug, thiserror::Error)]
#[non_exhaustive]
pub enum Error {
    /// Invalid configuration file or environment variable.
    #[error("config: {0}")]
    Config(String),
    /// Core runtime or data directories.
    #[error(transparent)]
    Runtime(#[from] pa_runtime::RuntimeError),
    /// The library database could not be opened or migrated.
    #[error("library database {path}: {source}")]
    Library {
        /// Database file.
        path: PathBuf,
        /// Cause.
        source: pa_library::Error,
    },
    /// The sync journal could not be opened.
    #[error("sync journal {path}: {source}")]
    Sync {
        /// Database file.
        path: PathBuf,
        /// Cause.
        source: sync::journal::JournalError,
    },
    /// Certificate or key could not be loaded, created or used.
    #[error("tls: {0}")]
    Tls(String),
    /// The device family (keys, roster) could not be loaded.
    #[error("device family in {path}: {source}")]
    Pairing {
        /// Data directory.
        path: PathBuf,
        /// Cause.
        source: pa_pairing::Error,
    },
    /// The library views or the image cache could not be opened (SRV-006).
    #[error("media: {0}")]
    Media(String),
    /// The account database or the token key could not be opened.
    #[error("auth: {0}")]
    Auth(String),
    /// Socket or other I/O error.
    #[error("{context}: {source}")]
    Io {
        /// What was being done.
        context: String,
        /// Cause.
        source: std::io::Error,
    },
}

/// How far before the copy a rollback went to the journal is applied
/// again from (LIB-030): an op received just before the copy was made may
/// have reached the library after it.
const REPLAY_MARGIN_MS: i64 = 5 * 60 * 1000;

/// LIB-030: what the server does after a repair of the library database.
///
/// - The library connection (shared with the sync hub) is opened anew.
/// - After a rollback to a copy (or a rebuild that lost user data) the
///   ops the sync hub journaled since the copy go into the library again:
///   devices do not send them again, as the hub's vector counts them. The
///   rollback is remembered in the journal (`restored_at` of the backups),
///   so one that a crash interrupted is replayed at the next start.
fn repair_follower(
    library: Library,
    hub: sync::Hub,
    catalog: std::sync::Arc<pa_catalog::Catalog>,
) -> libraries::RepairFollower {
    std::sync::Arc::new(move |report: Option<&pa_catalog::RepairReport>| {
        let since = match report {
            Some(r) => {
                if let Err(e) = library.reopen() {
                    tracing::error!(error = %e, "library connection not reopened after a repair");
                }
                match (&r.restored, r.user_data_lost) {
                    (Some(copy), _) => Some((
                        copy.made_at_ms.saturating_sub(REPLAY_MARGIN_MS),
                        Some(copy.made_at_ms),
                    )),
                    (None, true) => Some((0, None)),
                    (None, false) => None,
                }
            }
            None => None,
        };
        let restored_at = catalog.restored_at();
        // A rollback not yet followed (the server stopped before it was):
        // its copy is not known any more, the whole journal goes again.
        let since = since.or((restored_at > hub.replayed_rollback()).then_some((0, None)));
        let Some((since, copy_ms)) = since else {
            return;
        };
        match hub.replay_into_library(since, copy_ms) {
            Ok(_) => {
                if let Err(e) = hub.set_replayed_rollback(restored_at) {
                    tracing::warn!(error = %e, "sync: the replay after a rollback is not remembered");
                }
            }
            Err(e) => tracing::error!(error = %e, "sync: journal not applied after a rollback"),
        }
    })
}

/// The library database shared by request handlers. SQLite allows one
/// writer; the mutex serializes access, and handlers run queries in
/// `spawn_blocking` so the async workers never wait on it.
///
/// Every clone (the request handlers, the sync hub, the background runs)
/// shares one connection: [`reopen`](Self::reopen) swaps it for all of them
/// after a repair of the file (LIB-030), and requests in flight wait on the
/// mutex instead of failing.
#[derive(Clone)]
pub struct Library {
    conn: Arc<Mutex<Connection>>,
    path: Arc<PathBuf>,
}

/// Ends a transaction that a query left open. A savepoint whose commit
/// failed (a full disk) stays open; everything written later on the shared
/// connection would be part of it and be lost at the next stop (SYNC-020).
pub(crate) fn end_transaction(conn: &Connection) {
    if conn.is_autocommit() {
        return;
    }
    match conn.execute_batch("ROLLBACK") {
        Ok(()) => tracing::warn!("library: a transaction that failed to commit was rolled back"),
        Err(e) => tracing::error!(error = %e, "library: transaction not rolled back"),
    }
}

impl Library {
    /// Opens (creating and migrating if needed) the database file.
    pub fn open(path: &Path) -> Result<Self, Error> {
        let conn = pa_library::open(path).map_err(|source| Error::Library {
            path: path.to_owned(),
            source,
        })?;
        Ok(Self {
            conn: Arc::new(Mutex::new(conn)),
            path: Arc::new(path.to_owned()),
        })
    }

    /// LIB-030: opens the database file anew and puts the new connection in
    /// place of the old one for every clone, after a repair of the file (a
    /// connection opened before it may hold a file that is no longer the
    /// database). Waits for the query in flight; queries that come meanwhile
    /// wait too. On failure the old connection stays. Blocking.
    pub fn reopen(&self) -> Result<(), Error> {
        let fresh = pa_library::open(self.path.as_path()).map_err(|source| Error::Library {
            path: self.path.as_ref().clone(),
            source,
        })?;
        let old = {
            let mut conn = self.conn.lock().unwrap_or_else(|e| e.into_inner());
            std::mem::replace(&mut *conn, fresh)
        };
        drop(old);
        Ok(())
    }

    /// Runs `f` with the connection on the blocking thread pool.
    pub async fn with<T, F>(&self, f: F) -> Result<T, pa_library::rusqlite::Error>
    where
        T: Send + 'static,
        F: FnOnce(&Connection) -> Result<T, pa_library::rusqlite::Error> + Send + 'static,
    {
        let conn = Arc::clone(&self.conn);
        tokio::task::spawn_blocking(move || {
            let conn = conn.lock().unwrap_or_else(|e| e.into_inner());
            let done = f(&conn);
            end_transaction(&conn);
            done
        })
        .await
        .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()))
    }

    /// Runs `f` with the connection for writing, on the blocking thread pool.
    pub async fn with_mut<T, F>(&self, f: F) -> Result<T, pa_library::Error>
    where
        T: Send + 'static,
        F: FnOnce(&mut Connection) -> Result<T, pa_library::Error> + Send + 'static,
    {
        let conn = Arc::clone(&self.conn);
        tokio::task::spawn_blocking(move || {
            let mut conn = conn.lock().unwrap_or_else(|e| e.into_inner());
            let done = f(&mut conn);
            end_transaction(&conn);
            done
        })
        .await
        .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()))
    }

    /// [`with`](Self::with) for the queries of `pa-library` modules.
    pub async fn with_result<T, F>(&self, f: F) -> Result<T, pa_library::Error>
    where
        T: Send + 'static,
        F: FnOnce(&Connection) -> Result<T, pa_library::Error> + Send + 'static,
    {
        self.with_mut(move |conn| f(conn)).await
    }

    /// Runs `f` on the connection on this thread (callers already on a
    /// blocking thread: jobs, background runs).
    pub fn blocking<T>(&self, f: impl FnOnce(&Connection) -> T) -> T {
        let conn = self.conn.lock().unwrap_or_else(|e| e.into_inner());
        let done = f(&conn);
        end_transaction(&conn);
        done
    }

    /// Newest applied schema version.
    pub async fn schema_version(&self) -> Result<i64, pa_library::rusqlite::Error> {
        self.with(|conn| {
            conn.query_row(
                &format!(
                    "SELECT coalesce(max(version), 0) FROM {}",
                    pa_library::HISTORY_TABLE
                ),
                [],
                |r| r.get(0),
            )
        })
        .await
    }

    /// Moves the WAL into the main file so a stopped server leaves one
    /// self-contained database (backup = copy of the file).
    pub async fn checkpoint(&self) -> Result<(), pa_library::rusqlite::Error> {
        self.with(|conn| conn.query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |_| Ok(())))
            .await
    }
}

/// A server with an open database and a bound socket, not yet serving.
pub struct Server {
    listener: TcpListener,
    library: Library,
    media: media::Media,
    hub: sync::Hub,
    activity: activity::Activity,
    auth: auth::Auth,
    jobs: jobs::Jobs,
    events: events::Events,
    tls: Option<tls::TlsIdentity>,
    discovery: config::DiscoveryConfig,
    clients: net::Clients,
    mdns: MdnsConfig,
    config_libraries: Vec<config::LibraryConfig>,
    libraries: libraries::Libraries,
    /// The server family (SRV-022), changeable from an app (SRV-025).
    family: family_admin::FamilyControl,
    /// Find family members by mDNS.
    family_discover: bool,
    transcoder: transcode::Transcoder,
    optimizer: transcode::optimize::Optimizer,
    /// AniDB with the owner's account (SRV-024).
    anidb: anidb::AnidbControl,
    /// Trickplay previews (SRV-024).
    previews: trickplay::Previews,
    /// Storage targets, quotas, retention (SRV-015).
    storage: storage::Storage,
    twitch: twitch::TwitchControl,
    /// Compatibility with the current apps (PKG-001).
    compat: compat::CompatWatch,
    account: account::Account,
    install_count: install_count::InstallCount,
    name: name::ServerName,
    night: night_update::NightUpdater,
    os_updater: os_update::OsUpdater,
    /// What Kinolune OS tells its owner (DIST-073).
    board: system_notices::Board,
    /// Where the administration of Kinolune OS comes in (DIST-048).
    door: Option<system::Door>,
    /// Access from outside the home over iroh (SRV-013), switched from the
    /// owner's app too (SRV-029).
    remote: remote::RemoteControl,
    /// The web pages (SRV-026).
    web: web::Web,
    /// The discs in the drives of this machine (PLAY-020).
    discs: Arc<DiscShelf>,
    /// New devices of the family's people that ask to join (SUB-044).
    joins: join::JoinDesk,
}

impl Server {
    /// Opens `data_dir/library.sqlite3` and `data_dir/sync.sqlite3`, loads
    /// or creates the TLS certificate (unless TLS is off) and binds
    /// `config.listen`.
    pub async fn bind(config: &Config, data_dir: &Path) -> Result<Self, Error> {
        let path = data_dir.join(config::LIBRARY_FILE);
        let journal = data_dir.join(sync::JOURNAL_FILE);
        let listener = TcpListener::bind(config.listen)
            .await
            .map_err(|source| Error::Io {
                context: if source.kind() == std::io::ErrorKind::AddrInUse {
                    format!(
                        "port {} is taken by another program; stop it or choose another port \
                         with ALPHA_MEDIA_LISTEN=0.0.0.0:<port>",
                        config.listen.port()
                    )
                } else {
                    format!("bind {}", config.listen)
                },
                source,
            })?;
        // Pairing QR codes carry the actual address, when it is a concrete one.
        let addr = listener
            .local_addr()
            .ok()
            .filter(|a| !a.ip().is_unspecified())
            .map(|a| a.to_string());
        let name = {
            let (given, dir) = (config.discovery.name.clone(), data_dir.to_owned());
            tokio::task::spawn_blocking(move || name::ServerName::open(given.as_deref(), &dir))
                .await
                .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()))
        };
        let activity = activity::Activity::default();
        let events = events::Events::default();
        let (library, media, hub, auth, jobs, tls, family, anidb, previews, storage, twitch) = {
            let path = path.clone();
            let sync_config = config.sync.clone();
            let auth_config = config.auth.clone();
            let tls_config = config.tls.clone();
            let family_config = config.family.clone();
            let server_name = name.get();
            let anidb_config = config.anidb.clone();
            let trickplay_config = config.trickplay.clone();
            let transcode_config = config.transcode.clone();
            let secrets_config = config.secrets.clone();
            let storage_config = config.storage.clone();
            let twitch_config = config.twitch.clone();
            let data_dir = data_dir.to_owned();
            let activity = activity.clone();
            let events = events.clone();
            tokio::task::spawn_blocking(move || {
                // LIB-030: check/repair/roll back and the pre-migration copy
                // run before any other connection opens the file; a rollback
                // renames files under an open connection otherwise.
                let media = media::Media::open(&path, &data_dir)?;
                let library = Library::open(&path)?;
                let hub = sync::Hub::open(
                    &journal,
                    library.clone(),
                    &sync_config,
                    &data_dir,
                    addr,
                    &secrets_config,
                )?;
                let auth = auth::Auth::open(&data_dir, hub.pairing().clone(), &auth_config)?;
                // The server id is the hub id: one stable UUID per server.
                let tls = tls_config
                    .enabled
                    .then(|| {
                        tls::TlsIdentity::load_or_create(
                            tls_config.cert.as_deref(),
                            tls_config.key.as_deref(),
                            &data_dir,
                            &pa_discovery::host_for_id(hub.hub_id()),
                        )
                    })
                    .transpose()?;
                if let Some(identity) = &tls {
                    // Pairing QR codes carry the fingerprint to pin.
                    hub.pairing()
                        .set_fingerprint(identity.fingerprint().to_string());
                }
                hub.set_name(&server_name);
                // SRV-022: the owner put this server into a family, in the
                // config or from an app (SRV-025).
                let family = family_admin::FamilyControl::open(
                    &hub,
                    &auth,
                    tls.as_ref().map(tls::TlsIdentity::fingerprint),
                    tls.is_some(),
                    &family_config,
                );
                let media = media.with_server_id(hub.hub_id());
                let jobs = jobs::Jobs::open(&path, &media, &activity, &events)?;
                let anidb = anidb::AnidbControl::open(
                    hub.pairing().secrets(),
                    &anidb_config,
                    tls.is_some(),
                );
                // First of all users of FFmpeg: the scanner's file analysis
                // (durations, tracks, HDR) takes the same libraries.
                match trickplay::load_ffmpeg(&trickplay_config, &transcode_config) {
                    Ok(f) => tracing::info!(from = f.origin(), "media analysis: FFmpeg ready"),
                    Err(e) => tracing::warn!(
                        error = %e,
                        "media analysis: no FFmpeg, files get no duration, tracks or HDR"
                    ),
                }
                let previews = trickplay::Previews::open(
                    &trickplay_config,
                    &transcode_config,
                    &data_dir,
                    library.clone(),
                    media.clone(),
                )?;
                previews.register(&jobs);
                // SRV-015: admission by free space, the monitor, cleanup.
                let storage = storage::Storage::open(
                    &path,
                    &storage_config,
                    std::sync::Arc::new(pa_storage::SystemFs),
                    jobs.queue(),
                    &events,
                )?;
                // SRV-016: Twitch sign-in, live monitor and recordings.
                let twitch = twitch::TwitchControl::open(twitch::TwitchDeps {
                    config: &twitch_config,
                    data_dir: &data_dir,
                    library_path: &path,
                    library: library.clone(),
                    secrets: hub.pairing().secrets(),
                    queue: jobs.queue().clone(),
                    storage: storage.manager().clone(),
                    trickplay: &trickplay_config,
                    transcode: &transcode_config,
                });
                Ok::<_, Error>((
                    library, media, hub, auth, jobs, tls, family, anidb, previews, storage, twitch,
                ))
            })
            .await
            .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()))?
        };
        tracing::info!(
            db = %path.display(),
            schema = pa_library::latest_version(),
            "library database ready"
        );
        tracing::info!(hub = hub.hub_id(), path = sync::PATH, "sync hub ready");
        match &tls {
            Some(identity) => tracing::info!(
                fingerprint = %identity.fingerprint(),
                cert = %identity.cert_path().display(),
                "TLS ready"
            ),
            None => tracing::warn!("TLS is off: serving plain HTTP"),
        }
        // One shared `activity` (made above): the scan jobs hold their guards
        // in the same instance `/api/v1/system/activity` reads.
        let libraries = libraries::Libraries::new(
            &media,
            library.clone(),
            activity.clone(),
            config,
            &data_dir.join("cache"),
            anidb.clone(),
        );
        // LIB-030: every repair of the library database is followed by the
        // library connection and the sync hub; a repair on open is followed
        // here, before anyone is served.
        {
            let follower = repair_follower(library.clone(), hub.clone(), media.catalog().clone());
            let libraries = libraries.clone();
            tokio::task::spawn_blocking(move || libraries.follow_repairs(follower))
                .await
                .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()));
        }
        // Transcoding (SRV-008): working files in the cache, emptied now.
        let transcoder = transcode::Transcoder::new(
            config.transcode.clone(),
            data_dir.join("cache").join("transcode"),
            activity.clone(),
        );
        // Optimized copies for download (SRV-012): jobs of the queue, files
        // in `optimized/` of the data directory.
        let optimizer = transcode::optimize::Optimizer::new(
            &config.transcode,
            data_dir.join("optimized"),
            transcoder.clone(),
            library.clone(),
            media.clone(),
            activity.clone(),
        );
        optimizer.register(&jobs);
        // SRV-013: remote access over iroh, when the owner turned it on;
        // our relay (`relay = "kinolune-plus"`) at its configured address.
        let remote = remote::RemoteControl::open(
            &config.remote,
            data_dir,
            hub.pairing().secrets(),
            Box::new(remote::ConfiguredPlusRelay(
                config.remote.plus_relay_url.clone(),
            )),
            config.clients == net::Clients::Any,
        );
        remote.apply().await;
        let bound = listener.local_addr().map_err(|source| Error::Io {
            context: "local address".to_owned(),
            source,
        })?;
        let door = match &config.auth.system_door {
            Some(path) => {
                let guest = config.auth.system_door_user.as_deref();
                Some(
                    system::Door::open(path, guest.unwrap_or("alpha-admin")).map_err(|source| {
                        Error::Io {
                            context: format!("the door of the system {}", path.display()),
                            source,
                        }
                    })?,
                )
            }
            None => None,
        };
        let account =
            account::Account::new(&config.account, media.catalog().clone(), hub.pairing());
        let web = web::Web::new(config, name.clone(), hub.hub_id(), tls.is_some(), bound);
        let joins = join::JoinDesk::new(&hub, &name, &events);
        Ok(Self {
            name,
            night: night_update::NightUpdater::new(data_dir),
            web,
            joins,
            remote,
            compat: compat::CompatWatch::new(&config.updates),
            account,
            install_count: install_count::InstallCount::open(&config.stats, data_dir),
            os_updater: os_update::OsUpdater::new(config.updates.os_agent.clone()),
            board: system_notices::Board::default(),
            door,
            anidb,
            previews,
            storage,
            twitch,
            transcoder,
            optimizer,
            listener,
            library,
            media,
            hub,
            activity,
            auth,
            jobs,
            events,
            tls,
            discovery: config.discovery.clone(),
            clients: config.clients,
            mdns: MdnsConfig::default(),
            config_libraries: config.libraries.clone(),
            libraries,
            family,
            family_discover: config.family.discover,
            discs: Arc::new(DiscShelf::new(Arc::new(SystemDrives::new()))),
        })
    }

    /// How apps reach this server over iroh (SRV-013); `None` while remote
    /// access is off or could not start.
    #[must_use]
    pub fn remote(&self) -> Option<api::RemoteHealth> {
        self.remote.current()
    }

    pub(crate) fn web(&self) -> &web::Web {
        &self.web
    }

    pub(crate) fn remote_control(&self) -> &remote::RemoteControl {
        &self.remote
    }

    /// Replaces the mDNS settings of the announcement (tests: loopback and
    /// a private port). With [`Interfaces::LoopbackOnly`] the server is
    /// announced even when it listens on loopback.
    pub fn with_mdns(mut self, mdns: MdnsConfig) -> Self {
        self.mdns = mdns;
        self
    }

    /// Replaces the disc drives of this machine (tests: a virtual drive).
    #[must_use]
    pub fn with_drives(mut self, drives: Arc<dyn DiscDrives>) -> Self {
        self.discs = Arc::new(DiscShelf::new(drives));
        self
    }

    /// The discs in the drives (PLAY-020).
    pub fn discs(&self) -> &Arc<DiscShelf> {
        &self.discs
    }

    /// Stable server id (TXT `id`), the same as the sync hub id.
    pub fn server_id(&self) -> &str {
        self.hub.hub_id()
    }

    /// Fingerprint of the TLS certificate (TXT `fp`); `None` with TLS off.
    pub fn fingerprint(&self) -> Option<Fingerprint> {
        self.tls.as_ref().map(tls::TlsIdentity::fingerprint)
    }

    /// Actual address (useful with port 0).
    pub fn local_addr(&self) -> Result<SocketAddr, Error> {
        self.listener.local_addr().map_err(|source| Error::Io {
            context: "local address".to_owned(),
            source,
        })
    }

    /// The library database.
    pub fn library(&self) -> &Library {
        &self.library
    }

    /// The library views and the image cache of the Media API (SRV-006).
    pub fn media(&self) -> &media::Media {
        &self.media
    }

    /// Libraries: scans, watcher, metadata worker (SRV-005).
    pub fn libraries(&self) -> &libraries::Libraries {
        &self.libraries
    }

    /// The sync hub.
    pub fn hub(&self) -> &sync::Hub {
        &self.hub
    }

    /// Running work that a reboot must not interrupt (SRV-019): streams,
    /// recordings and scans hold a guard from [`activity::Activity::begin`].
    pub fn activity(&self) -> &activity::Activity {
        &self.activity
    }

    /// Accounts and tokens.
    pub fn auth(&self) -> &auth::Auth {
        &self.auth
    }

    /// The job queue (SRV-011).
    pub fn jobs(&self) -> &jobs::Jobs {
        &self.jobs
    }

    /// The live event bus behind `/api/v1/events` (SRV-011).
    pub fn events(&self) -> &events::Events {
        &self.events
    }

    /// Optimized copies for download (SRV-012).
    pub fn optimizer(&self) -> &transcode::optimize::Optimizer {
        &self.optimizer
    }

    /// The server family (SRV-022, SRV-025).
    pub fn family(&self) -> &family_admin::FamilyControl {
        &self.family
    }

    /// Updates of Kinolune OS, where the server runs on it (DIST-035).
    pub fn os_updater(&self) -> &os_update::OsUpdater {
        &self.os_updater
    }

    /// New devices that ask to join the family (SUB-044).
    pub fn joins(&self) -> &join::JoinDesk {
        &self.joins
    }

    /// What Kinolune OS tells its owner (DIST-073).
    pub(crate) fn board(&self) -> &system_notices::Board {
        &self.board
    }

    /// Compatibility with the current apps (PKG-001): the last check.
    pub fn compat(&self) -> &compat::CompatWatch {
        &self.compat
    }

    /// The name of this server, in one place (UI-086).
    pub(crate) fn name(&self) -> &name::ServerName {
        &self.name
    }

    /// The nightly update of the server itself (SRV-035).
    pub(crate) fn night(&self) -> &night_update::NightUpdater {
        &self.night
    }

    /// The anonymous count of installs (SUB-030).
    /// The account of the server (SUB-044).
    pub fn account(&self) -> &account::Account {
        &self.account
    }

    pub fn install_count(&self) -> &install_count::InstallCount {
        &self.install_count
    }

    /// AniDB with the owner's account (SRV-024).
    pub fn anidb(&self) -> &anidb::AnidbControl {
        &self.anidb
    }

    /// Trickplay previews (SRV-024).
    pub fn previews(&self) -> &trickplay::Previews {
        &self.previews
    }

    /// Storage targets, quotas, retention and the trash (SRV-015).
    pub fn storage(&self) -> &storage::Storage {
        &self.storage
    }

    /// Twitch sign-in, live monitor and recordings (SRV-016).
    pub fn twitch(&self) -> &twitch::TwitchControl {
        &self.twitch
    }

    /// The transcode manager (SRV-008).
    pub fn transcoder(&self) -> &transcode::Transcoder {
        &self.transcoder
    }

    /// Starts the mDNS announcement unless it is off or pointless (loopback
    /// address). Failures are logged, not fatal: the server is still
    /// reachable by address.
    async fn announce(&self, addr: SocketAddr) -> Option<announce::Announcer> {
        if !self.discovery.enabled {
            tracing::info!("mDNS announcement is off");
            return None;
        }
        if self.clients == net::Clients::Local {
            tracing::info!("not announcing on mDNS: clients = \"local\"");
            return None;
        }
        if addr.ip().is_loopback() && self.mdns.interfaces != Interfaces::LoopbackOnly {
            tracing::info!(%addr, "not announcing on mDNS: listening on loopback only");
            return None;
        }
        let name = self.name.get();
        let id = self.server_id().to_owned();
        let fingerprint = self.fingerprint();
        let mdns = self.mdns.clone();
        let needs_setup = !self.auth.has_admin();
        let family = self.hub.family().map(|m| m.key().id());
        let started = tokio::task::spawn_blocking(move || {
            announce::Announcer::start(
                &mdns,
                &name,
                &id,
                addr.port(),
                fingerprint,
                needs_setup,
                family,
            )
        })
        .await
        .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()));
        match started {
            Ok(announcer) => {
                tracing::info!(service = announcer.fullname(), "announced on mDNS");
                Some(announcer)
            }
            Err(e) => {
                tracing::warn!(error = %e, "mDNS announcement failed");
                None
            }
        }
    }

    /// Serves until `shutdown` resolves, then waits for in-flight requests,
    /// withdraws the mDNS announcement, closes sync connections and
    /// checkpoints the databases.
    pub async fn run(
        self,
        shutdown: impl Future<Output = ()> + Send + 'static,
    ) -> Result<(), Error> {
        let addr = self.local_addr()?;
        let announcer = self.announce(addr).await.map(std::sync::Arc::new);
        self.web.set_announced(announcer.is_some());
        // SRV-021: once the first administrator exists, the announcement
        // stops saying "not set up" (apps offer "add" instead of "set up").
        let setup_watch = announcer
            .as_ref()
            .filter(|a| a.needs_setup())
            .map(|announcer| {
                let announcer = std::sync::Arc::clone(announcer);
                let auth = self.auth.clone();
                tokio::spawn(async move {
                    let mut tick = tokio::time::interval(Duration::from_millis(500));
                    while !auth.has_admin() {
                        tick.tick().await;
                    }
                    let updated =
                        tokio::task::spawn_blocking(move || announcer.set_needs_setup(false)).await;
                    match updated {
                        Ok(Ok(())) => tracing::info!("mDNS: announced as set up"),
                        Ok(Err(e)) => tracing::warn!(error = %e, "mDNS update failed"),
                        Err(e) => tracing::warn!(error = %e, "mDNS update panicked"),
                    }
                })
            });
        // UI-086: the owner renamed the server.
        let rename_watch = {
            let mut names = self.name.changes();
            let announcer = announcer.clone();
            let hub = self.hub.clone();
            tokio::spawn(async move {
                while names.changed().await.is_ok() {
                    let name = names.borrow_and_update().clone();
                    let (announcer, hub) = (announcer.clone(), hub.clone());
                    let done = tokio::task::spawn_blocking(move || {
                        hub.set_name(&name);
                        announcer.map_or(Ok(()), |a| a.set_name(&name))
                    })
                    .await;
                    match done {
                        Ok(Ok(())) => {}
                        Ok(Err(e)) => tracing::warn!(error = %e, "mDNS: new name not announced"),
                        Err(e) => tracing::warn!(error = %e, "renaming panicked"),
                    }
                }
            })
        };
        // BUG-788: so did somebody with the computer itself.
        let host_watch = {
            let name = self.name.clone();
            tokio::spawn(async move {
                loop {
                    tokio::time::sleep(std::time::Duration::from_secs(20)).await;
                    let name = name.clone();
                    let _ = tokio::task::spawn_blocking(move || name.follow_host()).await;
                }
            })
        };
        // SRV-023: tell the administrators about other new servers on the
        // LAN; a fresh server may tell the push relay (Kinolune+, off).
        let new_servers = if announcer.is_some() && self.discovery.watch_new_servers {
            let mdns = self.mdns.clone();
            let id = self.server_id().to_owned();
            let events = self.events.clone();
            let auth = self.auth.clone();
            match tokio::task::spawn_blocking(move || {
                notice::NewServers::start(&mdns, &id, events, auth)
            })
            .await
            .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()))
            {
                Ok(watch) => Some(watch),
                Err(e) => {
                    tracing::warn!(error = %e, "cannot watch the LAN for new servers");
                    None
                }
            }
        } else {
            None
        };
        // SUB-044: new devices of the same people. The pairing goes over
        // TLS on this port.
        let new_devices = if announcer.is_some() && self.tls.is_some() {
            let (joins, mdns) = (self.joins.clone(), self.mdns.clone());
            tokio::task::spawn_blocking(move || joins.watch(&mdns, addr.port()))
                .await
                .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()))
                .inspect_err(|e| tracing::warn!(error = %e, "cannot watch the LAN for new devices"))
                .ok()
        } else {
            None
        };
        if let Some(url) = self
            .discovery
            .push_relay
            .clone()
            .filter(|u| !u.trim().is_empty())
            && !self.auth.has_admin()
        {
            tokio::task::spawn_blocking(move || notice::announce_to_relay(&url));
        }
        let scheme = if self.tls.is_some() { "https" } else { "http" };
        tracing::info!(%addr, scheme, clients = ?self.clients, version = VERSION, "listening");
        if self.clients == net::Clients::Any {
            tracing::warn!("clients = \"any\": connections from the internet are accepted too");
        }
        let app = http::router(&self);
        // SRV-013: the same router over the iroh tunnel, stopped together
        // with the TCP side.
        let remote = self.remote.clone();
        let remote_tls = match &self.tls {
            Some(identity) => Some(identity.server_config()?),
            None => None,
        };
        let remote_recheck = remote.run(remote_tls, app.clone()).await;
        // Transcodes: pause the ones far ahead, stop idle ones (SRV-008).
        let housekeeping = self.transcoder.start_housekeeping();
        // Jobs run from now on; `playback.now` follows the sync hub.
        let driver = self.jobs.start();
        // SRV-015: pause jobs of targets short of space, tell the admins;
        // retention runs as the `cleanup` job.
        let storage_monitor = {
            let storage = self.storage.clone();
            tokio::task::spawn_blocking(move || storage.start_monitor())
                .await
                .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()))
        };
        let storage_cleanup = self.storage.schedule_cleanup(self.jobs.clone());
        let trash_purge = deletion::schedule_purge(self.libraries.clone());
        let playback = self.events.forward_playback(&self.hub);
        // PLAY-020: a disc put into the drive.
        discs::follow(&self.discs, &self.events);
        // Scans of the libraries manager (SRV-005) show on the event
        // stream as `scan.progress` and `library.updated` (SRV-011).
        let library_events = self.events.forward_libraries(&self.libraries);
        // SRV-032: what a person fixed in an app is taken here too: at the
        // start, when it comes, and after a scan that found its folder.
        let fixes = self.fingerprint().map(|pin| {
            let (hub, libraries) = (self.hub.clone(), self.libraries.clone());
            let mut scans = self.libraries.subscribe();
            let pin = pin.to_string();
            tokio::spawn(async move {
                let mut news = hub.fixes();
                loop {
                    news.mark_unchanged();
                    let (h, l, pin) = (hub.clone(), libraries.clone(), pin.clone());
                    let _ =
                        tokio::task::spawn_blocking(move || l.take_fixes(&h.fixes_of(&pin))).await;
                    loop {
                        tokio::select! {
                            more = news.changed() => {
                                if more.is_err() {
                                    return;
                                }
                                break;
                            }
                            scan = scans.recv() => match scan {
                                Ok(libraries::LibraryEvent::ScanDone { error: None, .. })
                                | Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => break,
                                Ok(_) => {}
                                Err(tokio::sync::broadcast::error::RecvError::Closed) => return,
                            }
                        }
                    }
                }
            })
        });
        // SRV-024: after every scan, previews for the new video files.
        let previews_after_scans = {
            let mut scans = self.libraries.subscribe();
            let previews = self.previews.clone();
            let jobs = self.jobs.clone();
            tokio::spawn(async move {
                loop {
                    match scans.recv().await {
                        Ok(libraries::LibraryEvent::ScanDone { error: None, .. }) => {
                            let (p, j) = (previews.clone(), jobs.clone());
                            let _ = tokio::task::spawn_blocking(move || p.queue_all(&j)).await;
                        }
                        Ok(_) | Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => {}
                        Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
                    }
                }
            })
        };
        // A device revoked by another family member loses its sessions too.
        let revocations = {
            let auth = self.auth.clone();
            let mut events = self.hub.pairing().events();
            tokio::spawn(async move {
                loop {
                    match events.recv().await {
                        Ok(pairing::FamilyEvent::Revoked(devices)) => {
                            for device in devices {
                                auth.revoke_device(device).await;
                            }
                        }
                        Ok(pairing::FamilyEvent::Changed)
                        | Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => {}
                        Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
                    }
                }
            })
        };
        // Libraries (SRV-005): the config folders become sources, one
        // incremental scan runs in the background (holding an activity
        // guard), then the watcher and the metadata worker follow them.
        {
            let libraries = self.libraries.clone();
            let config = self.config_libraries.clone();
            let media = self.media.clone();
            tokio::task::spawn_blocking(move || libraries.start(&config, &media));
        }
        // SRV-022: links to the other members of the server family.
        // SRV-022/SRV-025: links to the other members of the server
        // family, started again whenever the owner changes the family.
        let (family_stop, family_stopped) = tokio::sync::watch::channel(false);
        let family_links = tokio::spawn(family_admin::supervise(
            self.family.clone(),
            (self.family_discover && announcer.is_some())
                .then(|| (self.mdns.clone(), self.server_id().to_owned())),
            announcer.clone(),
            family_stopped,
        ));
        // SYNC-019: the journal forgets what nobody needs any more.
        tokio::spawn(self.hub.clone().compact_regularly());
        // SRV-016: the Twitch monitor starts when the server is signed in.
        {
            let twitch = self.twitch.clone();
            let libraries = self.libraries.clone();
            tokio::spawn(async move { twitch.start(libraries).await });
        }
        let hub = self.hub.clone();
        let events = self.events.clone();
        let twitch = self.twitch.clone();
        let remote_stopping = remote.clone();
        let shutdown = async move {
            shutdown.await;
            // Not awaited: the graceful shutdown must start now. The end of
            // `run` waits for it.
            tokio::spawn(async move { remote_stopping.close().await });
            twitch.stop();
            // WebSocket connections are not tracked by the graceful
            // shutdown of axum: close them ourselves.
            hub.close();
            events.close();
        };
        // DIST-048: the administration of Kinolune OS has an entrance of its
        // own. Ends with the server: it serves requests, not streams.
        let door = self.door.map(|door| {
            let app = system::router(app.clone(), &self.auth, &self.board);
            tokio::spawn(axum::serve(door, app.into_make_service()).into_future())
        });
        let served = match &self.tls {
            Some(identity) => {
                let config = identity.server_config()?;
                let (listener, plain, accept_task) = tls::TlsListener::start(
                    self.listener,
                    config,
                    self.clients,
                    conns::Connections::default(),
                )
                .map_err(|source| Error::Io {
                    context: "TLS listener".to_owned(),
                    source,
                })?;
                // SRV-026: the same port answers plain HTTP with the pages
                // that lead a browser to HTTPS.
                let (plain_stop, mut plain_stopped) = tokio::sync::watch::channel(false);
                let plain = tokio::spawn(
                    axum::serve(
                        plain,
                        http::plain_router(app.clone())
                            .into_make_service_with_connect_info::<http::PeerAddr>(),
                    )
                    .with_graceful_shutdown(async move {
                        let _ = plain_stopped.wait_for(|stop| *stop).await;
                    })
                    .into_future(),
                );
                let served = axum::serve(
                    listener,
                    app.into_make_service_with_connect_info::<http::PeerAddr>(),
                )
                .with_graceful_shutdown(async move {
                    shutdown.await;
                    plain_stop.send_replace(true);
                })
                .await;
                // The accept task owns the socket: close the port now.
                accept_task.abort();
                let _ = accept_task.await;
                let _ = plain.await;
                served
            }
            None => {
                axum::serve(
                    net::FilteredListener::new(self.listener, self.clients),
                    app.into_make_service_with_connect_info::<http::PeerAddr>(),
                )
                .with_graceful_shutdown(shutdown)
                .await
            }
        };
        if let Some(door) = door {
            door.abort();
            let _ = door.await;
        }
        remote_recheck.abort();
        remote.close().await;
        // The family links hold the announcer: stop them first.
        family_stop.send_replace(true);
        let _ = family_links.await;
        if let Some(watch) = setup_watch {
            watch.abort();
            let _ = watch.await;
        }
        rename_watch.abort();
        host_watch.abort();
        let _ = rename_watch.await;
        if let Some(new_devices) = new_devices {
            let _ = tokio::task::spawn_blocking(move || new_devices.stop()).await;
        }
        if let Some(new_servers) = new_servers {
            let _ = tokio::task::spawn_blocking(move || new_servers.stop()).await;
        }
        if let Some(announcer) = announcer.and_then(|a| std::sync::Arc::try_unwrap(a).ok()) {
            tokio::task::spawn_blocking(move || announcer.stop())
                .await
                .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()));
        }
        served.map_err(|source| Error::Io {
            context: "serve".to_owned(),
            source,
        })?;
        tracing::info!("stopped accepting connections");
        housekeeping.abort();
        self.transcoder.shutdown().await;
        revocations.abort();
        playback.abort();
        let discs = Arc::clone(&self.discs);
        // Not waited for: a disc may be spinning up.
        drop(tokio::task::spawn_blocking(move || discs.stop()));
        library_events.abort();
        previews_after_scans.abort();
        if let Some(fixes) = fixes {
            fixes.abort();
        }
        for task in [storage_cleanup, trash_purge].into_iter().flatten() {
            task.abort();
        }
        let _ = tokio::task::spawn_blocking(move || drop(storage_monitor)).await;
        {
            let libraries = self.libraries.clone();
            let _ = tokio::task::spawn_blocking(move || libraries.stop()).await;
        }
        // Running jobs stop at a checkpoint and resume on the next start.
        let jobs = self.jobs.clone();
        tokio::task::spawn_blocking(move || {
            jobs.shutdown(Duration::from_secs(10));
            drop(driver);
        })
        .await
        .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()));
        self.previews.close();
        self.hub.drain(Duration::from_secs(5)).await;
        self.auth.checkpoint().await;
        if let Err(e) = self.library.checkpoint().await {
            tracing::warn!(error = %e, "library checkpoint failed");
        }
        Ok(())
    }
}

/// Resolves on Ctrl-C or, on Unix, SIGTERM (systemd stop).
pub async fn shutdown_signal() {
    let ctrl_c = async {
        if let Err(e) = tokio::signal::ctrl_c().await {
            tracing::error!(error = %e, "cannot listen for Ctrl-C");
            std::future::pending::<()>().await;
        }
    };
    #[cfg(unix)]
    let terminate = async {
        use tokio::signal::unix::{SignalKind, signal};
        match signal(SignalKind::terminate()) {
            Ok(mut sig) => {
                sig.recv().await;
            }
            Err(e) => {
                tracing::error!(error = %e, "cannot listen for SIGTERM");
                std::future::pending::<()>().await;
            }
        }
    };
    #[cfg(not(unix))]
    let terminate = std::future::pending::<()>();

    tokio::select! {
        () = ctrl_c => tracing::info!(signal = "ctrl-c", "shutting down"),
        () = terminate => tracing::info!(signal = "sigterm", "shutting down"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// SYNC-020: the shared connection is never left inside a transaction.
    #[test]
    fn a_transaction_left_open_is_rolled_back() {
        let tmp = tempfile::tempdir().unwrap();
        let library = Library::open(&tmp.path().join("library.sqlite3")).unwrap();
        library.blocking(|conn| {
            conn.execute_batch(
                "SAVEPOINT s; UPDATE profiles SET name = 'lost' WHERE sync_id = 'default'",
            )
            .unwrap();
        });
        library.blocking(|conn| {
            assert!(conn.is_autocommit());
            let lost: i64 = conn
                .query_row(
                    "SELECT count(*) FROM profiles WHERE name = 'lost'",
                    [],
                    |r| r.get(0),
                )
                .unwrap();
            assert_eq!(lost, 0);
        });
    }
}
