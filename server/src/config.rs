// SPDX-License-Identifier: MPL-2.0
//! Server configuration: an optional TOML file, then `ALPHA_MEDIA_*`
//! environment variables on top.
//!
//! ```toml
//! listen = "0.0.0.0:8487"  # default: every interface…
//! clients = "lan"           # …but only home-network peers: "lan" (default),
//!                           # "local" (this machine) or "any" (internet too!)
//! data_dir = "/var/lib/alpha-media"
//!
//! [tls]
//! enabled = true            # false: plain HTTP (old TVs), explicit opt-out
//! cert = "/etc/alpha/cert.pem"  # optional, both or neither; default: a
//! key = "/etc/alpha/key.pem"    # self-signed pair in data_dir/tls
//!
//! [discovery]
//! enabled = true            # mDNS `_projectalpha._tcp` (not on loopback)
//! name = "Living room"      # default: host name
//!
//! [log]
//! format = "json"   # or "text"
//! filter = "info"   # tracing EnvFilter syntax
//!
//! [sync]
//! playback_ttl_secs = 600   # how long the hub remembers "now playing"
//! max_connections = 256     # devices connected to the sync hub at once
//! require_pairing = true    # only paired devices may sync (SYNC-005)
//!
//! [auth]
//! trust_loopback = false    # true: the server itself may administer
//!                           # without signing in (SRV-003)
//! # system_door, system_door_user, system_passwords: set by Kinolune OS,
//! # one sign-in for the computer and the films (DIST-048)
//!
//! [secrets]                 # BUG-044: key of the secrets file (token
//! key_file = "/run/secrets/kinolune-secrets-key"  # signing key, family
//!                           # keys) outside data_dir: a Docker secret or a
//!                           # file of root; default: next to the secrets
//! create_key_file = false   # true: make key_file when it is missing
//!
//! [folders]                 # SRV-005: where libraries may be created and
//! roots = ["/media", "/srv/media"]  # browsed through the API; default:
//!                           # the existing ones of /media, /mnt, /srv,
//!                           # /data, /Volumes and the home folder
//!
//! [metadata]                # SRV-005: recognition and provider metadata
//! enabled = true            # false: scan only, no provider requests
//! language = "ru-RU"        # TMDB language
//! tmdb_api_key = "…"        # optional: own key instead of the build's
//! anime_data_updates = true # anime-offline-database and Anime-Lists updates
//! title_translation = true  # Russian and Ukrainian titles nobody knows are
//!                           # translated on the server for the search; the
//!                           # models (13 MB a language) come from Mozilla
//! ed2k = true               # background ed2k hashes of local files
//! refresh_hours = 6         # how often stale/failed works are retried
//!
//! [updates]                 # PKG-001: compatibility with the current apps
//! compat_check = true       # read the app channel's signed releases.json
//!                           # from GitHub Pages (a plain GET of a public
//!                           # file) and show the advice in /health
//! channel = "stable"        # or "beta"
//! check_hours = 12          # how often
//! os_agent = "/run/alpha-updated/api.sock"  # DIST-035: updates of Kinolune
//!                           # OS from the app; nothing where it is absent
//!
//! [remote]                  # SRV-013: access from outside the home over
//! enabled = false           # iroh (node id in /health); without this line
//!                           # the owner switches it in the app, off till then
//! relay = "none"            # "none" (direct paths only), "builtin", the
//!                           # URL of your own relay, or "kinolune-plus"
//!                           # (our relay, needs Kinolune+). Without this
//!                           # line the owner chooses in the app; nobody
//!                           # chose: "kinolune-plus", used only once an app
//!                           # with Kinolune+ asked for it (SRV-029)
//! plus_relay_url = "https://…"  # our relay; default: `pa_endpoints`
//! port = 0                  # UDP port of direct paths; 0: any
//!
//! [remote.relay_server]     # optional relay built into the server
//! listen = "0.0.0.0:3340"   # open this TCP port on the router yourself
//! url = "http://media.example.net:3340"  # how apps reach it from outside
//!
//! [[libraries]]             # read-only through the API; more libraries
//! name = "Фильмы"           # can be added in the app (stored in the
//! path = "/media/movies"    # library database)
//! ```

use std::net::SocketAddr;
use std::path::{Path, PathBuf};

use pa_runtime::{Platform, PlatformDirs};
use serde::Deserialize;

use crate::Error;

/// Default port: 8487, unassigned by IANA (8475–8499 is free) and not used
/// by Jellyfin/Emby (8096, 8920), Plex (32400), Syncthing (8384), NAS admin
/// UIs (5000/5001, 8080) or the *arr apps, so they can run side by side.
/// ADR-0029.
pub const DEFAULT_PORT: u16 = 8487;

/// Default address: every IPv4 interface, so devices at home find the server
/// (owner decision 2026-11-25). Who may connect is [`Config::clients`]: by
/// default the home network only, never the internet.
pub const DEFAULT_LISTEN: &str = "0.0.0.0:8487";

/// Name of the app directory when `data_dir` is not set (platform data,
/// config and cache locations of `pa-runtime`).
pub const APP_DIR_NAME: &str = "kinolune-server";

/// Library database file inside the data directory.
pub const LIBRARY_FILE: &str = "library.sqlite3";

/// Environment variables that override the file.
pub const ENV_LISTEN: &str = "ALPHA_MEDIA_LISTEN";
/// See [`ENV_LISTEN`].
pub const ENV_DATA_DIR: &str = "ALPHA_MEDIA_DATA_DIR";
/// See [`ENV_LISTEN`].
pub const ENV_LOG_FORMAT: &str = "ALPHA_MEDIA_LOG_FORMAT";
/// See [`ENV_LISTEN`].
pub const ENV_LOG_FILTER: &str = "ALPHA_MEDIA_LOG";
/// See [`ENV_LISTEN`]: `on`/`off` for [`TlsConfig::enabled`].
pub const ENV_TLS: &str = "ALPHA_MEDIA_TLS";
/// See [`ENV_LISTEN`]: `local`, `lan` or `any` for [`Config::clients`].
pub const ENV_CLIENTS: &str = "ALPHA_MEDIA_CLIENTS";
/// See [`ENV_LISTEN`]: `on`/`off` for [`DiscoveryConfig::enabled`].
pub const ENV_MDNS: &str = "ALPHA_MEDIA_MDNS";
/// `[discovery] address`.
pub const ENV_ADDRESS: &str = "ALPHA_MEDIA_ADDRESS";
/// `[discovery] name`.
pub const ENV_NAME: &str = "ALPHA_MEDIA_NAME";
/// See [`ENV_LISTEN`]: folder roots for [`FoldersConfig::roots`], separated
/// like `PATH` (`:` on Unix, `;` on Windows).
pub const ENV_ROOTS: &str = "ALPHA_MEDIA_ROOTS";
/// See [`ENV_LISTEN`]: `on`/`off` for [`FoldersConfig::whole`].
pub const ENV_WHOLE_COMPUTER: &str = "ALPHA_MEDIA_WHOLE_COMPUTER";
/// See [`ENV_LISTEN`]: [`FoldersConfig::home`].
pub const ENV_HOME: &str = "ALPHA_MEDIA_HOME";
/// See [`ENV_LISTEN`]: `on`/`off` for [`FoldersConfig::container`].
pub const ENV_CONTAINER: &str = "ALPHA_MEDIA_CONTAINER";
/// `OLD=NEW` for [`FoldersConfig::moved`].
pub const ENV_MOVED: &str = "ALPHA_MEDIA_MOVED";
/// See [`ENV_LISTEN`]: `on`/`off` for [`FoldersConfig::read_only`].
pub const ENV_READ_ONLY: &str = "ALPHA_MEDIA_READ_ONLY";
/// Where the keeper listens that deletes films for the server (SRV-030).
pub const ENV_KEEPER: &str = "ALPHA_MEDIA_KEEPER";
/// See [`ENV_LISTEN`]: [`AuthConfig::system_door`] (DIST-048).
pub const ENV_SYSTEM_DOOR: &str = "ALPHA_MEDIA_SYSTEM_DOOR";
/// See [`ENV_LISTEN`]: [`AuthConfig::system_passwords`] (DIST-048).
pub const ENV_SYSTEM_PASSWORDS: &str = "ALPHA_MEDIA_SYSTEM_PASSWORDS";
/// See [`ENV_LISTEN`]: `on`/`off` for [`FoldersConfig::keep_files`].
pub const ENV_KEEP_FILES: &str = "ALPHA_MEDIA_KEEP_FILES";
/// See [`ENV_LISTEN`]: `on`/`off` for [`MetadataConfig::enabled`].
pub const ENV_METADATA: &str = "ALPHA_MEDIA_METADATA";
/// See [`ENV_LISTEN`]: [`MetadataConfig::tmdb_api_key`].
pub const ENV_TMDB_KEY: &str = "ALPHA_MEDIA_TMDB_KEY";
/// See [`ENV_LISTEN`]: [`FamilyConfig::key`] (SRV-022).
pub const ENV_FAMILY_KEY: &str = "ALPHA_MEDIA_FAMILY_KEY";
/// See [`ENV_LISTEN`]: [`TranscodeConfig::ffmpeg`].
pub const ENV_FFMPEG: &str = "ALPHA_MEDIA_FFMPEG";
/// See [`ENV_LISTEN`]: [`TranscodeConfig::enabled`] (`on` or `off`).
pub const ENV_TRANSCODE: &str = "ALPHA_MEDIA_TRANSCODE";
/// See [`ENV_LISTEN`]: [`UpdatesConfig::compat_check`] (`on` or `off`).
pub const ENV_COMPAT_CHECK: &str = "ALPHA_MEDIA_COMPAT_CHECK";
/// See [`ENV_LISTEN`]: [`StatsConfig::install_count`] (`on` or `off`).
pub const ENV_INSTALL_COUNT: &str = "ALPHA_MEDIA_INSTALL_COUNT";
/// See [`ENV_LISTEN`]: [`UpdatesConfig::os_agent`].
pub const ENV_OS_UPDATE_SOCKET: &str = "ALPHA_MEDIA_OS_UPDATE_SOCKET";
/// See [`ENV_LISTEN`]: [`TranscodeConfig::hwaccel`] (SRV-009).
pub const ENV_HWACCEL: &str = "ALPHA_MEDIA_HWACCEL";
/// See [`ENV_LISTEN`]: [`SecretsConfig::key_file`].
pub const ENV_SECRETS_KEY_FILE: &str = "ALPHA_MEDIA_SECRETS_KEY_FILE";
/// See [`ENV_LISTEN`]: [`SecretsConfig::create_key_file`] (`on` or `off`).
pub const ENV_SECRETS_KEY_CREATE: &str = "ALPHA_MEDIA_SECRETS_KEY_CREATE";
/// See [`ENV_LISTEN`]: [`TwitchConfig::client_id`].
pub const ENV_TWITCH_CLIENT_ID: &str = "ALPHA_MEDIA_TWITCH_CLIENT_ID";
/// See [`ENV_LISTEN`]: [`TwitchConfig::enabled`] (`on` or `off`).
pub const ENV_TWITCH: &str = "ALPHA_MEDIA_TWITCH";
/// See [`ENV_LISTEN`]: [`RemoteConfig::enabled`] (`on` or `off`).
pub const ENV_REMOTE: &str = "ALPHA_MEDIA_REMOTE";
/// Set by systemd for a unit with `LoadCredential=`: the key is taken from
/// [`CREDENTIAL_SECRETS_KEY`] in it when no key file is configured.
pub const ENV_CREDENTIALS_DIRECTORY: &str = "CREDENTIALS_DIRECTORY";
/// Name of the systemd credential with the secrets key
/// (`LoadCredential=secrets-key:/etc/kinolune-server/secrets.key`).
pub const CREDENTIAL_SECRETS_KEY: &str = "secrets-key";

/// Server configuration.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct Config {
    /// Address and port to listen on.
    pub listen: SocketAddr,
    /// Which client addresses are accepted: the home network by default
    /// ([`crate::net`]).
    pub clients: crate::net::Clients,
    /// State directory (library database, settings, cache). `None`: the
    /// platform default of `pa-runtime` for [`APP_DIR_NAME`].
    pub data_dir: Option<PathBuf>,
    /// Logging.
    pub log: LogConfig,
    /// Sync hub (`/api/v1/sync`).
    pub sync: SyncConfig,
    /// HTTPS.
    pub tls: TlsConfig,
    /// mDNS announcement.
    pub discovery: DiscoveryConfig,
    /// Accounts and sign-in.
    pub auth: AuthConfig,
    /// Library folders of this machine (`[[libraries]]`), scanned at start
    /// (SRV-006; the watcher and the metadata worker are SRV-005).
    pub libraries: Vec<LibraryConfig>,
    /// Folders the API may create libraries in and browse (SRV-005).
    pub folders: FoldersConfig,
    /// Recognition and provider metadata on the server (SRV-005).
    pub metadata: MetadataConfig,
    /// Family of equal servers (SRV-022): shared key and peers.
    pub family: FamilyConfig,
    /// FFmpeg transcoding (SRV-008).
    pub transcode: TranscodeConfig,
    /// AniDB UDP with the owner's account (SRV-024).
    pub anidb: AnidbConfig,
    /// Trickplay previews made ahead on the server (SRV-024).
    pub trickplay: TrickplayConfig,
    /// Where the key of the secrets file comes from (BUG-044).
    pub secrets: SecretsConfig,
    /// Storage targets, quotas and retention (SRV-015).
    pub storage: StorageConfig,
    /// Twitch jobs: sign-in, live monitor, recordings (SRV-016).
    pub twitch: TwitchConfig,
    /// Compatibility with the current apps by `releases.json` (PKG-001).
    pub updates: UpdatesConfig,
    /// The anonymous count of installs (SUB-030).
    pub stats: StatsConfig,
    /// The Kinolune account of the owner (SUB-044).
    pub account: AccountConfig,
    /// Access from outside the home over iroh (SRV-013).
    pub remote: RemoteConfig,
}

/// The anonymous count of installs (`[stats]`, SUB-030, ADR-0228 §5).
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct StatsConfig {
    /// `false`: this server is never counted and the web page does not ask.
    /// `true` (the default): counted once the administrator was told.
    pub install_count: bool,
    /// Address of our backend. The default comes from the build
    /// (`KINOLUNE_ACCOUNT_URL`); empty: no count.
    pub url: String,
}

impl Default for StatsConfig {
    fn default() -> Self {
        Self {
            install_count: true,
            url: option_env!("KINOLUNE_ACCOUNT_URL")
                .unwrap_or_default()
                .to_owned(),
        }
    }
}

/// Signing the server in to a Kinolune account (`[account]`, SUB-044).
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct AccountConfig {
    /// Address of our backend. The default comes from the build
    /// (`KINOLUNE_ACCOUNT_URL`); empty: the server has no sign-in.
    pub url: String,
}

impl Default for AccountConfig {
    fn default() -> Self {
        Self {
            url: option_env!("KINOLUNE_ACCOUNT_URL")
                .unwrap_or_default()
                .to_owned(),
        }
    }
}

/// Access from outside the home over iroh (`[remote]`, SRV-013,
/// ADR-NNNN). What is written here (or in [`ENV_REMOTE`]) wins and cannot be
/// changed from an app; what is not written the owner chooses in the app
/// (SRV-029, [`crate::remote`]). Nobody chose: the server stays reachable
/// from the home network only.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct RemoteConfig {
    /// `None`: not written, the owner decides in the app.
    pub enabled: Option<bool>,
    /// `None`: not written. `none` (direct paths only), `builtin`
    /// ([`Self::relay_server`]), the URL of the owner's own relay, or
    /// `kinolune-plus` (our relay, [`Self::plus_relay_url`]: it lets this
    /// server in while a Kinolune+ subscriber's app has granted its node
    /// id). No third party's public relays and no third-party address
    /// lookup (ADR-NNNN).
    pub relay: Option<String>,
    /// Our relay's address for `relay = "kinolune-plus"` (SUB-011); empty:
    /// none known, `kinolune-plus` runs as `none`.
    pub plus_relay_url: String,
    /// Direct UDP paths (hole punching). Off: relay only.
    pub direct: bool,
    /// UDP port of direct paths; 0: any free port.
    pub port: u16,
    /// The relay built into the server.
    pub relay_server: Option<RelayServerConfig>,
}

impl Default for RemoteConfig {
    fn default() -> Self {
        Self {
            enabled: None,
            relay: None,
            plus_relay_url: DEFAULT_PLUS_RELAY_URL.to_owned(),
            direct: true,
            port: 0,
            relay_server: None,
        }
    }
}

/// Our relay (SUB-011, Kinolune+), the default of
/// [`RemoteConfig::plus_relay_url`].
pub const DEFAULT_PLUS_RELAY_URL: &str = pa_endpoints::RELAY_DEFAULTS[0];

/// `[remote.relay_server]`: the relay built into the server.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct RelayServerConfig {
    /// TCP address it listens on (plain HTTP: the relayed traffic is
    /// end-to-end encrypted QUIC).
    pub listen: SocketAddr,
    /// How apps reach it from outside the home; default
    /// `http://<listen address>` (only useful at home and in tests).
    pub url: Option<String>,
}

/// Twitch on the server (`[twitch]`, SRV-016, full builds with the
/// `twitch` feature). The owner signs in from the admin
/// (`POST /api/v1/twitch/login`, Device Code Flow); the tokens are kept in
/// the encrypted secrets file, never here.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct TwitchConfig {
    /// Monitor and record at all.
    pub enabled: bool,
    /// Public Twitch application id (no secret exists). `None`: the id the
    /// release build was made with (`KINOLUNE_TWITCH_CLIENT_ID`), if any.
    pub client_id: Option<String>,
    /// Folder of the recordings (storage target `twitch_live`, kind
    /// `recordings`), used when the target does not exist yet. `None`:
    /// `<data_dir>/twitch/recordings`.
    pub recordings_dir: Option<PathBuf>,
}

impl Default for TwitchConfig {
    fn default() -> Self {
        Self {
            enabled: true,
            client_id: None,
            recordings_dir: None,
        }
    }
}

impl TwitchConfig {
    /// The application id in use: the config, else the build's.
    pub fn client_id(&self) -> Option<String> {
        self.client_id
            .clone()
            .or_else(|| option_env!("KINOLUNE_TWITCH_CLIENT_ID").map(str::to_owned))
            .map(|c| c.trim().to_owned())
            .filter(|c| !c.is_empty())
    }
}

/// Compatibility check against the app releases (`[updates]`, PKG-001,
/// ADR-0212).
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct UpdatesConfig {
    /// Read the channel's signed `releases.json` from GitHub Pages: a plain
    /// `GET` of a public file, nothing about the server is sent.
    pub compat_check: bool,
    /// Whose apps the server compares itself with: `stable`, `beta` or
    /// `auto`, the stable ones and, while there are none, the beta ones.
    pub channel: String,
    /// Hours between two checks (at least one).
    pub check_hours: u64,
    /// Another manifest URL (a mirror); the signature is read next to it.
    pub manifest_url: Option<String>,
    /// Socket of the update agent of Kinolune OS (DIST-035). Where there is
    /// none, the server offers no updates of the system.
    pub os_agent: PathBuf,
}

impl Default for UpdatesConfig {
    fn default() -> Self {
        Self {
            compat_check: true,
            channel: "auto".to_owned(),
            check_hours: 12,
            manifest_url: None,
            os_agent: PathBuf::from(crate::os_update::DEFAULT_SOCKET),
        }
    }
}

/// Storage of the server (`[storage]`, SRV-015): targets jobs write to,
/// their quota and free-space reserve, the monitor and the cleanup.
/// Targets can also be added from an app (`PUT /api/v1/storage/targets/{id}`);
/// the ones here are applied at every start and win over the API.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct StorageConfig {
    /// How often free space is checked, seconds. Jobs of a target below
    /// its reserve are paused and the administrators get `storage.alert`.
    pub monitor_secs: u64,
    /// How often retention runs (the `cleanup` job), hours; also once at
    /// start. `0`: only on request.
    pub cleanup_hours: u64,
    /// Targets (`[[storage.targets]]`).
    pub targets: Vec<StorageTargetConfig>,
}

impl Default for StorageConfig {
    fn default() -> Self {
        Self {
            monitor_secs: 60,
            cleanup_hours: 6,
            targets: Vec::new(),
        }
    }
}

/// One storage target (`[[storage.targets]]`).
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct StorageTargetConfig {
    /// `[a-z0-9_-]+`; jobs refer to it.
    pub id: String,
    /// `library`, `downloads`, `recordings` or `transcode_cache`.
    pub kind: String,
    /// Absolute path of the folder (one volume).
    pub path: PathBuf,
    /// At most this many GiB of kept files.
    #[serde(default)]
    pub quota_gb: Option<u64>,
    /// At most this share of the volume, percent.
    #[serde(default)]
    pub quota_percent: Option<u8>,
    /// Keep at least this many GiB free.
    #[serde(default)]
    pub reserve_gb: Option<u64>,
    /// Keep at least this share of the volume free, percent.
    #[serde(default)]
    pub reserve_percent: Option<u8>,
}

/// Key of the server's secrets file (`[secrets]`, BUG-044).
#[derive(Debug, Clone, Default, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct SecretsConfig {
    /// A file with the key, outside the data directory: a Docker secret
    /// (`/run/secrets/…`), a systemd credential, a file of root. Read only;
    /// 64 hex digits (`openssl rand -hex 32`), 32 raw bytes or a passphrase
    /// of at least 32 characters. `None`: a random key next to the secrets,
    /// mixed with `/etc/machine-id` (a copy of the data directory alone then
    /// opens the secrets where there is no machine id, e.g. in Docker). A
    /// store with the key next to it moves to the key file on first start.
    pub key_file: Option<PathBuf>,
    /// Make `key_file` with a random key when it does not exist yet, readable
    /// by the server user only (Docker Compose: a volume of its own apart
    /// from the data volume, so `docker compose up` stays one command). A
    /// missing key file is an error otherwise. A new key never opens secrets
    /// made with another one: the server refuses to start instead.
    pub create_key_file: bool,
}

/// AniDB UDP (`[anidb]`, SRV-024). The account itself is set from an app
/// or `PUT /api/v1/anidb` and kept in the encrypted secrets file, never
/// here.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct AnidbConfig {
    /// AniDB's UDP API, `host:port`.
    pub server: String,
    /// Local UDP port; AniDB asks clients to keep the same one (NAT
    /// mappings). `0`: any free port.
    pub local_port: u16,
    /// Files asked per run at most (four seconds each).
    pub max_files: usize,
}

impl Default for AnidbConfig {
    fn default() -> Self {
        Self {
            server: pa_catalog::pa_metadata::anidb::udp::DEFAULT_SERVER.to_owned(),
            local_port: 0,
            max_files: 200,
        }
    }
}

/// Trickplay previews (`[trickplay]`, SRV-024).
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct TrickplayConfig {
    /// Make previews of video files after scans, as a background job.
    /// Previews next to the media (BIF, Jellyfin) are served either way.
    pub enabled: bool,
    /// Folder with the FFmpeg shared libraries (libavformat, libavcodec,
    /// libswscale, libavutil; LGPL). Unset: `$PA_FFMPEG_LIB_DIR`, then
    /// `lib/` next to the transcode FFmpeg (our build, Docker image), then
    /// the system loader.
    pub ffmpeg_lib_dir: Option<PathBuf>,
    /// Size limit of the preview cache, GiB.
    pub cache_gb: u64,
}

impl Default for TrickplayConfig {
    fn default() -> Self {
        Self {
            enabled: true,
            ffmpeg_lib_dir: None,
            cache_gb: 20,
        }
    }
}

/// FFmpeg transcoding (`[transcode]`, SRV-008).
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct TranscodeConfig {
    /// Transcode for clients that cannot play a file directly. Off: every
    /// client gets the file as it is (direct play).
    pub enabled: bool,
    /// The `ffmpeg` program. Unset: next to the server binary, then
    /// `/usr/lib/kinolune-server/ffmpeg` (our LGPL build, Docker image),
    /// then `ffmpeg` on `PATH`. A `lib/` folder next to it is put on
    /// `LD_LIBRARY_PATH`.
    pub ffmpeg: Option<PathBuf>,
    /// The `ffprobe` program. Unset: next to `ffmpeg`.
    pub ffprobe: Option<PathBuf>,
    /// FFmpeg processes running at once; more viewers wait for a free one.
    pub max_transcodes: usize,
    /// Seconds without requests after which a transcode stops.
    pub idle_secs: u64,
    /// Largest total size of optimized copies for download (SRV-012),
    /// GiB: the least recently used copies go first to make room.
    pub optimized_quota_gb: u64,
    /// Optimized copies nobody asked for in this many days are removed.
    pub optimized_keep_days: u64,
    /// Hardware encoding (SRV-009): `auto` (the first method whose test
    /// run passes), `none` (software only), or one of `nvenc`, `qsv`,
    /// `vaapi`, `videotoolbox`, `amf`, `rkmpp`, `v4l2m2m`.
    pub hwaccel: crate::transcode::hwaccel::HwMode,
    /// Render node for VA-API and QSV. Unset: every `/dev/dri/renderD*`
    /// in turn.
    pub hwaccel_device: Option<PathBuf>,
    /// Tone-map HDR to SDR when a transcode makes H.264 of it.
    pub tonemap: bool,
}

impl Default for TranscodeConfig {
    fn default() -> Self {
        Self {
            enabled: true,
            ffmpeg: None,
            ffprobe: None,
            max_transcodes: 2,
            idle_secs: 60,
            optimized_quota_gb: 50,
            optimized_keep_days: 30,
            hwaccel: crate::transcode::hwaccel::HwMode::Auto,
            hwaccel_device: None,
            tonemap: true,
        }
    }
}

/// Family of equal servers (`[family]`, SRV-022, ADR-0193): servers with the
/// same key sync user state and accounts with each other, no leader.
#[derive(Clone, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct FamilyConfig {
    /// The shared secret of the family, the same on every member (at least
    /// 16 characters; e.g. `openssl rand -hex 32`). `None`: this server is
    /// in no family and talks to no other server.
    pub key: Option<String>,
    /// Addresses (`host:port`) of other members to connect to, for
    /// networks without mDNS.
    pub peers: Vec<String>,
    /// Find members on the LAN by mDNS (TXT `fam`).
    pub discover: bool,
}

impl Default for FamilyConfig {
    fn default() -> Self {
        Self {
            key: None,
            peers: Vec::new(),
            discover: true,
        }
    }
}

impl std::fmt::Debug for FamilyConfig {
    // The key never goes into logs.
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("FamilyConfig")
            .field("key", &self.key.as_ref().map(|_| "<set>"))
            .field("peers", &self.peers)
            .field("discover", &self.discover)
            .finish()
    }
}

/// Folders the API may reach (`[folders]`, SRV-005).
#[derive(Debug, Clone, Default, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct FoldersConfig {
    /// Absolute folders under which libraries may be created and folders
    /// listed (`GET /api/v1/folders`). Empty: the existing ones of
    /// [`DEFAULT_ROOTS`](crate::libraries::DEFAULT_ROOTS) and the home
    /// folder. The folders of `[[libraries]]` are always allowed too.
    pub roots: Vec<PathBuf>,
    /// `roots` are the folders of the whole computer, mounted into a
    /// container one by one (SRV-028): the picker shows them as `/`. They
    /// were not named by the owner, so folders of the system and hidden
    /// ones are refused as they are without `roots`; only a root that is
    /// such a folder itself (`/var/films`) was. `/` among the roots: the
    /// real disk, and the others beside it.
    pub whole: bool,
    /// Home folder of whoever installed the server: the picker begins there
    /// (the server's own home is its data).
    pub home: Option<PathBuf>,
    /// The server and the programs it starts change files only in its own
    /// data, the folder of its key, `[[storage.targets]]`, `[twitch]
    /// recordings_dir` and the temporary folders ([`crate::landlock`]).
    /// Set by the installer.
    pub read_only: bool,
    /// The owner deletes films of the libraries from the app without setting
    /// anything up (SRV-030, [`crate::deletion`]). `true` forbids it: the
    /// server then changes no file of the libraries.
    pub keep_files: bool,
    /// A folder whose place changed for the server, not for the person: the
    /// container had it as `/media`, now it has its real path (SRV-033).
    /// Libraries follow it ([`crate::libraries::Libraries::start`]).
    #[serde(skip)]
    pub moved: Option<(PathBuf, PathBuf)>,
    /// The server runs in our image: without `roots` it offers the folders
    /// the container was given ([`crate::places::mounted`]) instead of the
    /// disk of the container. Set by the image.
    #[serde(skip)]
    pub container: bool,
}

/// Recognition and provider metadata (`[metadata]`, SRV-005).
#[derive(Clone, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct MetadataConfig {
    /// Ask providers (TMDB, AniList, Shikimori, TVmaze, …) for the works the
    /// scans recognize. Off: files are still scanned and grouped by name.
    pub enabled: bool,
    /// Metadata language (TMDB `language`).
    pub language: String,
    /// The administrator's TMDB key instead of the build's.
    pub tmdb_api_key: Option<String>,
    /// TheTVDB key and PIN.
    pub tvdb_api_key: Option<String>,
    /// See [`tvdb_api_key`](Self::tvdb_api_key).
    pub tvdb_pin: Option<String>,
    /// Personal Fanart.tv key.
    pub fanart_api_key: Option<String>,
    /// Download updates of the anime databases (anime-offline-database,
    /// Anime-Lists) at most once a day.
    pub anime_data_updates: bool,
    /// Translate Russian and Ukrainian titles no database knows to English
    /// for the search, on the server itself (META-041). The model of a
    /// language is downloaded when a title first needs it.
    pub title_translation: bool,
    /// Compute ed2k hashes of local files in the background (AniDB).
    pub ed2k: bool,
    /// Hours between background metadata runs (stale and failed works).
    pub refresh_hours: u64,
}

impl Default for MetadataConfig {
    fn default() -> Self {
        Self {
            enabled: true,
            language: "ru-RU".to_owned(),
            tmdb_api_key: None,
            tvdb_api_key: None,
            tvdb_pin: None,
            fanart_api_key: None,
            anime_data_updates: true,
            title_translation: true,
            ed2k: true,
            refresh_hours: 6,
        }
    }
}

impl std::fmt::Debug for MetadataConfig {
    // Keys stay out of logs.
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("MetadataConfig")
            .field("enabled", &self.enabled)
            .field("language", &self.language)
            .field("tmdb_api_key", &self.tmdb_api_key.as_ref().map(|_| "…"))
            .field("tvdb_api_key", &self.tvdb_api_key.as_ref().map(|_| "…"))
            .field("fanart_api_key", &self.fanart_api_key.as_ref().map(|_| "…"))
            .field("anime_data_updates", &self.anime_data_updates)
            .field("title_translation", &self.title_translation)
            .field("ed2k", &self.ed2k)
            .field("refresh_hours", &self.refresh_hours)
            .finish_non_exhaustive()
    }
}

/// A library folder of the server (`[[libraries]]`).
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct LibraryConfig {
    /// Name shown in the apps.
    pub name: String,
    /// Absolute path of the folder.
    pub path: PathBuf,
}

/// Accounts and sign-in (SRV-003).
#[derive(Debug, Clone, Default, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct AuthConfig {
    /// Requests from the server itself (loopback) may administer without
    /// signing in. Off by default: loopback is trusted only until the first
    /// administrator exists (first-start setup).
    pub trust_loopback: bool,
    /// Kinolune OS (DIST-048, [`crate::system`]): the unix socket where the
    /// web administration of the system comes in for its people.
    pub system_door: Option<PathBuf>,
    /// The account of that web administration; `alpha-admin` if absent.
    pub system_door_user: Option<String>,
    /// The socket of the helper that checks the passwords of the system.
    /// With it the system says who may sign in, and there is no setup.
    pub system_passwords: Option<PathBuf>,
}

/// TLS settings (SRV-004).
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct TlsConfig {
    /// Serve HTTPS. On by default; plain HTTP only by explicit choice.
    pub enabled: bool,
    /// PEM certificate chain (leaf first). With [`key`](Self::key); when
    /// both are absent a self-signed pair is created in `data_dir/tls`.
    pub cert: Option<PathBuf>,
    /// PEM private key (PKCS#8, PKCS#1 or SEC1).
    pub key: Option<PathBuf>,
}

impl Default for TlsConfig {
    fn default() -> Self {
        Self {
            enabled: true,
            cert: None,
            key: None,
        }
    }
}

/// mDNS/DNS-SD announcement settings (SRV-004, ADR-0019).
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct DiscoveryConfig {
    /// Announce `_projectalpha._tcp`. Never done while listening on a
    /// loopback address: nobody else could connect.
    pub enabled: bool,
    /// Display name (TXT `name` and instance name); the host name if absent.
    pub name: Option<String>,
    /// How the home network reaches this server, `host` or `host:port`
    /// (SRV-026): only for a server that cannot see its own address, such as
    /// a container on Docker Desktop. Shown by the web page, never bound.
    pub address: Option<String>,
    /// Watch the LAN for other, not yet set up Kinolune servers and tell
    /// the administrators' apps (`server.discovered`, SRV-023). On by
    /// default; works only while the announcement is on.
    pub watch_new_servers: bool,
    /// Push relay to tell "a new server appeared" while not set up
    /// (Kinolune+, SRV-023). Empty: off (the default); the prototype relay
    /// exists only in a test container.
    pub push_relay: Option<String>,
}

impl Default for DiscoveryConfig {
    fn default() -> Self {
        Self {
            enabled: true,
            name: None,
            address: None,
            watch_new_servers: true,
            push_relay: None,
        }
    }
}

impl Default for Config {
    fn default() -> Self {
        Self {
            listen: DEFAULT_LISTEN.parse().expect("valid default address"),
            clients: crate::net::Clients::default(),
            data_dir: None,
            log: LogConfig::default(),
            sync: SyncConfig::default(),
            tls: TlsConfig::default(),
            discovery: DiscoveryConfig::default(),
            auth: AuthConfig::default(),
            libraries: Vec::new(),
            folders: FoldersConfig::default(),
            metadata: MetadataConfig::default(),
            family: FamilyConfig::default(),
            transcode: TranscodeConfig::default(),
            anidb: AnidbConfig::default(),
            trickplay: TrickplayConfig::default(),
            secrets: SecretsConfig::default(),
            storage: StorageConfig::default(),
            twitch: TwitchConfig::default(),
            updates: UpdatesConfig::default(),
            stats: StatsConfig::default(),
            account: AccountConfig::default(),
            remote: RemoteConfig::default(),
        }
    }
}

/// Sync hub settings (SYNC-008).
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct SyncConfig {
    /// How long the last `pb.update` per profile and title is kept in memory
    /// and replayed to devices that connect (instant resume).
    pub playback_ttl_secs: u64,
    /// Upper bound of remembered `pb.update`s (memory guard).
    pub playback_max_entries: usize,
    /// Devices connected to the hub at once; more get HTTP 503.
    pub max_connections: u32,
    /// Only devices paired with the server may sync; others get
    /// `error{unauthorized}`. `false` admits unpaired devices too (tests,
    /// a trusted loopback setup).
    pub require_pairing: bool,
    /// How often the journal is compacted: entries that every member of
    /// the server family holds and a newer one replaced are dropped
    /// (SYNC-019). 0 turns it off.
    pub compact_secs: u64,
    /// How often linked servers of the family tell each other what they
    /// hold; at least 1.
    pub exchange_secs: u64,
}

impl Default for SyncConfig {
    fn default() -> Self {
        Self {
            playback_ttl_secs: 600,
            playback_max_entries: 10_000,
            max_connections: 256,
            require_pairing: true,
            compact_secs: 3_600,
            exchange_secs: 60,
        }
    }
}

/// Logging settings.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct LogConfig {
    /// Output format.
    pub format: LogFormat,
    /// `tracing` filter directives, e.g. `info,pa_server=debug`.
    pub filter: String,
}

impl Default for LogConfig {
    fn default() -> Self {
        Self {
            format: LogFormat::Text,
            filter: "info".to_owned(),
        }
    }
}

/// Log output format.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum LogFormat {
    /// Human-readable lines with key=value fields.
    Text,
    /// One JSON object per line (journald, log collectors).
    Json,
}

impl Config {
    /// Parses a TOML document.
    pub fn from_toml(text: &str) -> Result<Self, Error> {
        toml::from_str(text).map_err(|e| Error::Config(e.to_string()))
    }

    /// Reads `path` (if given), then applies the environment.
    pub fn load(path: Option<&Path>) -> Result<Self, Error> {
        let mut config = match path {
            Some(path) => {
                let text = std::fs::read_to_string(path)
                    .map_err(|e| Error::Config(format!("{}: {e}", path.display())))?;
                Self::from_toml(&text)?
            }
            None => Self::default(),
        };
        config.apply_env(|name| std::env::var(name).ok())?;
        Ok(config)
    }

    /// Overrides fields from environment variables, read through `var`.
    pub fn apply_env(&mut self, var: impl Fn(&str) -> Option<String>) -> Result<(), Error> {
        if let Some(listen) = var(ENV_LISTEN) {
            self.listen = listen
                .parse()
                .map_err(|e| Error::Config(format!("{ENV_LISTEN}: {e}")))?;
        }
        if let Some(value) = var(ENV_CLIENTS) {
            self.clients = crate::net::Clients::parse(&value).ok_or_else(|| {
                Error::Config(format!(
                    "{ENV_CLIENTS}: expected local, lan or any, got {value:?}"
                ))
            })?;
        }
        if let Some(dir) = var(ENV_DATA_DIR) {
            self.data_dir = Some(PathBuf::from(dir));
        }
        if let Some(format) = var(ENV_LOG_FORMAT) {
            self.log.format = match format.as_str() {
                "text" => LogFormat::Text,
                "json" => LogFormat::Json,
                other => {
                    return Err(Error::Config(format!(
                        "{ENV_LOG_FORMAT}: expected text or json, got {other:?}"
                    )));
                }
            };
        }
        if let Some(filter) = var(ENV_LOG_FILTER) {
            self.log.filter = filter;
        }
        if let Some(value) = var(ENV_TLS) {
            self.tls.enabled = parse_switch(ENV_TLS, &value)?;
        }
        if let Some(value) = var(ENV_OS_UPDATE_SOCKET) {
            self.updates.os_agent = PathBuf::from(value);
        }
        if let Some(value) = var(ENV_INSTALL_COUNT) {
            self.stats.install_count = parse_switch(ENV_INSTALL_COUNT, &value)?;
        }
        if let Some(value) = var(ENV_COMPAT_CHECK) {
            self.updates.compat_check = parse_switch(ENV_COMPAT_CHECK, &value)?;
        }
        if let Some(value) = var(ENV_MDNS) {
            self.discovery.enabled = parse_switch(ENV_MDNS, &value)?;
        }
        if let Some(value) = var(ENV_ADDRESS).filter(|v| !v.trim().is_empty()) {
            self.discovery.address = Some(value);
        }
        if let Some(value) = var(ENV_NAME).filter(|v| !v.trim().is_empty()) {
            self.discovery.name = Some(value);
        }
        if let Some(value) = var(ENV_ROOTS) {
            self.folders.roots = std::env::split_paths(&value)
                .filter(|p| !p.as_os_str().is_empty())
                .collect();
        }
        if let Some(value) = var(ENV_WHOLE_COMPUTER) {
            self.folders.whole = parse_switch(ENV_WHOLE_COMPUTER, &value)?;
        }
        if let Some(value) = var(ENV_HOME).filter(|v| !v.is_empty()) {
            self.folders.home = Some(PathBuf::from(value));
        }
        if let Some(value) = var(ENV_CONTAINER) {
            self.folders.container = parse_switch(ENV_CONTAINER, &value)?;
        }
        if let Some(value) = var(ENV_MOVED).filter(|v| !v.trim().is_empty()) {
            let pair = value
                .split_once('=')
                .map(|(old, new)| (PathBuf::from(old.trim()), PathBuf::from(new.trim())))
                .filter(|(old, new)| old.has_root() && new.has_root());
            self.folders.moved = Some(pair.ok_or_else(|| {
                Error::Config(format!(
                    "{ENV_MOVED}: two full paths as OLD=NEW, not {value}"
                ))
            })?);
        }
        if let Some(value) = var(ENV_READ_ONLY) {
            self.folders.read_only = parse_switch(ENV_READ_ONLY, &value)?;
        } else if var(ENV_KEEPER).is_some() {
            // Somebody else deletes the films (SRV-030), and for that their
            // folders are no longer mounted read-only: the server holds back
            // by itself.
            self.folders.read_only = true;
        }
        // Empty: off, over what the unit of the system says.
        if let Some(value) = var(ENV_SYSTEM_DOOR) {
            self.auth.system_door = (!value.is_empty()).then(|| PathBuf::from(value));
        }
        if let Some(value) = var(ENV_SYSTEM_PASSWORDS) {
            self.auth.system_passwords = (!value.is_empty()).then(|| PathBuf::from(value));
        }
        if let Some(value) = var(ENV_KEEP_FILES) {
            self.folders.keep_files = parse_switch(ENV_KEEP_FILES, &value)?;
        }
        if let Some(value) = var(ENV_METADATA) {
            self.metadata.enabled = parse_switch(ENV_METADATA, &value)?;
        }
        if let Some(key) = var(ENV_TMDB_KEY).filter(|k| !k.trim().is_empty()) {
            self.metadata.tmdb_api_key = Some(key);
        }
        if let Some(id) = var(ENV_TWITCH_CLIENT_ID).filter(|k| !k.trim().is_empty()) {
            self.twitch.client_id = Some(id);
        }
        if let Some(value) = var(ENV_TWITCH) {
            self.twitch.enabled = parse_switch(ENV_TWITCH, &value)?;
        }
        if let Some(value) = var(ENV_REMOTE) {
            self.remote.enabled = Some(parse_switch(ENV_REMOTE, &value)?);
        }
        if let Some(key) = var(ENV_FAMILY_KEY).filter(|k| !k.trim().is_empty()) {
            self.family.key = Some(key);
        }
        if let Some(key) = &self.family.key
            && key.trim().len() < crate::family::MIN_KEY_LEN
        {
            return Err(Error::Config(format!(
                "family key: at least {} characters",
                crate::family::MIN_KEY_LEN
            )));
        }
        if let Some(path) = var(ENV_FFMPEG).filter(|p| !p.trim().is_empty()) {
            self.transcode.ffmpeg = Some(PathBuf::from(path));
        }
        if let Some(value) = var(ENV_TRANSCODE) {
            self.transcode.enabled = parse_switch(ENV_TRANSCODE, &value)?;
        }
        if let Some(value) = var(ENV_HWACCEL) {
            self.transcode.hwaccel = value
                .parse()
                .map_err(|e| Error::Config(format!("{ENV_HWACCEL}: {e}")))?;
        }
        if let Some(path) = var(ENV_SECRETS_KEY_FILE).filter(|p| !p.trim().is_empty()) {
            self.secrets.key_file = Some(PathBuf::from(path));
        }
        if let Some(value) = var(ENV_SECRETS_KEY_CREATE) {
            self.secrets.create_key_file = parse_switch(ENV_SECRETS_KEY_CREATE, &value)?;
        }
        if self.secrets.key_file.is_none()
            && let Some(dir) = var(ENV_CREDENTIALS_DIRECTORY).filter(|d| !d.trim().is_empty())
        {
            let path = Path::new(&dir).join(CREDENTIAL_SECRETS_KEY);
            if path.is_file() {
                self.secrets.key_file = Some(path);
            }
        }
        Ok(())
    }

    /// Directories for `pa-runtime`. With `data_dir` set, settings live in it
    /// and the cache in `data_dir/cache`.
    pub fn dirs(&self) -> Result<PlatformDirs, Error> {
        match &self.data_dir {
            Some(dir) => {
                let dir = std::path::absolute(dir)
                    .map_err(|e| Error::Config(format!("data_dir: {e}")))?;
                Ok(PlatformDirs::new(
                    dir.clone(),
                    dir.clone(),
                    dir.join("cache"),
                ))
            }
            None => Ok(PlatformDirs::platform_default(
                Platform::current(),
                APP_DIR_NAME,
            )?),
        }
    }

    /// The folders a [`read_only`](FoldersConfig::read_only) server still
    /// writes to: its own and those its configuration names.
    pub fn writes_to(&self) -> Result<Vec<PathBuf>, Error> {
        let dirs = self.dirs()?;
        let mut out = vec![dirs.data, dirs.config, dirs.cache];
        out.extend(["/dev", "/tmp", "/var/tmp"].map(PathBuf::from));
        out.push(std::env::temp_dir());
        out.extend(
            self.secrets
                .key_file
                .as_deref()
                .and_then(Path::parent)
                .map(Path::to_owned),
        );
        out.extend(self.storage.targets.iter().map(|t| t.path.clone()));
        out.extend(self.twitch.recordings_dir.clone());
        out.extend(
            self.auth
                .system_door
                .as_deref()
                .and_then(Path::parent)
                .map(Path::to_owned),
        );
        // Never the libraries: those are the keeper's (SRV-030). Without one
        // nothing is deleted, and the server is held all the same.
        Ok(out)
    }
}

fn parse_switch(name: &str, value: &str) -> Result<bool, Error> {
    match value.to_ascii_lowercase().as_str() {
        "1" | "on" | "true" | "yes" => Ok(true),
        "0" | "off" | "false" | "no" => Ok(false),
        other => Err(Error::Config(format!(
            "{name}: expected on or off, got {other:?}"
        ))),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// SRV-030: with a keeper the server holds back unless told otherwise.
    #[test]
    fn a_keeper_makes_the_server_hold_back() {
        let with = |vars: &[(&str, &str)]| {
            let mut c = Config::default();
            c.apply_env(|k| {
                let found = vars.iter().find(|(name, _)| *name == k);
                found.map(|(_, v)| (*v).to_owned())
            })
            .unwrap();
            c.folders.read_only
        };
        let keeper = (ENV_KEEPER, "/run/keeper.sock");
        assert!(!with(&[]));
        assert!(with(&[keeper]));
        assert!(!with(&[keeper, (ENV_READ_ONLY, "off")]));
    }

    /// SRV-030: that films can be deleted opens no folder to the server.
    #[test]
    fn a_read_only_server_never_writes_to_the_libraries() {
        let mut c = Config::from_toml("[folders]\nroots = [\"/home\", \"/srv\"]\n").unwrap();
        c.data_dir = Some("/var/lib/kinolune-server".into());
        let own = c.writes_to().unwrap();
        for film in ["/home/anna/film.mkv", "/srv/film.mkv"] {
            assert!(
                !own.iter().any(|d| Path::new(film).starts_with(d)),
                "{own:?}"
            );
        }
    }

    #[test]
    fn empty_file_gives_defaults() {
        assert_eq!(Config::from_toml("").unwrap(), Config::default());
        // Every interface, home-network peers only (owner, 2026-11-25).
        assert!(Config::default().listen.ip().is_unspecified());
        assert_eq!(Config::default().clients, crate::net::Clients::Lan);
        assert_eq!(Config::default().listen.port(), DEFAULT_PORT);
        let local = Config::from_toml("clients = \"local\"\n").unwrap();
        assert_eq!(local.clients, crate::net::Clients::Local);
        assert!(Config::from_toml("clients = \"wan\"\n").is_err());
        let mut env = Config::default();
        env.apply_env(|name| (name == ENV_CLIENTS).then(|| "any".to_owned()))
            .unwrap();
        assert_eq!(env.clients, crate::net::Clients::Any);
        assert!(
            Config::default()
                .apply_env(|name| (name == ENV_CLIENTS).then(|| "wan".to_owned()))
                .is_err()
        );
        assert!(Config::default().tls.enabled);
        assert!(Config::default().discovery.enabled);
    }

    #[test]
    fn tls_and_discovery_sections() {
        let config = Config::from_toml(
            "[tls]\nenabled = false\ncert = \"/c.pem\"\nkey = \"/k.pem\"\n[discovery]\nname = \"Den\"\n",
        )
        .unwrap();
        assert!(!config.tls.enabled);
        assert_eq!(config.tls.cert, Some(PathBuf::from("/c.pem")));
        assert_eq!(config.discovery.name.as_deref(), Some("Den"));
        assert!(config.discovery.enabled);
        // SRV-023: watching on, the relay off unless configured.
        assert!(config.discovery.watch_new_servers);
        assert_eq!(config.discovery.push_relay, None);
        let config = Config::from_toml(
            "[discovery]\nwatch_new_servers = false\npush_relay = \"https://relay.test\"\n",
        )
        .unwrap();
        assert!(!config.discovery.watch_new_servers);
        assert_eq!(
            config.discovery.push_relay.as_deref(),
            Some("https://relay.test")
        );

        let mut config = Config::default();
        config
            .apply_env(|n| match n {
                ENV_TLS => Some("off".to_owned()),
                ENV_MDNS => Some("0".to_owned()),
                _ => None,
            })
            .unwrap();
        assert!(!config.tls.enabled);
        assert!(!config.discovery.enabled);
        assert!(
            config
                .apply_env(|n| (n == ENV_TLS).then(|| "maybe".to_owned()))
                .is_err()
        );
    }

    #[test]
    fn file_then_env() {
        let mut config = Config::from_toml(
            "listen = \"0.0.0.0:9000\"\ndata_dir = \"/srv/media\"\n[log]\nformat = \"json\"\n",
        )
        .unwrap();
        assert_eq!(config.listen.port(), 9000);
        assert_eq!(config.log.format, LogFormat::Json);
        assert_eq!(config.sync, SyncConfig::default());
        let sync = Config::from_toml("[sync]\nmax_connections = 8\n")
            .unwrap()
            .sync;
        assert_eq!(sync.max_connections, 8);
        assert_eq!(sync.playback_ttl_secs, 600);
        assert!(sync.require_pairing);

        config
            .apply_env(|name| match name {
                ENV_LISTEN => Some("[::1]:9001".to_owned()),
                ENV_LOG_FILTER => Some("debug".to_owned()),
                _ => None,
            })
            .unwrap();
        assert_eq!(config.listen, "[::1]:9001".parse().unwrap());
        assert_eq!(config.log.filter, "debug");
        assert_eq!(config.data_dir, Some(PathBuf::from("/srv/media")));
    }

    #[test]
    fn library_folders() {
        let config = Config::from_toml(
            "[[libraries]]\nname = \"Фильмы\"\npath = \"/srv/media/movies\"\n\
             [[libraries]]\nname = \"Сериалы\"\npath = \"/srv/media/tv\"\n",
        )
        .unwrap();
        assert_eq!(config.libraries.len(), 2);
        assert_eq!(config.libraries[0].name, "Фильмы");
        assert_eq!(config.libraries[1].path, PathBuf::from("/srv/media/tv"));
        assert!(Config::from_toml("[[libraries]]\nname = \"x\"\n").is_err());
    }

    #[test]
    fn folders_and_metadata() {
        let config = Config::from_toml(
            "[folders]\nroots = [\"/media\"]\n[metadata]\nenabled = false\nlanguage = \"uk-UA\"\n",
        )
        .unwrap();
        assert_eq!(config.folders.roots, vec![PathBuf::from("/media")]);
        assert!(!config.metadata.enabled);
        assert_eq!(config.metadata.language, "uk-UA");
        assert!(config.metadata.ed2k, "defaults for the rest");
        let mut config = Config::default();
        assert!(config.metadata.enabled);
        let sep = if cfg!(windows) { ";" } else { ":" };
        config
            .apply_env(|name| match name {
                ENV_ROOTS => Some(format!("/a{sep}/b")),
                ENV_METADATA => Some("off".to_owned()),
                ENV_TMDB_KEY => Some("k".to_owned()),
                _ => None,
            })
            .unwrap();
        assert_eq!(
            config.folders.roots,
            vec![PathBuf::from("/a"), PathBuf::from("/b")]
        );
        assert!(!config.metadata.enabled);
        assert_eq!(config.metadata.tmdb_api_key.as_deref(), Some("k"));
        assert!(
            !format!("{config:?}").contains("\"k\""),
            "keys stay out of logs"
        );
    }

    #[test]
    fn rejects_unknown_keys_and_bad_values() {
        assert!(Config::from_toml("port = 1").is_err());
        let mut config = Config::default();
        assert!(
            config
                .apply_env(|n| (n == ENV_LOG_FORMAT).then(|| "xml".to_owned()))
                .is_err()
        );
    }

    #[test]
    fn secrets_key_file() {
        assert_eq!(Config::default().secrets.key_file, None);
        let config =
            Config::from_toml("[secrets]\nkey_file = \"/etc/kinolune-server/secrets.key\"\n")
                .unwrap();
        assert_eq!(
            config.secrets.key_file,
            Some(PathBuf::from("/etc/kinolune-server/secrets.key"))
        );

        let mut config = Config::default();
        config
            .apply_env(|n| (n == ENV_SECRETS_KEY_FILE).then(|| "/run/secrets/k".to_owned()))
            .unwrap();
        assert_eq!(
            config.secrets.key_file,
            Some(PathBuf::from("/run/secrets/k"))
        );
        assert!(!config.secrets.create_key_file);
        config
            .apply_env(|n| (n == ENV_SECRETS_KEY_CREATE).then(|| "on".to_owned()))
            .unwrap();
        assert!(config.secrets.create_key_file);
        assert!(
            Config::from_toml("[secrets]\ncreate_key_file = true\n")
                .unwrap()
                .secrets
                .create_key_file
        );

        // systemd LoadCredential=secrets-key:…: used when nothing else is set.
        let creds = tempfile::tempdir().unwrap();
        let dir = creds.path().to_str().unwrap().to_owned();
        let env = |with_file: bool| {
            let dir = dir.clone();
            move |n: &str| match n {
                ENV_CREDENTIALS_DIRECTORY => Some(dir.clone()),
                ENV_SECRETS_KEY_FILE if with_file => Some("/run/secrets/k".to_owned()),
                _ => None,
            }
        };
        let mut config = Config::default();
        config.apply_env(env(false)).unwrap();
        assert_eq!(config.secrets.key_file, None, "no credential, no key file");
        std::fs::write(creds.path().join(CREDENTIAL_SECRETS_KEY), "x").unwrap();
        config.apply_env(env(false)).unwrap();
        assert_eq!(
            config.secrets.key_file,
            Some(creds.path().join(CREDENTIAL_SECRETS_KEY))
        );
        let mut config = Config::default();
        config.apply_env(env(true)).unwrap();
        assert_eq!(
            config.secrets.key_file,
            Some(PathBuf::from("/run/secrets/k"))
        );
    }
}
