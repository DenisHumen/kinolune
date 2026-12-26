<!-- SPDX-License-Identifier: MPL-2.0 -->

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/brand/export/logo/lockup-dark.png">
    <img alt="Kinolune" src="design/brand/export/logo/lockup-light.png" width="340">
  </picture>
</p>

<p align="center"><b>A home media player that sorts out your library on its own and plays it on every screen in the house.</b><br>
Free and open source; works without a cloud or an account.</p>

<p align="center">
  <a href="https://github.com/DenisHumen/kinolune/releases?q=app-v&expanded=true">Download</a> &nbsp;·&nbsp;
  <a href="https://kinolune.com">kinolune.com</a> &nbsp;·&nbsp;
  <a href="docs/user/README.md">User guide</a> &nbsp;·&nbsp;
  <a href="README.md">Русский</a>
</p>

<p align="center">
  <a href="https://github.com/DenisHumen/kinolune/releases?q=app-v&expanded=true"><img alt="release" src="https://img.shields.io/github/v/release/DenisHumen/kinolune?include_prereleases&amp;label=release&amp;color=3a3a3d"></a>
  <a href="LICENSE"><img alt="MPL-2.0" src="https://img.shields.io/badge/license-MPL--2.0-3a3a3d.svg"></a>
  <a href="https://github.com/DenisHumen/kinolune/actions/workflows/flutter.yml"><img alt="Flutter" src="https://github.com/DenisHumen/kinolune/actions/workflows/flutter.yml/badge.svg"></a>
  <a href="https://github.com/DenisHumen/kinolune/actions/workflows/rust.yml"><img alt="Rust" src="https://github.com/DenisHumen/kinolune/actions/workflows/rust.yml/badge.svg"></a>
</p>

<p align="center"><img alt="Kinolune home on a computer" src="docs/screenshots/readme/desktop-home.png" width="900"></p>

## What it does

- **Recognises films, series and anime by their file names** and fetches posters, overviews, seasons and episodes itself. No renaming needed.
- **Takes files from anywhere:** folders on the computer, a NAS over SMB and NFS, WebDAV, cloud drives, Plex, Jellyfin and Emby libraries.
- **Plays whatever is in the library:** 4K and HDR, external and built-in subtitles, intro skipping, resuming where you stopped on another device.
- **Music:** gapless FLAC, song lyrics.
- **Twitch:** live streams with chat and past broadcasts, several streams at once.
- **Your data stays with you:** no account needed, no ads, and we do not see what you watch. Devices at home find each other and share watch progress directly.
- **What we know:** once a day the app tells us that it is installed: platform, version and a random number for that day, [and you can turn it off](docs/user/en/11-privacy.md). An account is optional, for Kinolune+.

<table>
  <tr>
    <td width="50%"><img alt="Film page" src="docs/screenshots/readme/desktop-movie-detail.png"></td>
    <td width="50%"><img alt="Series page" src="docs/screenshots/readme/desktop-show-detail.png"></td>
  </tr>
  <tr>
    <td width="50%"><img alt="Music" src="docs/screenshots/readme/desktop-music.png"></td>
    <td width="50%"><img alt="Twitch" src="docs/screenshots/readme/desktop-twitch.png"></td>
  </tr>
  <tr>
    <td width="50%"><img alt="Home on Apple TV" src="docs/screenshots/readme/tv-home.png"></td>
    <td width="50%"><img alt="Movie page on Apple TV" src="docs/screenshots/readme/tv-movie-detail.png"></td>
  </tr>
  <tr>
    <td width="50%"><img alt="Player on Apple TV" src="docs/screenshots/readme/tv-player.png"></td>
    <td width="50%"><img alt="Episode page on Apple TV" src="docs/screenshots/readme/tv-episode.png"></td>
  </tr>
</table>

<table>
  <tr>
    <td width="25%"><img alt="Home on iPhone" src="docs/screenshots/readme/phone-home.png"></td>
    <td width="25%"><img alt="Film page on iPhone" src="docs/screenshots/readme/phone-movie-detail.png"></td>
    <td width="25%"><img alt="Library on iPhone" src="docs/screenshots/readme/phone-library.png"></td>
    <td width="25%"><img alt="Music on iPhone" src="docs/screenshots/readme/phone-music.png"></td>
  </tr>
  <tr>
    <td width="25%"><img alt="Home on Android" src="docs/screenshots/readme/android-home.png"></td>
    <td width="25%"><img alt="Film page on Android" src="docs/screenshots/readme/android-movie-detail.png"></td>
    <td width="25%"><img alt="Library on Android" src="docs/screenshots/readme/android-library.png"></td>
    <td width="25%"><img alt="Music on Android" src="docs/screenshots/readme/android-music.png"></td>
  </tr>
</table>

## Download

| Where | How |
|---|---|
| Windows, macOS, Android, Android TV | [latest release](https://github.com/DenisHumen/kinolune/releases?q=app-v&expanded=true) |
| Linux | apt, dnf or AppImage — [instructions](docs/user/en/01-install.md#linux) |
| iPhone, iPad, Apple TV | in preparation |
| Your own server | Linux and Mac: `curl -fsSL https://kinolune.com/install.sh \| sh -s -- --docker` ([details](docs/user/en/13-server.md)); or [Kinolune OS](docs/user/en/14-nas-os.md), a system for a separate computer with disks |

These are early alpha versions, and some things may not work yet. If you find a bug, [tell us about it](https://github.com/DenisHumen/kinolune/issues).

## Kinolune OS

Kinolune OS is a system for a home server. You install it on a separate computer with disks, and it becomes the media library for every screen in the house.

- Disks are combined into pools by goal: more space, mirror or safer.
- It watches disk health and helps replace a failed disk.
- It updates as a whole and goes back to the previous version if something goes wrong.
- You set it up in a browser.

Status: alpha — [what is there and how to install it](docs/user/en/14-nas-os.md).

## Kinolune+

Everything that runs at home is free forever. A Kinolune+ subscription is only for what goes through our server:

- instant notifications;
- access to your server away from home;
- cloud sync.

## Contributing

[How to help](.github/CONTRIBUTING.md) · [build it yourself](docs/dev/setup.md) (in Russian) · [tasks](docs/tasks/) · [plan and progress](docs/roadmap/plan.md) · [discussions](https://github.com/DenisHumen/kinolune/discussions) · [architecture](docs/dev/architecture.md) · [rules for AI agents](AGENTS.md)

---

<sub>Code under [MPL-2.0](LICENSE), file licences per [REUSE](https://reuse.software/). Screenshots show a demo library with open films © Blender Foundation ([CC BY](https://creativecommons.org/licenses/)). Kinolune is not affiliated with Plex, Jellyfin, Emby, Twitch or TMDB.</sub>
