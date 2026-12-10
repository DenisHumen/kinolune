<!-- SPDX-License-Identifier: MPL-2.0 -->

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/brand/export/logo/lockup-dark.png">
    <img alt="Kinolune" src="design/brand/export/logo/lockup-light.png" width="420">
  </picture>
</p>

<p align="center"><b>A free media player for your home: movies, TV shows, anime, music and Twitch on all your devices — no cloud, no accounts.</b></p>

<p align="center">
  <a href="https://kinolune.com"><img alt="Website kinolune.com" src="https://img.shields.io/badge/site-kinolune.com-8b2942"></a>
  <a href="LICENSE"><img alt="License: MPL-2.0" src="https://img.shields.io/badge/license-MPL--2.0-blue.svg"></a>
  <a href="https://github.com/DenisHumen/kinolune/actions/workflows/rust.yml"><img alt="Rust" src="https://github.com/DenisHumen/kinolune/actions/workflows/rust.yml/badge.svg"></a>
  <a href="https://github.com/DenisHumen/kinolune/actions/workflows/flutter.yml"><img alt="Flutter" src="https://github.com/DenisHumen/kinolune/actions/workflows/flutter.yml/badge.svg"></a>
  <a href="https://github.com/DenisHumen/kinolune/actions/workflows/hygiene.yml"><img alt="Hygiene" src="https://github.com/DenisHumen/kinolune/actions/workflows/hygiene.yml/badge.svg"></a>
  <a href="https://github.com/DenisHumen/kinolune/releases"><img alt="Latest release" src="https://img.shields.io/github/v/release/DenisHumen/kinolune?include_prereleases&amp;label=release"></a>
  <img alt="Platforms" src="https://img.shields.io/badge/platforms-Linux%20%7C%20Windows%20%7C%20macOS%20%7C%20Android-informational">
</p>

<p align="center">Website: <a href="https://kinolune.com"><b>kinolune.com</b></a></p>

<p align="center"><a href="README.md">Русский</a> · <b>English</b></p>

## Features

- a library of movies, TV shows and anime with accurate recognition from file and folder names;
- playback of almost any format, HDR/Dolby Vision, audio passthrough;
- sources: local folders, SMB, NFS, WebDAV, cloud drives, Plex/Jellyfin/Emby, our own media server;
- a music player (mp3, flac, alac, opus, dsd…), gapless playback, lyrics;
- a comfortable Twitch client: live streams with chat, VODs, favourite streamers;
- continue watching on any device, with no cloud: everything stays local;
- our own NAS Linux distribution with a simple installer and RAID.

The project runs no servers and has no accounts: the app runs on your devices, requests to TMDB and other services go directly from your device, and there is no telemetry. The product name is **Kinolune** (ADR-0011); the repository was called `project_alpha` until 2026-11-15, and GitHub redirects old links.

## Status

🚧 **Early alpha builds** for Linux, Windows, macOS and Android. Current progress: [docs/STATUS.md](docs/STATUS.md); the full plan: [docs/ROADMAP.md](docs/ROADMAP.md); live per-task progress: [the `progress` branch](https://github.com/DenisHumen/kinolune/blob/progress/README.md) (documents are in Russian).

## Install the app

All builds are on the [app releases page](https://github.com/DenisHumen/kinolune/releases?q=app-v&expanded=true) (the top one is the latest). These are alpha versions for now.

**Linux (Ubuntu 24.04+, Debian 13+, Mint 22+)** — a repository, updated with the system afterwards:

```sh
curl -fsSL https://denishumen.github.io/kinolune/apt/kinolune.sources | sudo tee /etc/apt/sources.list.d/kinolune.sources >/dev/null
sudo apt update && sudo apt install kinolune
```

**Linux (Fedora)**:

```sh
curl -fsSL https://denishumen.github.io/kinolune/rpm/kinolune.repo | sudo tee /etc/yum.repos.d/kinolune.repo >/dev/null
sudo dnf install kinolune
```

The commands are the same on x86_64 and ARM64. Other distributions: the AppImage or `.tar.gz` from the release. The embedded Twitch player (clips) needs GStreamer codecs: `sudo apt install gstreamer1.0-libav gstreamer1.0-plugins-bad` (Fedora: `gstreamer1-plugin-libav gstreamer1-plugin-openh264`).

**Windows** — the `kinolune-*-windows-x64-setup.exe` installer, **macOS** — `kinolune-*-macos-arm64.dmg` (Apple Silicon) or `macos-x86_64.dmg` (Intel), **Android and Android TV** — `kinolune-*-android-arm64-v8a.apk` (older devices: `armeabi-v7a`). All from the [latest release](https://github.com/DenisHumen/kinolune/releases?q=app-v&expanded=true). On Windows, macOS and Linux (AppImage, `.tar.gz`) the app updates itself.

## Your own server (optional)

The Kinolune server keeps the library on one computer or NAS and serves it to every device at home: shared progress, transcoding, «optimize for download». The app also works without it — with folders, SMB, NFS, WebDAV and clouds directly.

**Docker (Linux amd64 and arm64)** — the `ghcr.io/denishumen/kinolune-server:latest` image always points to the latest release:

```sh
curl -fsSLO https://raw.githubusercontent.com/DenisHumen/kinolune/main/packaging/server/docker/compose.yaml
KINOLUNE_MEDIA=/path/to/media docker compose up -d
```

Update: `docker compose pull && docker compose up -d`. Logs: `docker compose logs -f`. The server keeps its secrets key in a separate volume — how to save it: [packaging/server/README.md](packaging/server/README.md#docker).

**A systemd service in one command (Linux)** — the script takes the latest server release, checks the checksums and installs a service that starts at boot:

```sh
curl -fsSL https://raw.githubusercontent.com/DenisHumen/kinolune/main/packaging/server/install-server.sh | sudo sh
```

Run the same command again to update. To remove the service and keep the library and settings:

```sh
curl -fsSL https://raw.githubusercontent.com/DenisHumen/kinolune/main/packaging/server/install-server.sh | sudo sh -s -- --uninstall
```

(`sh -s` reads the script from `curl`; everything after `--` goes to the script itself.) All options: `... | sudo sh -s -- --help`.

The server port is 8487/tcp, discovery uses mDNS (5353/udp); by default the server is reachable from the home network only. More: [docs/user/en/13-server.md](docs/user/en/13-server.md).

## How to use

1. Open Kinolune and add a source: **Settings → Sources → Add**. A Kinolune server, an SMB NAS and Plex/Jellyfin/Emby on the home network are found automatically.
2. Your own server is set up right from the app: find → become the owner → pick folders → scan.
3. The library is recognized automatically; movies, shows and anime appear on Home. Watch progress syncs between your devices without a cloud.
4. Twitch is in **Streams**; sign in from the Twitch settings.
5. Reaching your server away from home: **Settings → Server → Remote access** (off by default).

Full user guide: [docs/user/](docs/user/README.md).

## Contributing

Pull requests are welcome: see [CONTRIBUTING](.github/CONTRIBUTING.md) (English summary at the end) and the [Code of Conduct](.github/CODE_OF_CONDUCT.md). AI agents: see [AGENTS.md](AGENTS.md). Questions and ideas go to [Discussions](https://github.com/DenisHumen/kinolune/discussions). Report vulnerabilities privately only, see [SECURITY](.github/SECURITY.md).

Where things live:

| Directory | What's inside |
|---|---|
| [`core/`](core/) | Rust core: sources, recognition, library, sync |
| [`clients/`](clients/) | the Flutter app and native players (Android, Apple, desktop) |
| [`server/`](server/) | the media server |
| [`distro/`](distro/) | Kinolune OS, the NAS distribution |
| [`packaging/`](packaging/) | packages and installers |
| [`design/`](design/) | brand, tokens, icons |
| [`config/`](config/) | the signed remote config |
| [`tools/`](tools/) | library builds, releases, QA and test media, roadmap |
| [`docs/`](docs/) | documentation, ADRs, plans |

## Donate

Donation platforms are still being set up; once they are live, links will appear here and on the repository's **Sponsor** button. Bug reports, wrong-match examples and pull requests already help a lot.

## Documentation

Most documentation is in Russian for now; the user guide is in Russian and English.

- [docs/user/](docs/user/README.md): user guide in Russian and English (installing, sources, recognition, playback)
- [docs/STRATEGY.md](docs/STRATEGY.md): strategy and key decisions
- [docs/ROADMAP.md](docs/ROADMAP.md): detailed plan and task checklist
- [docs/adr/](docs/adr/): architecture decision records
- [docs/dev/architecture.md](docs/dev/architecture.md): architecture for developers
- [docs/research/](docs/research/): research notes
- [docs/legal/privacy-policy.md](docs/legal/privacy-policy.md): privacy policy

## License

Code is licensed under [MPL-2.0](LICENSE). The repository follows the [REUSE](https://reuse.software/) specification: each file's licence is in its header or in [REUSE.toml](REUSE.toml), licence texts are in [LICENSES/](LICENSES/).

Kinolune is not affiliated with Infuse/Firecore, Plex, Jellyfin, Emby, Twitch, TMDB or any other service mentioned; their names belong to their owners.
