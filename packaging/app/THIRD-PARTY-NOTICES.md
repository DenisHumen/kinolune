<!-- SPDX-License-Identifier: MPL-2.0 -->
# Kinolune — third-party notices

Kinolune is licensed under the Mozilla Public License 2.0 (`LICENSE`).
Source code: https://github.com/DenisHumen/kinolune

## Flutter and Dart packages

The Flutter engine, framework and every Dart package compiled into the app list
their licences in `licenses/FLUTTER-NOTICES.txt` (Linux) and on the
“Licences” page inside the app (all platforms).

## Rust crates (the Kinolune core)

The core of the app (`pa_core` in the Flutter apps, `PACore` on Apple) is
written in Rust and statically links several hundred open-source crates under
permissive licences (MIT, Apache-2.0, BSD, ISC, Zlib, Unicode-3.0, MPL-2.0 and
similar; no GPL or LGPL code). `RUST-CRATES.md` lists every one of them with
its licence and the licence and notice files from its source package;
`DEPENDENCIES.md` lists all dependencies of the release (Rust, Dart, native
libraries) with their licences. Both are generated for every release by
`tools/legal/licence_audit.py`.

## Media playback (libmpv, FFmpeg)

Playback uses [media_kit](https://github.com/media-kit/media-kit) on top of
libmpv and FFmpeg. The app ships our own LGPL build of both, made from the
recipes in [`tools/mpv`](https://github.com/DenisHumen/kinolune/tree/main/tools/mpv)
and [`tools/ffmpeg`](https://github.com/DenisHumen/kinolune/tree/main/tools/ffmpeg):
mpv configured with `-Dgpl=false`, FFmpeg licensed LGPL-2.1-or-later (no GPL,
nonfree or version3 code), each as separate shared libraries.

- **Android** (APK): `lib/<abi>/libmpv.so`, `libavcodec.so`, `libavfilter.so`,
  `libavformat.so`, `libavutil.so`, `libswresample.so`, `libswscale.so` and the
  media_kit JNI helper `libmediakitandroidhelper.so` (MIT).
- **Linux** (tar.gz, AppImage): `lib/libmpv.so.2` and the FFmpeg libraries next
  to the app; their licence texts and build record are in `licenses/libmpv/`.
- **Windows** (zip): `libmpv-2.dll` and the FFmpeg DLLs next to `Kinolune.exe`;
  licence texts and build record in `licenses/libmpv/`. Video is drawn through
  [ANGLE](https://chromium.googlesource.com/angle/angle) (`libEGL.dll`,
  `libGLESv2.dll`, BSD-3-Clause; `licenses/ANGLE/`).

The versions and licences of every component are listed in the release notes
and in `LIBMPV-COMPONENTS.md`. The corresponding source (all upstream tarballs,
build recipes and patches) is attached to the same GitHub Release
(`kinolune-<version>-libmpv-sources.tar.xz`). You may rebuild the libraries and
replace them: in the APK (then re-sign it with your own key) or in the Linux
bundle's `lib/` directory.

Licence texts for these components are in `licenses/` (SPDX texts) and
`licenses/libmpv/` (the upstream files):

| File | Used by |
|---|---|
| `LGPL-2.1-or-later.txt` | mpv (built with `-Dgpl=false`), libplacebo, FFmpeg, GNU FriBidi |
| `BSD-2-Clause.txt` | dav1d |
| `ISC.txt` | libass |
| `MIT.txt` | HarfBuzz, fast_float, glad, media_kit JNI helper, libdisplay-info (Linux) |
| `Apache-2.0.txt` | Vulkan-Headers (declarations only), glad-generated loader, AndroidX Media3 and its FFmpeg extension (Android) |
| `FTL.txt` | FreeType |

## Media3 player and its FFmpeg audio extension (Android)

On Android the app can play video with [AndroidX Media3](https://github.com/androidx/media)
(Apache-2.0, `licenses/Apache-2.0.txt`). Its FFmpeg audio extension decodes
TrueHD, DTS and other formats the device has no decoder for. We build it from
the pinned androidx/media sources with the recipe in
[`tools/media3-ffmpeg`](https://github.com/DenisHumen/kinolune/tree/main/tools/media3-ffmpeg):

- **Android** (APK): `lib/<abi>/libffmpegJNI.so` (Apache-2.0) and the
  extension's Java classes. It links the LGPL FFmpeg libraries listed above
  (`libavcodec.so`, `libswresample.so`, `libavutil.so`) dynamically and contains
  no FFmpeg code of its own, so replacing those libraries also replaces what
  the extension uses.

## SMB client (libsmb2)

SMB network sources use [libsmb2](https://github.com/sahlberg/libsmb2)
(LGPL-2.1-or-later), our own shared build from the recipe in
[`tools/libsmb2`](https://github.com/DenisHumen/kinolune/tree/main/tools/libsmb2)
(no Kerberos, no other dependencies). The app does not link it: the core
loads it at run time when an SMB source is opened.

- **Android** (APK): `lib/<abi>/libsmb2.so`.
- **Linux** (tar.gz, AppImage): `lib/libsmb2.so.7`; its licence texts
  (`libsmb2-COPYING`, `libsmb2-LICENCE-LGPL-2.1.txt`) and build record are in
  `licenses/libsmb2/`.
- **Windows** (zip): `libsmb2.dll` next to `Kinolune.exe`; licences in
  `licenses/libsmb2/`.

The corresponding source (the upstream tarball, our build recipe and patches)
is attached to the same GitHub Release
(`kinolune-<version>-libsmb2-sources.tar.xz`). You may rebuild the library
with `tools/libsmb2/build.sh <target>` and replace it: in the APK (then re-sign
it with your own key) or in the Linux bundle's `lib/` directory.

## Metadata

This product uses the TMDB API but is not endorsed or certified by TMDB.

## Anime database (anime-offline-database, ODbL)

Contains information from anime-offline-database
(<https://github.com/cedya77/anime-offline-database>, continuation of
<https://github.com/manami-project/anime-offline-database>), made available
under the Open Database License v1.0
(<https://opendatacommons.org/licenses/odbl/1-0/>); its contents under the
Database Contents License v1.0. The app ships a derived database
(`assets/anime-db/anime-offline-ids.jsonl.zst`, zstd-compressed JSONL, next to
the upstream `LICENSE.anime-offline-database`), which is itself under the
ODbL v1.0. It is rebuilt from the pinned upstream release by
`tools/anime-mappings/build.sh` and updated on the device from the upstream
releases. Episode mappings from Anime-Lists are downloaded by the device from
upstream and are not distributed with the app.
