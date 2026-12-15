<!-- SPDX-License-Identifier: MPL-2.0 -->

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/brand/export/logo/lockup-dark.png">
    <img alt="Kinolune" src="design/brand/export/logo/lockup-light.png" width="420">
  </picture>
</p>

<h3 align="center">A free media player for your home</h3>

<p align="center">Movies, shows, anime, music and Twitch — on your computer, phone and TV.<br>Your library stays yours: everything essential runs locally and for free.</p>

<p align="center">
  <a href="https://github.com/DenisHumen/kinolune/releases?q=app-v&expanded=true"><img alt="Latest release" src="https://img.shields.io/github/v/release/DenisHumen/kinolune?include_prereleases&amp;label=release&amp;color=8b2942"></a>
  <a href="LICENSE"><img alt="License MPL-2.0" src="https://img.shields.io/badge/license-MPL--2.0-blue.svg"></a>
  <a href="https://github.com/DenisHumen/kinolune/actions/workflows/rust.yml"><img alt="Rust" src="https://github.com/DenisHumen/kinolune/actions/workflows/rust.yml/badge.svg"></a>
  <a href="https://github.com/DenisHumen/kinolune/actions/workflows/flutter.yml"><img alt="Flutter" src="https://github.com/DenisHumen/kinolune/actions/workflows/flutter.yml/badge.svg"></a>
  <a href="https://github.com/DenisHumen/kinolune/actions/workflows/hygiene.yml"><img alt="Hygiene" src="https://github.com/DenisHumen/kinolune/actions/workflows/hygiene.yml/badge.svg"></a>
  <a href="https://reuse.software/"><img alt="REUSE" src="https://img.shields.io/badge/REUSE-compliant-green"></a>
</p>

<p align="center">
  <a href="https://kinolune.com"><b>kinolune.com</b></a> ·
  <a href="https://github.com/DenisHumen/kinolune/releases?q=app-v&expanded=true">Download</a> ·
  <a href="docs/user/README.md">User guide</a> ·
  <a href="https://github.com/DenisHumen/kinolune/discussions">Discussions</a>
</p>

<p align="center"><a href="README.md">Русский</a> · <b>English</b></p>

<p align="center">
  <img alt="Kinolune home screen" src="docs/screenshots/readme/desktop-home.png" width="860">
</p>

## ✨ Features

| | |
|---|---|
| 🎬 **Library** | Movies, shows and anime are recognised on their own — from file and folder names, no manual tagging. Posters, plots, cast, seasons. |
| ▶️ **Player** | Almost any format, 4K and HDR, audio passthrough, subtitles, skip intro and credits, “Next episode”. |
| 📂 **Sources** | Local folders, SMB, NFS, WebDAV, cloud drives, Plex, Jellyfin, Emby and your own Kinolune server. Devices on your home network are found automatically. |
| 🎵 **Music** | mp3, FLAC, ALAC, Opus, DSD; gapless playback, lyrics, mixes. |
| 📺 **Twitch** | Live streams with chat, several streams at once, favourite channels, recordings and a stream archive. |
| 🔄 **All your devices** | Continue watching on any of your devices: progress syncs over your home network. Profiles, kids mode, PIN. |
| 🌍 **Languages** | Ukrainian, Russian and English interface. |

## 🖼 Screenshots

<table>
  <tr>
    <td><img alt="Movie page" src="docs/screenshots/readme/desktop-movie-detail.png"></td>
    <td><img alt="Show page" src="docs/screenshots/readme/desktop-show-detail.png"></td>
  </tr>
  <tr>
    <td align="center">Movie page</td>
    <td align="center">Show page</td>
  </tr>
  <tr>
    <td><img alt="Music" src="docs/screenshots/readme/desktop-music.png"></td>
    <td><img alt="Twitch" src="docs/screenshots/readme/desktop-twitch.png"></td>
  </tr>
  <tr>
    <td align="center">Music</td>
    <td align="center">Twitch</td>
  </tr>
</table>

<p align="center"><img alt="Movies" src="docs/screenshots/readme/desktop-movies.png" width="860"></p>

<sub>Taken with the demo library: Blender Foundation open films (Sintel, Spring, Cosmos Laundromat, Tears of Steel, Big Buck Bunny, Coffee Run, Caminandes); posters and stills © Blender Foundation, [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/) and [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), via Wikimedia Commons; the rest is drawn in code. Phone and Apple TV screenshots are coming.</sub>

## 🔒 Privacy

The app runs on your devices: the library, history and progress stay there, requests to TMDB and other services go straight from your device, and there are no ads or trackers. Details — in the [privacy policy](docs/legal/privacy-policy.md).

**Kinolune+** is a paid subscription for what needs our backend: instant notifications, reaching your server away from home through our relay, cloud sync and accounts. Without it those features are off; everything local always works, for free.

## 🧭 Platforms and status

🚧 **Early alpha builds.** Expect bugs — please report them in [Issues](https://github.com/DenisHumen/kinolune/issues).

| Platform | State |
|---|---|
| 🐧 Linux (x86_64, ARM64) | alpha: apt, dnf, AppImage, `.tar.gz` |
| 🪟 Windows | alpha: installer |
| 🍎 macOS (Apple Silicon, Intel) | alpha: `.dmg` |
| 🤖 Android, Android TV | alpha: `.apk` |
| 📱 iPhone, iPad | in development |
| 📺 Apple TV | in development |
| 🖥 Your own server (Docker, systemd) | alpha |
| 💿 Kinolune OS (NAS distro) | planned |

What is in progress — [docs/STATUS.md](docs/STATUS.md) (Russian); the plan — [docs/roadmap/plan.md](docs/roadmap/plan.md), tasks — [docs/tasks/](docs/tasks/); live progress — [the `progress` branch](https://github.com/DenisHumen/kinolune/blob/progress/README.md).

## 📦 Install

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

## 🏠 Your own server (optional)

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

## 🚀 How to use

1. Open Kinolune and add a source: **Settings → Sources → Add**. A Kinolune server, SMB shares and Plex/Jellyfin/Emby on your home network are found automatically.
2. Your own server is set up right from the app: find it → become its owner → pick folders → scan.
3. The library is recognised on its own; movies, shows and anime appear on Home. Watch progress syncs between your devices on your home network.
4. Twitch lives under **Streams**; sign in from the Twitch settings or from your phone.
5. Reaching your server away from home — **Settings → Server → Remote access** (off by default).

Full guide — [docs/user/](docs/user/README.md).

## 🤝 Contributing

Pull requests are welcome — see [CONTRIBUTING](.github/CONTRIBUTING.md) and the [code of conduct](.github/CODE_OF_CONDUCT.md). AI agents — [AGENTS.md](AGENTS.md). Questions and ideas — in [Discussions](https://github.com/DenisHumen/kinolune/discussions). Vulnerabilities — privately only, see [SECURITY](.github/SECURITY.md).

How work is organised: one task is one file in [`docs/tasks/`](docs/tasks/) and one `feat/<ID>-…` branch; when you take a task, open a draft PR with `[<ID>]` in the title right away. Live device checks follow the files in [`docs/checks/`](docs/checks/README.md).

<details>
<summary><b>Repository layout</b></summary>

| Directory | Contents |
|---|---|
| [`core/`](core/) | Rust core: sources, recognition, library, sync |
| [`clients/`](clients/) | Flutter app and native players (Android, Apple, desktop) |
| [`server/`](server/) | media server |
| [`distro/`](distro/) | Kinolune OS — the NAS distro |
| [`packaging/`](packaging/) | packages and installers |
| [`design/`](design/) | brand, tokens, icons |
| [`config/`](config/) | signed remote config |
| [`tools/`](tools/) | library builds, releases, QA and test media, roadmap |
| [`docs/`](docs/) | documentation, ADRs, plans, tasks |

</details>

## 📚 Documentation

- [docs/user/](docs/user/README.md) — user guide: install, sources, recognition, player
- [docs/STRATEGY.md](docs/STRATEGY.md) — strategy and key decisions
- [docs/roadmap/plan.md](docs/roadmap/plan.md) and [docs/tasks/](docs/tasks/) — plan and tasks
- [docs/adr/](docs/adr/) — architecture decision records
- [docs/dev/architecture.md](docs/dev/architecture.md) — architecture for developers
- [docs/research/](docs/research/) — research
- [docs/legal/privacy-policy.md](docs/legal/privacy-policy.md) — privacy policy

## 💜 Support

Donation platforms are still being set up; once they are, links will be here and on the **Sponsor** button. Bug reports, misrecognition examples and pull requests already help a lot — and a Kinolune+ subscription funds development and unlocks the cloud features.

## ⚖️ License

Code — [MPL-2.0](LICENSE). The project follows the [REUSE](https://reuse.software/) specification: every file's licence is in its header or in [REUSE.toml](REUSE.toml), licence texts are in [LICENSES/](LICENSES/).

Kinolune is not affiliated with Infuse/Firecore, Plex, Jellyfin, Emby, Twitch, TMDB or other services mentioned; their names belong to their owners.
