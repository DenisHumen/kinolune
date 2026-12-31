<!-- SPDX-License-Identifier: MPL-2.0 -->

<p align="right"><b>English</b> &nbsp;·&nbsp; <a href="README.uk.md">Українська</a> &nbsp;·&nbsp; <a href="README.ru.md">Русский</a></p>

<img alt="Kinolune. Your own films, on every screen at home. Below, the home page of the app: a film, a Play button and the films you started." src="docs/readme/en/hero.svg" width="100%">

**Kinolune is a home media player for people who keep their own films, series and music.** It works out what each file is, finds the posters and descriptions, and plays everything on the computer, the phone and the TV. It is free and open source, and it works without a cloud or an account.

<p>
  <a href="#download"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/readme/en/download-dark.svg"><img alt="Download" src="docs/readme/en/download-light.svg" height="46"></picture></a>
  &nbsp;
  <a href="docs/user/README.md"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/readme/en/guide-dark.svg"><img alt="Read the guide" src="docs/readme/en/guide-light.svg" height="46"></picture></a>
</p>

<sub>Windows, macOS, Linux, Android and Android TV. Early alpha: some things may not work yet. &nbsp;[kinolune.com](https://kinolune.com)</sub>

<br>

## Your files become a library

Show Kinolune where your files are. It recognises films, series and anime by their file names and brings posters, overviews, seasons and episodes. You do not have to rename anything.

The files stay where they are: in folders on the computer, on a NAS over SMB or NFS, on WebDAV or a cloud drive, or in a Plex, Jellyfin or Emby library. [Adding your files](docs/user/en/02-sources.md)

<img alt="The Movies page: posters of the library with filters" src="docs/readme/en/library.webp" width="100%">

<br>

## Press Play

It goes on from where you stopped, even if that was on another device. It plays 4K and HDR, shows built-in subtitles and picks up the ones lying next to the file. It can skip the intro and start the next episode. [Watching](docs/user/en/06-playback.md)

<img alt="A film playing: the controls, the volume and a time line with chapters" src="docs/readme/en/player.webp" width="100%">

<br>

## One library, every screen

Start a film on the TV and finish it on the phone. Devices at home find each other and share watch progress directly, over your own network. The phone can also be a remote control and type for the TV. [Devices, TV and remote](docs/user/en/10-devices-and-tv.md)

<img alt="The same film to resume on a TV and on a phone" src="docs/readme/en/screens.webp" width="100%">

<br>

## Music and live streams, too

**Music** lives next to your films: FLAC albums without gaps between tracks, lyrics that scroll along with the song, and audiobooks that remember your place. [Music and audiobooks](docs/user/en/07-music-and-audiobooks.md)

**Twitch:** live streams with chat, past broadcasts, and several streams on one screen. The section is hidden until you turn it on in Settings. [Twitch in Kinolune](docs/user/en/08-twitch.md)

<img alt="The Music page with recent albums, and the Streams page with live channels" src="docs/readme/en/sound.webp" width="100%">

<br>

## What you watch stays at home

No account is needed. There are no ads, and we do not see what you watch. Your devices talk to each other directly, and your library and passwords stay on them.

<img alt="A house: the phone, the computer, the TV and the server are connected directly" src="docs/readme/en/house.svg" width="100%">

Once a day the app tells us that it is installed: the platform, the version and a random number for that day. [You can turn it off, and here is every service the app contacts](docs/user/en/11-privacy.md).

<br>

## Download

| Your device | What to take |
|---|---|
| **Windows, macOS, Android, Android TV** | [Latest release](https://github.com/DenisHumen/kinolune/releases?q=app-v&expanded=true) |
| **Linux** | [apt, dnf or AppImage](docs/user/en/01-install.md#linux) |
| **iPhone, iPad, Apple TV** | In preparation |

[Which file to choose and how to install it](docs/user/en/01-install.md). These are early alpha versions, and some things may not work yet. If you find a bug, [tell us about it](https://github.com/DenisHumen/kinolune/issues).

### Your own server

You do not need one: the app reads folders and a NAS by itself. A server gives all your devices one shared library that is always on. One command on Linux, or on a Mac with Docker Desktop, and the apps at home find it themselves:

```sh
curl -fsSL https://kinolune.com/install.sh | sh -s -- --docker
```

[Setting up the server](docs/user/en/13-server.md)

### Kinolune OS

A whole system for a home server. You install it on a separate computer with disks, and it becomes the media library for every screen in the house.

- **Disks by goal.** Combine them for more space, a mirror or more safety.
- **Disk health.** It watches the disks and helps you replace a failed one.
- **Updates with a way back.** The system updates as a whole and returns to the previous version if something goes wrong.
- **Run from a browser.** You set it up and manage it on its own page.

It is an alpha, and the installer erases the disk you choose. [What is there and how to install it](docs/user/en/14-nas-os.md)

<br>

## Kinolune+

**Everything that runs at home is free forever.** The subscription is only for what goes through our server.

<img alt="Away from home the phone reaches the home server through the encrypted relay of Kinolune+" src="docs/readme/en/away.svg" width="100%">

| At home, free forever | Kinolune+ |
|---|---|
| Your library and playback | Access to your server away from home |
| Your own server | Instant notifications |
| Sync between devices on your network | Cloud sync |

An account is optional, for Kinolune+. The relay is not switched on for everybody yet, and there are [free ways to reach your server](docs/user/en/13-server.md#free-access-away-from-home) that you set up yourself.

<br>

## Take part

Bug reports, translations and code are welcome: start with [how to help](.github/CONTRIBUTING.md).

[Discussions](https://github.com/DenisHumen/kinolune/discussions) · [Tasks](docs/tasks/) · [Plan and progress](docs/roadmap/plan.md) · [Architecture](docs/dev/architecture.md) · [Build it yourself](docs/dev/setup.md) (in Russian) · [Rules for AI agents](AGENTS.md)

<br>

<img alt="Kinolune" src="docs/readme/closing.svg" width="100%">

<sub>Code under [MPL-2.0](LICENSE), file licences per [REUSE](https://reuse.software/). The pictures show a demo library with open films © Blender Foundation ([CC BY](https://creativecommons.org/licenses/)). Kinolune is not affiliated with Plex, Jellyfin, Emby, Twitch or TMDB.</sub>
