// SPDX-License-Identifier: MPL-2.0
//
// Our own licence notices for the licence page (About → Licenses). The
// Flutter tool adds the pub packages' licences itself (NOTICES asset).
// Registered from KinoluneApp, not only from main(), so every way of
// building the app (tests, screenshot tooling) shows them (UI-023).
// Licence texts stay in English (legal notices, shown verbatim).

import 'package:flutter/foundation.dart';

import 'branding.dart';
import 'fakes/open_films.dart' show kOpenFilmsNotice;

bool _registered = false;

/// Adds the app's licence entries to [LicenseRegistry]; safe to call twice.
void registerAppLicenses() {
  if (_registered) return;
  _registered = true;
  LicenseRegistry.addLicense(_appLicenses);
}

Stream<LicenseEntry> _appLicenses() async* {
  yield const LicenseEntryWithLineBreaks(
    [kAppName],
    '$kAppName is licensed under the Mozilla Public License, v. 2.0. '
    'You can obtain a copy at https://mozilla.org/MPL/2.0/.\n\n'
    'Source code: $kRepoUrl',
  );
  yield const LicenseEntryWithLineBreaks(['TMDB'], kTmdbNotice);
  yield const LicenseEntryWithLineBreaks([
    'Blender Foundation open films',
  ], kOpenFilmsNotice);
  yield const LicenseEntryWithLineBreaks(
    ['Inter'],
    'Inter Variable font. Copyright (c) 2016 The Inter Project Authors '
    '(https://github.com/rsms/inter). Licensed under the SIL Open Font '
    'License, Version 1.1 (https://openfontlicense.org).',
  );
  // DSN-050: the optics of the liquid glass shader are ported from it.
  yield const LicenseEntryWithLineBreaks([
    'Liquid Glass UI',
  ], kLiquidGlassNotice);
  yield const LicenseEntryWithLineBreaks(
    ['libmpv', 'FFmpeg'],
    '$kAppName plays media with libmpv (https://mpv.io) and FFmpeg '
    '(https://ffmpeg.org), used as separate shared libraries under the GNU '
    'Lesser General Public License v2.1 or later. Only LGPL builds are used. '
    'You may replace these libraries with your own builds. Source code: '
    'https://github.com/mpv-player/mpv and https://git.ffmpeg.org/ffmpeg.git; '
    'build scripts: $kRepoUrl.',
  );
  // PLAY-AND-004: the Media3 player (beta, Android) and its FFmpeg audio
  // extension, built from the androidx/media sources on our LGPL FFmpeg.
  yield const LicenseEntryWithLineBreaks(
    ['AndroidX Media3', 'Media3 FFmpeg extension'],
    'On Android, $kAppName plays media with AndroidX Media3 '
    '(https://github.com/androidx/media), licensed under the Apache License, '
    'Version 2.0 (https://www.apache.org/licenses/LICENSE-2.0). Its FFmpeg '
    'audio extension (libffmpegJNI.so and its Java classes) is built from the '
    'same sources (build recipe: $kRepoUrl/tree/main/tools/media3-ffmpeg) and '
    'uses the LGPL FFmpeg libraries above as separate shared libraries.',
  );
  yield const LicenseEntryWithLineBreaks(
    ['libsmb2'],
    '$kAppName reads SMB network shares with libsmb2 '
    '(https://github.com/sahlberg/libsmb2), a separate shared library under '
    'the GNU Lesser General Public License v2.1 or later, loaded at run time. '
    'You may replace it with your own build. Build recipe: '
    '$kRepoUrl/tree/main/tools/libsmb2.',
  );
  // META-030: the bundled anime database (ODbL §4.2/§4.3 notice).
  yield const LicenseEntryWithLineBreaks(
    ['anime-offline-database'],
    'Contains information from anime-offline-database (cedya77, '
    'continuation of manami-project), made available under the Open '
    'Database License v1.0 (ODbL, https://opendatacommons.org/licenses/odbl/1-0/); '
    'its contents under the Database Contents License v1.0 '
    '(https://opendatacommons.org/licenses/dbcl/1-0/). '
    '$kAppName ships a derived database built from it '
    '(tools/anime-mappings/build.sh in $kRepoUrl), which is itself under the '
    'ODbL v1.0; the app updates it from the upstream releases. Upstream: '
    '$kAnimeOfflineDatabaseUrl and '
    'https://github.com/manami-project/anime-offline-database.\n\n'
    'Episode mappings from Anime-Lists (https://github.com/Anime-Lists/anime-lists) '
    'are downloaded by this device from upstream; they are not part of the app.',
  );
  yield const LicenseEntryWithLineBreaks(
    ['Third-party notices'],
    'The libraries shipped next to the app, their licences and where to get '
    'their corresponding source: $kThirdPartyNoticesUrl. The source archives '
    'are attached to every GitHub Release of $kAppName.',
  );
}

/// A native library shipped with the app under its own licence, shown in
/// About (UI-016). Matches packaging/app/THIRD-PARTY-NOTICES.md.
class NativeComponent {
  const NativeComponent({
    required this.name,
    required this.licence,
    required this.source,
    required this.recipe,
  });

  final String name;

  /// SPDX expression.
  final String licence;

  /// Upstream source code.
  final String source;

  /// Our build recipe in the repository.
  final String recipe;
}

/// LGPL libraries the app ships as separate shared libraries (ADR-0012,
/// LIB-019). The corresponding source of each release is attached to it.
const kNativeComponents = <NativeComponent>[
  NativeComponent(
    name: 'libmpv',
    licence: 'LGPL-2.1-or-later',
    source: 'https://github.com/mpv-player/mpv',
    recipe: '$kRepoUrl/tree/main/tools/mpv',
  ),
  NativeComponent(
    name: 'FFmpeg',
    licence: 'LGPL-2.1-or-later',
    source: 'https://git.ffmpeg.org/ffmpeg.git',
    recipe: '$kRepoUrl/tree/main/tools/ffmpeg',
  ),
  NativeComponent(
    name: 'libsmb2',
    licence: 'LGPL-2.1-or-later',
    source: 'https://github.com/sahlberg/libsmb2',
    recipe: '$kRepoUrl/tree/main/tools/libsmb2',
  ),
];

/// The anime database the app ships and updates (META-030, ODbL).
const kAnimeOfflineDatabaseUrl =
    'https://github.com/cedya77/anime-offline-database';

/// Where the corresponding source of the release is published.
const kReleasesUrl = '$kRepoUrl/releases';

/// MIT notice of Liquid Glass UI, whose optics the glass shader of
/// pa_design (shaders/liquid_glass.frag) is ported from.
const kLiquidGlassNotice =
    'Liquid Glass UI (https://github.com/bilalgursen/liquid-glass). '
    'MIT License. Copyright (c) 2026 Bilal Abdullah Gürşen. '
    'Permission is hereby granted, free of charge, to any person obtaining a copy '
    'of this software and associated documentation files (the "Software"), to deal '
    'in the Software without restriction, including without limitation the rights '
    'to use, copy, modify, merge, publish, distribute, sublicense, and/or sell '
    'copies of the Software, and to permit persons to whom the Software is '
    'furnished to do so, subject to the following conditions: The above copyright '
    'notice and this permission notice shall be included in all copies or '
    'substantial portions of the Software. THE SOFTWARE IS PROVIDED "AS IS", '
    'WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO '
    'THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND '
    'NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE '
    'FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, '
    'TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR '
    'THE USE OR OTHER DEALINGS IN THE SOFTWARE.';
