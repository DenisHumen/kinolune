# Граф крейтов workspace

> **Файл генерируется.** Блок между маркерами пересобирает `just docs::crate-graph`
> (скрипт [`scripts/crate_graph.py`](scripts/crate_graph.py) читает `cargo metadata`).
> CI ([`docs.yml`](../../.github/workflows/docs.yml)) запускает `just docs::crate-graph-check` и падает, если граф устарел.
> Руками блок не правят: добавили крейт или зависимость между крейтами — перегенерируйте и закоммитьте.

Показаны только связи между крейтами workspace: сплошная стрелка — обычная зависимость, пунктир — `dev` или `build`. Внешние крейты только подсчитаны в таблице. Целевой (запланированный) состав ядра — в [architecture.md §4](architecture.md#4-ядро-целевой-состав-крейтов).

<!-- BEGIN GENERATED: crate-graph -->

```mermaid
flowchart LR
  subgraph g0["core/crates — ядро"]
    pa_achievements["pa-achievements"]
    pa_ai["pa-ai"]
    pa_anime_mappings["pa-anime-mappings"]
    pa_audio["pa-audio"]
    pa_away["pa-away"]
    pa_catalog["pa-catalog"]
    pa_cloud["pa-cloud"]
    pa_disc_drive["pa-disc-drive"]
    pa_discovery["pa-discovery"]
    pa_dlna["pa-dlna"]
    pa_dsd["pa-dsd"]
    pa_endpoints["pa-endpoints"]
    pa_ffi["pa-ffi"]
    pa_flavor["pa-flavor"]
    pa_frb["pa-frb"]
    pa_imagecache["pa-imagecache"]
    pa_iroh["pa-iroh"]
    pa_jellyfin["pa-jellyfin"]
    pa_jobs["pa-jobs"]
    pa_lan_probe["pa-lan-probe"]
    pa_library["pa-library"]
    pa_log["pa-log"]
    pa_lyrics["pa-lyrics"]
    pa_metadata["pa-metadata"]
    pa_model["pa-model"]
    pa_nextcloud["pa-nextcloud"]
    pa_offline["pa-offline"]
    pa_pairing["pa-pairing"]
    pa_playback["pa-playback"]
    pa_player_io["pa-player-io"]
    pa_plex["pa-plex"]
    pa_plus_token["pa-plus-token"]
    pa_probe["pa-probe"]
    pa_proxy["pa-proxy"]
    pa_recognition["pa-recognition"]
    pa_remote["pa-remote"]
    pa_remote_config["pa-remote-config"]
    pa_runtime["pa-runtime"]
    pa_scanner["pa-scanner"]
    pa_scrobble["pa-scrobble"]
    pa_secrets["pa-secrets"]
    pa_server_notice["pa-server-notice"]
    pa_skip["pa-skip"]
    pa_smb2["pa-smb2"]
    pa_sources["pa-sources"]
    pa_storage["pa-storage"]
    pa_subsonic["pa-subsonic"]
    pa_sync["pa-sync"]
    pa_trailers["pa-trailers"]
    pa_trakt["pa-trakt"]
    pa_translate["pa-translate"]
    pa_trickplay["pa-trickplay"]
    pa_twitch["pa-twitch"]
    pa_twitch_archive["pa-twitch-archive"]
    pa_twitch_chat["pa-twitch-chat"]
    pa_twitch_live["pa-twitch-live"]
    pa_update["pa-update"]
    pa_vault["pa-vault"]
    pa_vfs["pa-vfs"]
    pa_vfs_ftp["pa-vfs-ftp"]
    pa_vfs_http["pa-vfs-http"]
    pa_vfs_nfs["pa-vfs-nfs"]
    pa_vfs_sftp["pa-vfs-sftp"]
    pa_vfs_smb["pa-vfs-smb"]
    pa_vfs_webdav["pa-vfs-webdav"]
  end
  subgraph g1["server — медиасервер"]
    pa_server["pa-server"]
  end
  subgraph g2["tools — инструменты"]
    pa_eval["pa-eval"]
    pa_recognition_eval["pa-recognition-eval"]
  end
  pa_achievements --> pa_remote_config
  pa_ai --> pa_metadata
  pa_ai --> pa_runtime
  pa_audio --> pa_dsd
  pa_audio --> pa_probe
  pa_audio --> pa_vfs
  pa_away --> pa_iroh
  pa_away --> pa_remote
  pa_away --> pa_runtime
  pa_away --> pa_secrets
  pa_away --> pa_sources
  pa_away --> pa_vfs
  pa_catalog --> pa_achievements
  pa_catalog --> pa_ai
  pa_catalog --> pa_anime_mappings
  pa_catalog --> pa_disc_drive
  pa_catalog -. dev .-> pa_discovery
  pa_catalog -. dev .-> pa_imagecache
  pa_catalog --> pa_jobs
  pa_catalog --> pa_library
  pa_catalog -. dev .-> pa_metadata
  pa_catalog --> pa_metadata
  pa_catalog --> pa_model
  pa_catalog -. dev .-> pa_pairing
  pa_catalog --> pa_probe
  pa_catalog --> pa_proxy
  pa_catalog --> pa_recognition
  pa_catalog -. dev .-> pa_runtime
  pa_catalog --> pa_scanner
  pa_catalog --> pa_secrets
  pa_catalog --> pa_sources
  pa_catalog -. dev .-> pa_sync
  pa_catalog --> pa_sync
  pa_catalog --> pa_translate
  pa_catalog --> pa_vfs
  pa_catalog --> pa_vfs_http
  pa_cloud --> pa_vfs
  pa_disc_drive --> pa_vfs
  pa_dlna --> pa_vfs
  pa_dlna --> pa_vfs_http
  pa_dsd --> pa_vfs
  pa_eval --> pa_anime_mappings
  pa_eval --> pa_catalog
  pa_eval --> pa_recognition
  pa_eval --> pa_recognition_eval
  pa_eval --> pa_scanner
  pa_ffi --> pa_away
  pa_ffi --> pa_catalog
  pa_ffi --> pa_discovery
  pa_ffi -. build .-> pa_flavor
  pa_ffi --> pa_flavor
  pa_ffi --> pa_library
  pa_ffi --> pa_lyrics
  pa_ffi --> pa_metadata
  pa_ffi --> pa_model
  pa_ffi --> pa_playback
  pa_ffi -. dev .-> pa_plus_token
  pa_ffi --> pa_proxy
  pa_ffi --> pa_remote_config
  pa_ffi --> pa_runtime
  pa_ffi -. dev .-> pa_scanner
  pa_ffi --> pa_secrets
  pa_ffi --> pa_sources
  pa_ffi --> pa_sync
  pa_ffi --> pa_trickplay
  pa_ffi -. dev .-> pa_twitch
  pa_ffi --> pa_twitch
  pa_ffi --> pa_twitch_chat
  pa_ffi --> pa_vfs
  pa_ffi --> pa_vfs_smb
  pa_frb --> pa_audio
  pa_frb --> pa_away
  pa_frb --> pa_catalog
  pa_frb --> pa_discovery
  pa_frb --> pa_dsd
  pa_frb --> pa_ffi
  pa_frb -. build .-> pa_flavor
  pa_frb --> pa_flavor
  pa_frb --> pa_imagecache
  pa_frb --> pa_jobs
  pa_frb --> pa_library
  pa_frb --> pa_log
  pa_frb --> pa_lyrics
  pa_frb --> pa_model
  pa_frb --> pa_offline
  pa_frb --> pa_plus_token
  pa_frb --> pa_probe
  pa_frb --> pa_proxy
  pa_frb --> pa_recognition
  pa_frb --> pa_remote
  pa_frb --> pa_remote_config
  pa_frb --> pa_runtime
  pa_frb --> pa_scrobble
  pa_frb --> pa_secrets
  pa_frb --> pa_server_notice
  pa_frb --> pa_skip
  pa_frb --> pa_sources
  pa_frb --> pa_storage
  pa_frb --> pa_sync
  pa_frb --> pa_trailers
  pa_frb --> pa_trakt
  pa_frb --> pa_trickplay
  pa_frb -. dev .-> pa_twitch
  pa_frb --> pa_twitch
  pa_frb --> pa_twitch_archive
  pa_frb --> pa_twitch_chat
  pa_frb --> pa_twitch_live
  pa_frb --> pa_update
  pa_frb --> pa_vfs
  pa_frb --> pa_vfs_http
  pa_iroh --> pa_proxy
  pa_iroh --> pa_remote
  pa_jellyfin -. dev .-> pa_trickplay
  pa_jellyfin --> pa_vfs
  pa_jobs --> pa_library
  pa_lan_probe --> pa_vfs_http
  pa_library --> pa_model
  pa_library --> pa_recognition
  pa_lyrics --> pa_vfs
  pa_metadata --> pa_recognition
  pa_metadata --> pa_runtime
  pa_nextcloud --> pa_vfs
  pa_nextcloud --> pa_vfs_webdav
  pa_offline --> pa_catalog
  pa_offline --> pa_jobs
  pa_offline --> pa_library
  pa_offline -. dev .-> pa_proxy
  pa_offline -. dev .-> pa_secrets
  pa_offline --> pa_sources
  pa_offline --> pa_storage
  pa_offline --> pa_vfs
  pa_pairing --> pa_secrets
  pa_playback --> pa_model
  pa_player_io --> pa_vfs
  pa_plex --> pa_vfs
  pa_probe --> pa_library
  pa_probe --> pa_player_io
  pa_probe --> pa_vfs
  pa_proxy --> pa_vfs
  pa_recognition --> pa_anime_mappings
  pa_remote --> pa_discovery
  pa_remote --> pa_runtime
  pa_remote --> pa_vfs
  pa_remote_config --> pa_endpoints
  pa_scanner --> pa_dsd
  pa_scanner --> pa_library
  pa_scanner -. dev .-> pa_model
  pa_scanner --> pa_vfs
  pa_server -. dev .-> pa_catalog
  pa_server --> pa_catalog
  pa_server --> pa_discovery
  pa_server --> pa_endpoints
  pa_server --> pa_flavor
  pa_server --> pa_imagecache
  pa_server -. dev .-> pa_iroh
  pa_server --> pa_iroh
  pa_server --> pa_jobs
  pa_server --> pa_library
  pa_server --> pa_log
  pa_server -. dev .-> pa_metadata
  pa_server --> pa_model
  pa_server -. dev .-> pa_offline
  pa_server --> pa_pairing
  pa_server --> pa_probe
  pa_server -. dev .-> pa_proxy
  pa_server -. dev .-> pa_remote
  pa_server --> pa_remote_config
  pa_server --> pa_runtime
  pa_server --> pa_scanner
  pa_server --> pa_secrets
  pa_server --> pa_server_notice
  pa_server -. dev .-> pa_sources
  pa_server --> pa_sources
  pa_server --> pa_storage
  pa_server -. dev .-> pa_sync
  pa_server --> pa_sync
  pa_server --> pa_trickplay
  pa_server --> pa_twitch
  pa_server --> pa_twitch_archive
  pa_server --> pa_twitch_chat
  pa_server --> pa_twitch_live
  pa_server --> pa_update
  pa_server --> pa_vfs
  pa_server_notice --> pa_discovery
  pa_server_notice --> pa_runtime
  pa_skip --> pa_library
  pa_skip --> pa_probe
  pa_skip --> pa_vfs
  pa_sources --> pa_cloud
  pa_sources --> pa_discovery
  pa_sources --> pa_dlna
  pa_sources --> pa_jellyfin
  pa_sources --> pa_lan_probe
  pa_sources --> pa_library
  pa_sources -. dev .-> pa_model
  pa_sources --> pa_nextcloud
  pa_sources -. dev .-> pa_pairing
  pa_sources --> pa_plex
  pa_sources --> pa_plus_token
  pa_sources --> pa_remote
  pa_sources --> pa_runtime
  pa_sources --> pa_secrets
  pa_sources --> pa_subsonic
  pa_sources --> pa_sync
  pa_sources --> pa_vfs
  pa_sources --> pa_vfs_ftp
  pa_sources --> pa_vfs_http
  pa_sources --> pa_vfs_nfs
  pa_sources --> pa_vfs_sftp
  pa_sources --> pa_vfs_smb
  pa_sources --> pa_vfs_webdav
  pa_storage --> pa_jobs
  pa_storage --> pa_library
  pa_subsonic --> pa_vfs
  pa_sync --> pa_discovery
  pa_sync --> pa_library
  pa_sync --> pa_model
  pa_sync -. dev .-> pa_pairing
  pa_sync --> pa_pairing
  pa_sync --> pa_runtime
  pa_sync -. dev .-> pa_secrets
  pa_sync --> pa_secrets
  pa_sync -. dev .-> pa_twitch
  pa_sync --> pa_vfs
  pa_trailers -. dev .-> pa_metadata
  pa_trakt --> pa_secrets
  pa_trickplay --> pa_probe
  pa_trickplay --> pa_vfs
  pa_trickplay -. dev .-> pa_vfs_smb
  pa_twitch --> pa_discovery
  pa_twitch -. build .-> pa_flavor
  pa_twitch --> pa_flavor
  pa_twitch --> pa_library
  pa_twitch --> pa_model
  pa_twitch --> pa_remote_config
  pa_twitch --> pa_secrets
  pa_twitch -. dev .-> pa_twitch
  pa_twitch_archive -. build .-> pa_flavor
  pa_twitch_archive --> pa_flavor
  pa_twitch_archive --> pa_jobs
  pa_twitch_archive -. dev .-> pa_library
  pa_twitch_archive --> pa_library
  pa_twitch_archive -. dev .-> pa_model
  pa_twitch_archive --> pa_model
  pa_twitch_archive --> pa_probe
  pa_twitch_archive -. dev .-> pa_remote_config
  pa_twitch_archive --> pa_storage
  pa_twitch_archive -. dev .-> pa_twitch
  pa_twitch_archive --> pa_twitch
  pa_twitch_archive -. dev .-> pa_twitch_archive
  pa_twitch_archive --> pa_twitch_chat
  pa_twitch_archive --> pa_twitch_live
  pa_twitch_archive --> pa_vfs
  pa_twitch_chat --> pa_imagecache
  pa_twitch_chat -. dev .-> pa_twitch
  pa_twitch_chat --> pa_twitch
  pa_twitch_chat -. dev .-> pa_twitch_chat
  pa_twitch_live -. dev .-> pa_library
  pa_twitch_live --> pa_library
  pa_twitch_live -. dev .-> pa_twitch
  pa_twitch_live --> pa_twitch
  pa_twitch_live --> pa_twitch_chat
  pa_twitch_live -. dev .-> pa_twitch_live
  pa_update --> pa_endpoints
  pa_update --> pa_remote_config
  pa_vault --> pa_library
  pa_vfs_ftp --> pa_discovery
  pa_vfs_ftp --> pa_vfs
  pa_vfs_http --> pa_vfs
  pa_vfs_nfs --> pa_vfs
  pa_vfs_sftp --> pa_vfs
  pa_vfs_smb --> pa_smb2
  pa_vfs_smb --> pa_vfs
  pa_vfs_webdav --> pa_discovery
  pa_vfs_webdav --> pa_vfs
```

| Крейт | Каталог | Внешних зависимостей | Описание |
|---|---|---|---|
| `pa-achievements` | `core/crates/pa-achievements` | 3 | Achievements computed on the device: definitions (signed document, built-in sets), conditions over what was watched, progress and unlocking (SUB-020) |
| `pa-ai` | `core/crates/pa-ai` | 3 | AiProvider: the one seam for AI features (SUB-007, ADR-0136 §2): off by default, the user's own key, a local OpenAI-compatible model, later our service behind Entitlements; names leave the device only with consent, paths never |
| `pa-anime-mappings` | `core/crates/pa-anime-mappings` | 5 | Anime cross-ID and episode mappings: bundled ODbL data plus runtime-downloaded upstream lists (META-008) |
| `pa-audio` | `core/crates/pa-audio` | 5 | Own music engine (MUS-008): LGPL FFmpeg decoding through pa-probe, rubato resampling, a lock-free ring buffer to a pluggable output; sample-exact gapless, crossfade outside albums, ReplayGain and R128 |
| `pa-away` | `core/crates/pa-away` | 1 | The ways of an app to the person's own server away from home (SUB-053): the tunnel, our relay and its grant, shared by pa-frb and pa-ffi |
| `pa-catalog` | `core/crates/pa-catalog` | 10 | Client media library on the Rust core: scan pipeline (pa-scanner, music tags, fingerprints, local recognition with pa-recognition), provider metadata (pa-metadata), item views, progress and the pa_library v0 import (UI-024), change watcher (LIB-005), sources through pa-vfs connectors and the playback opener (LIB-018) |
| `pa-cloud` | `core/crates/pa-cloud` | 12 | Cloud storages as pa-vfs sources (NET-017): MEGA (own client of the JSON API, end-to-end decryption with AES-CTR at any offset, public links), Google Drive, OneDrive and Dropbox (OAuth 2.0 with PKCE as a public client, loopback redirect, read-only scopes) |
| `pa-disc-drive` | `core/crates/pa-disc-drive` | 2 | Optical drives of this computer (PLAY-020): notices a disc put in or taken out without spinning the drive up, and opens its volume as a read-only pa-vfs tree |
| `pa-discovery` | `core/crates/pa-discovery` | 7 | LAN discovery over mDNS/DNS-SD: own servers, sync peers, SMB, WebDAV and NFS shares; platform browser hook (NET-009) |
| `pa-dlna` | `core/crates/pa-dlna` | 4 | UPnP/DLNA media servers (NET-018): SSDP search on the LAN, device descriptions, ContentDirectory browse, and a server's folders as a read-only pa-vfs tree played through byte-range HTTP |
| `pa-dsd` | `core/crates/pa-dsd` | 1 | DSD music (MUS-010): reads DSF and DSDIFF over any pa-vfs ByteSource and gives it as PCM or DoP, as samples or as a WAV file that is made while it is read |
| `pa-endpoints` | `core/crates/pa-endpoints` | 2 | Addresses of the project's own services in one place: our domain's subdomains, the discovery document of the API and the static hosting in use today (ADR-0226, SUB-034) |
| `pa-eval` | `tools/crates/pa-eval` | 2 | Offline eval runner for the recognition corpus: metrics, reports, regression check (META-003) |
| `pa-ffi` | `core/crates/pa-ffi` | 4 | UniFFI facade of the project_alpha core: one API for Kotlin and Swift |
| `pa-flavor` | `core/crates/pa-flavor` | 0 | Build flavors store and full (ADR-0007, CORE-013): cargo features, the workspace-wide Rust cfg and the runtime flavor query |
| `pa-frb` | `core/crates/pa-frb` | 7 | flutter_rust_bridge facade of the project_alpha core for the Dart package pa_core |
| `pa-imagecache` | `core/crates/pa-imagecache` | 5 | Disk LRU cache of provider artwork (posters, backdrops, stills) with provider size variants and offline use (LIB-013) |
| `pa-iroh` | `core/crates/pa-iroh` | 7 | Remote access to the user's own Kinolune server over iroh (SRV-013): the server's endpoint (node id = public key) that hands out HTTPS byte streams over QUIC, the app's tunnel for pa-remote's RemoteAccess (no relay by default, the server's built-in relay or the user's own; never third-party relays or DNS) and the optional built-in relay |
| `pa-jellyfin` | `core/crates/pa-jellyfin` | 4 | Jellyfin and Emby client (NET-014, NET-015): sign-in (password, Quick Connect on Jellyfin), users, libraries, Continue Watching, favorites, secondary addresses, playback reports, DirectPlay/DirectStream/HLS transcode, trickplay or BIF previews, and the server's libraries as a read-only pa-vfs tree |
| `pa-jobs` | `core/crates/pa-jobs` | 2 | Persistent job queue of the core: priorities, per-type concurrency limits, retries with backoff, pause and cancel, progress events, survives restart (CORE-011) |
| `pa-lan-probe` | `core/crates/pa-lan-probe` | 5 | LAN discovery beyond mDNS and SSDP (NET-010): Windows shares over WS-Discovery and NetBIOS name service, Plex over GDM and Jellyfin/Emby over their UDP auto-discovery |
| `pa-library` | `core/crates/pa-library` | 5 | Media library storage: SQLite schema v1, embedded migrations, connection setup (LIB-001); progress, Continue watching and Up Next (LIB-011); music library (MUS-001); Twitch data model (TWI-007); FTS5 search (LIB-008); profiles and parental-control filters (LIB-012); Twitch conversations (TWI-053) |
| `pa-log` | `core/crates/pa-log` | 4 | Opt-in local logs with rotation and redaction, crash capture and the diagnostic report zip (CORE-008) |
| `pa-lyrics` | `core/crates/pa-lyrics` | 2 | Song lyrics kept with a music file (MUS-006): embedded USLT/SYLT and lyrics tags read with lofty, and the .lrc file next to the track, over pa-vfs |
| `pa-metadata` | `core/crates/pa-metadata` | 8 | Metadata provider clients outside the sans-IO core: TMDB, AniList, Shikimori, MusicBrainz, Cover Art Archive, AcoustID, Open Library, trace.moe, OpenSubtitles, Subdl, TVmaze, TheTVDB, Fanart.tv, AniDB, rate limiting, ProviderCache (META-009, META-010, META-011, META-012, META-021, META-031, PLAY-008, PLAY-016, MUS-017, MUS-019) |
| `pa-model` | `core/crates/pa-model` | 1 | Domain types of the project_alpha core: media entities, sync keys, playback state |
| `pa-nextcloud` | `core/crates/pa-nextcloud` | 3 | Nextcloud (and ownCloud) on top of pa-vfs-webdav (NET-025): Login Flow v2, WebDAV address from status.php, shared folders and external storages, ETag rescans, previews, chunked upload v2 with resume |
| `pa-offline` | `core/crates/pa-offline` | 3 | Offline copies of library items on the device: resumable copies from network sources through pa-jobs and pa-storage, linked to the source file (NET-019) |
| `pa-pairing` | `core/crates/pa-pairing` | 11 | Device family of Kinolune: device keys, pairing by code or QR (SPAKE2), trust store, revocation and family key rotation (SYNC-005) |
| `pa-playback` | `core/crates/pa-playback` | 2 | PlayerEngine contract, capability matrix and Auto engine selection, mock engine and engine contract tests (PLAY-003); playback session with progress saves and Up Next (PLAY-005) |
| `pa-player-io` | `core/crates/pa-player-io` | 0 | ByteSource adapters for players: FFmpeg AVIOContext callbacks and the mpv stream_cb protocol (NET-008) |
| `pa-plex` | `core/crates/pa-plex` | 4 | Plex client (NET-012, NET-013): plex.tv PIN sign-in (a code entered at plex.tv/link), Plex Home users, servers and their connections (local, remote, relay) with the best one picked automatically, libraries and playlists, the server's libraries as a read-only pa-vfs tree, timeline and scrobble reports, watched marks, Continue Watching and the transcoder on request |
| `pa-plus-token` | `core/crates/pa-plus-token` | 7 | Kinolune+ passes signed with Ed25519 (format kl2): app and service passes, per-device signing and request proofs (SUB-024, SUB-033) |
| `pa-probe` | `core/crates/pa-probe` | 3 | Container analysis over libavformat (LGPL FFmpeg loaded at run time) through pa-vfs: duration, codecs, HDR and Dolby Vision, audio, subtitles, chapters, tags, attachments (LIB-006) |
| `pa-proxy` | `core/crates/pa-proxy` | 2 | Loopback HTTP Range server that streams any pa-vfs ByteSource to players that only take a URL (NET-007) |
| `pa-recognition` | `core/crates/pa-recognition` | 3 | Media recognition core (sans-IO): filename parser with N-best hypotheses, title normalization and local title index, Provider boundary |
| `pa-recognition-eval` | `tools/recognition-eval` | 2 | Recognition test-corpus format: JSON Schema, taxonomy and validator (META-001) |
| `pa-remote` | `core/crates/pa-remote` | 9 | Client of the user's own Kinolune server (SRV-006): sign-in with rotating refresh tokens, the Media API (libraries, items, details, images, search, files, sidecars, progress, profile) over HTTPS with a pinned certificate, and the server's libraries as a read-only pa-vfs tree, server jobs and the live event stream over WebSocket, and RemoteAccess: LAN, direct and relayed transports outside the home (SUB-006) |
| `pa-remote-config` | `core/crates/pa-remote-config` | 5 | Serverless remote config: minisign-signed JSON from the public repo, ETag, disk cache, built-in fallback, kill-switches (CORE-014) |
| `pa-runtime` | `core/crates/pa-runtime` | 6 | Core runtime of project_alpha: async runtime, lifecycle, data directories, settings store |
| `pa-scanner` | `core/crates/pa-scanner` | 1 | Shallow incremental library scan over pa-vfs into pa-library: listing, (path, size, mtime) diff, soft delete with grace period (LIB-003); music tags and index (MUS-001); structural folder analysis (LIB-007) |
| `pa-scrobble` | `core/crates/pa-scrobble` | 6 | Music scrobbling to Last.fm and ListenBrainz (MUS-015): when a play counts, now playing, an offline queue with retries, the desktop sign-in of Last.fm |
| `pa-secrets` | `core/crates/pa-secrets` | 12 | Secret storage of project_alpha: OS keychains, platform callbacks, encrypted-file fallback, log redaction |
| `pa-server` | `server` | 25 | Kinolune media server (mode B): axum HTTP on top of the core crates |
| `pa-server-notice` | `core/crates/pa-server-notice` | 6 | "New Kinolune server found": mDNS watcher, desktop notice agent, setup links and the push relay seam (SRV-023) |
| `pa-skip` | `core/crates/pa-skip` | 3 | Intro and credits detection for series: own audio fingerprints matched across a season, credits from black frames and text on black, chapter names, imported Plex/Jellyfin/EDL markers; segments stored in pa-library (PLAY-011, PLAY-015) |
| `pa-smb2` | `core/crates/pa-smb2` | 2 | Safe Rust wrapper over libsmb2 (LGPL-2.1+) loaded at run time as a shared library (NET-002) |
| `pa-sources` | `core/crates/pa-sources` | 7 | Source manager: local, SMB, WebDAV, SFTP, FTP, Jellyfin, Emby, Plex, Subsonic, DLNA and playlist sources in the library database, passwords in the OS secret store, status, connection check and speed test (NET-011), sync of the source list with E2E-sealed passwords (SYNC-010) |
| `pa-storage` | `core/crates/pa-storage` | 3 | Storage targets of the core: quotas, free-space reserve and monitoring, retention rules with a 7-day trash, atomic tmp to final moves (CORE-012) |
| `pa-subsonic` | `core/crates/pa-subsonic` | 6 | Subsonic and OpenSubsonic client (NET-016): token, password and API key auth, artists, albums, tracks, cover art, raw streaming with byte ranges, scrobbles, and the server's music as a read-only pa-vfs tree |
| `pa-sync` | `core/crates/pa-sync` | 19 | Serverless state sync: hybrid logical clock, sync operations, LWW merge, the SQLite outbox (SYNC-001), the LAN P2P transport (SYNC-006), journals in a shared folder (SYNC-007) behind one SyncBackend interface (SUB-004) |
| `pa-trailers` | `core/crates/pa-trailers` | 2 | Trailer choice for the movie and show pages: the user's own trailer file, then the media server's, then a TMDB video (YouTube or Vimeo, played by the official embed) by language, type and channel (UI-036) |
| `pa-trakt` | `core/crates/pa-trakt` | 4 | Trakt API v2 client (SYNC-011): device code sign-in with token refresh in the secret store, scrobble start/pause/stop, watched history, watchlist and ratings, and the two-way sync of watched marks and ratings with the library |
| `pa-translate` | `core/crates/pa-translate` | 4 | Offline translation of Russian and Ukrainian titles to English for search: the Firefox Translations models run in plain Rust (META-041) |
| `pa-trickplay` | `core/crates/pa-trickplay` | 3 | Trickplay seek previews: keyframe thumbnails through runtime-loaded LGPL FFmpeg over pa-vfs, BIF and Jellyfin trickplay readers, disk LRU cache (PLAY-009) |
| `pa-twitch` | `core/crates/pa-twitch` | 8 | Twitch Helix API client (TWI-001), Device Code Flow sign-in (TWI-002) and playback decision with native GQL/usher HLS in full builds (TWI-004) plus low-latency live with ads as is (TWI-006); VOD chapters and categories (TWI-008); VOD chat replay in full builds (TWI-016) |
| `pa-twitch-archive` | `core/crates/pa-twitch-archive` | 6 | Twitch VOD downloader (TWI-017) and live recorder (TWI-018) of full builds: parallel HLS segments with a resumable bitmap, stream-copy remux into MKV/MP4 over the runtime-loaded LGPL FFmpeg, ffmetadata tags and chapters, attachments and sidecars; a pa-jobs job behind the pa-storage gate |
| `pa-twitch-chat` | `core/crates/pa-twitch-chat` | 11 | Twitch live chat (TWI-010): ChatSource over anonymous IRC WebSocket or EventSub WebSocket + Helix, normalised ChatMessage model; emotes and badges as renderable fragments with a disk image cache (TWI-011); viewer filters and sending (TWI-024); 7TV, BetterTTV and FFZ emotes (TWI-023) |
| `pa-twitch-live` | `core/crates/pa-twitch-live` | 4 | "X is live" without a cloud (TWI-009): EventSub WebSocket within the subscription-cost budget, battery-aware polling of GET /streams as the fallback, a notification gate with per-channel toggles; feeds the VOD chapter tracker (TWI-008) |
| `pa-update` | `core/crates/pa-update` | 4 | Verification of in-app update downloads: SHA256SUMS and the optional minisign signature of a GitHub release (PKG-018) |
| `pa-vault` | `core/crates/pa-vault` | 9 | Personal files on the own server: locks, devices, rights of people and encrypted storage (SRV-039) |
| `pa-vfs` | `core/crates/pa-vfs` | 0 | Virtual file system of media sources: Vfs and ByteSource traits, local backend, backend contract tests |
| `pa-vfs-ftp` | `core/crates/pa-vfs-ftp` | 3 | FTP and FTPS backend of pa-vfs: suppaftp, explicit and implicit TLS with certificate pinning, REST for seeks, connection pool (NET-006) |
| `pa-vfs-http` | `core/crates/pa-vfs-http` | 3 | Media behind plain HTTP links (NET-018): a byte-range HTTP file for pa-vfs, the link policy that keeps playlists from reaching into the LAN or the device, .strm files and M3U/M3U8 playlists as a read-only source |
| `pa-vfs-nfs` | `core/crates/pa-vfs-nfs` | 1 | NFS backend of pa-vfs: a small read-only NFSv3 and NFSv4.0 client over TCP, no mount and no libnfs (NET-005) |
| `pa-vfs-sftp` | `core/crates/pa-vfs-sftp` | 4 | SFTP backend of pa-vfs: russh + russh-sftp, host key pinned on first use (TOFU), password, keyboard-interactive and key auth, pipelined positional reads (NET-006) |
| `pa-vfs-smb` | `core/crates/pa-vfs-smb` | 0 | SMB2/3 backend of pa-vfs over libsmb2: NTLMSSP, signing, SMB3 encryption, pooled connections, read-ahead with parallel prefetch (NET-003) |
| `pa-vfs-webdav` | `core/crates/pa-vfs-webdav` | 7 | WebDAV backend of pa-vfs: PROPFIND listing, Range reads with read-ahead, Basic and Digest auth, redirects, TLS pinning (NET-004) |

<!-- END GENERATED: crate-graph -->
