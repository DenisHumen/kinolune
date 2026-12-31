// SPDX-License-Identifier: MPL-2.0
//
// «Плеер на Android: Стандартный / Media3 (бета)» (PLAY-AND-003, ADR-0179).
// Media3 plays a video in the native player of pa_player_android: network
// files are read straight from the core (CoreDataSource over the core's
// ByteSource, ADR-0127), or through the loopback proxy when that is not
// possible. The controls are Media3's own (PlayerView, variant A of
// ADR-0008) until the app's OSD runs above it; the standard player
// (media_kit) stays the default and plays what Media3 cannot open.
//
// PLAY-AND-007 (ADR-0200): with Media3 chosen, the core's Auto (capability
// matrix, refined by the device's decoders) decides before Media3 starts:
// AVI, WMV and other files Media3 does not take go straight to the libmpv
// fallback — the standard player. A file Media3 still fails to open closes
// its player at once and falls back the same way.

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player_android/pa_player_android.dart';

import '../integration/android_player.dart';
import '../integration/library.dart';
import '../integration/player.dart';
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../widgets/settings_tiles.dart';

/// Whether the player can be chosen on this platform.
bool get androidPlayerChoiceAvailable =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

/// Whether Media3 opens [uri]: a file path, `file://`, `content://` or
/// `http(s)://` (network sources come as the core's proxy URL). Joined
/// parts (LIB-020, an mpv EDL) and other schemes stay on media_kit.
bool media3Plays(String uri) {
  if (uri.startsWith('/')) return true;
  final scheme = Uri.tryParse(uri)?.scheme.toLowerCase();
  return const {'file', 'content', 'http', 'https'}.contains(scheme);
}

/// Whether [disc] may go to Media3. The clips of a Blu-ray or DVD do not
/// carry the languages of their streams, chapters or angles, and Media3 is
/// given only a file: the standard player shows them all (PLAY-017). A UHD
/// disc keeps Media3, which shows its HDR.
bool media3PlaysDisc(DiscPlayback? disc) => disc?.main?.uhd ?? true;

/// The probe's names of the file [uri] for the core's Auto
/// (`pa_playback::ProbeFacts`): [tech] of the item when [uri] is its own
/// file, else only the name (a server stream, another version).
Map<String, Object?> engineFacts(String uri, TechInfo? tech) => {
  'file_name': Uri.tryParse(uri)?.path ?? uri,
  if (tech != null) ...{
    'container': tech.container,
    'video_codec': tech.videoCodec,
    'hdr': [
      for (final h in tech.hdr)
        switch (h) {
          HdrFormat.dolbyVision => 'dolby_vision',
          HdrFormat.hdr10Plus => 'hdr10_plus',
          HdrFormat.hdr10 => 'hdr10',
          HdrFormat.hlg => 'hlg',
        },
    ],
    'audio_formats': tech.audioFormats,
  },
};

/// [PlayRequest.fileFacts] for our Apple engine (PLAY-APL-014,
/// `pa_playback::AppleMediaFacts`); empty while it is off.
Future<Map<String, Object?>> appleEngineFacts(
  AppServices services,
  LibraryItem item,
  String uri,
) async {
  if (!services.filmsOnAppleEngine) return const {};
  TechInfo? tech;
  if (uri == item.playbackUri) {
    try {
      tech = await _tech(services.library, item);
    } catch (e) {
      debugPrint('Tech info of ${item.id} not read: $e');
    }
  }
  return {
    ...engineFacts(uri, tech),
    'video_profile': ?tech?.videoProfile,
    'bit_depth': ?tech?.bitDepth,
  };
}

/// Whether Media3 plays [uri] of [item] (PLAY-AND-007): false when the
/// core's Auto picks the libmpv fallback (the standard player) for it.
/// When the file's type is unknown or the question fails, Media3 tries
/// (and [playInMedia3] falls back if it cannot open the file). [details]
/// and [choose] are replaceable in tests.
Future<bool> media3Chosen(
  Library library,
  LibraryItem item,
  String uri, {
  Future<TechInfo?> Function()? details,
  Future<String?> Function(Map<String, Object?> facts)? choose,
}) async {
  TechInfo? tech;
  if (uri == item.playbackUri) {
    try {
      tech = await (details ?? () => _tech(library, item))();
    } catch (e) {
      debugPrint('Tech info of ${item.id} not read: $e');
    }
  }
  final facts = engineFacts(uri, tech);
  try {
    final engine = await (choose ?? PaPlayerAndroid.chooseEngine)(facts);
    if (engine == 'mpv') {
      debugPrint(
        'Auto: libmpv plays ${item.id} (${facts['container']}, '
        '${facts['video_codec']})',
      );
      return false;
    }
  } on PlatformException catch (e) {
    debugPrint('Engine choice failed: $e');
  } on MissingPluginException catch (e) {
    debugPrint('Engine choice is not in this build: $e');
  }
  return true;
}

Future<TechInfo?> _tech(Library library, LibraryItem item) async {
  if (library is! LibraryDetails) return null;
  return (await (library as LibraryDetails).details(item.id)).tech;
}

/// Plays [request] in Media3 and returns where it stopped, or null when the
/// player could not start (the caller then opens the standard player).
/// [itemId] comes back after a restart if the system closes the app while
/// the player is in front ([restoreMedia3Progress]). [open] is replaceable
/// in tests.
Future<Media3Result?> playInMedia3(
  PlayRequest request, {
  required String itemId,
  required DisplayMatchSettings display,
  required AudioOutputMode audioOutput,
  Future<Map<String, Object?>?> Function(
    List<PlayerItem> items, {
    int startPositionMs,
    bool nativeOsd,
    Map<String, Object?>? display,
    String? audioOutput,
    String? tag,
  })?
  open,
}) async {
  final Map<String, Object?>? last;
  try {
    last = await (open ?? _open)(
      [PlayerItem(request.uri, title: request.title)],
      startPositionMs: request.startPositionMs,
      nativeOsd: true,
      display: display.toJson(),
      audioOutput: audioOutput.name,
      tag: itemId,
    );
  } on PlatformException catch (e) {
    debugPrint('Media3 did not start: $e');
    return null;
  } on MissingPluginException catch (e) {
    debugPrint('Media3 is not in this build: $e');
    return null;
  }
  if (last == null) {
    return (
      positionMs: request.startPositionMs,
      durationMs: request.durationMs ?? 0,
    );
  }
  // The file did not open (a format or codec Media3 does not take): the
  // standard player tries it.
  if (last['loaded'] != true && last['error'] != null) {
    debugPrint('Media3 could not open ${request.logName}: ${last['error']}');
    return null;
  }
  return media3Position(
    last,
    startMs: request.startPositionMs,
    durationMs: request.durationMs,
  );
}

Future<Map<String, Object?>?> _open(
  List<PlayerItem> items, {
  int startPositionMs = 0,
  bool nativeOsd = false,
  Map<String, Object?>? display,
  String? audioOutput,
  String? tag,
}) => PaPlayerAndroid.open(
  items,
  startPositionMs: startPositionMs,
  nativeOsd: nativeOsd,
  display: display,
  audioOutput: audioOutput,
  tag: tag,
);

const kAndroidPlayerWords = ['Media3', 'ExoPlayer', 'mpv'];

/// The «Плеер» tile of the playback section, on Android: under
/// «Дополнительно» (BUG-611), a new user has nothing to choose here.
List<Widget> androidPlayerTiles(BuildContext context) {
  if (!androidPlayerChoiceAvailable || !SettingsAdvancedScope.of(context)) {
    return const [];
  }
  final services = Services.of(context);
  final l = context.l10n;
  return [
    ValueListenableBuilder<AndroidPlayer>(
      valueListenable: services.androidPlayer,
      builder: (context, player, _) => SettingsChoiceTile<AndroidPlayer>(
        key: const ValueKey('settings-android-player'),
        icon: Icons.smart_display_outlined,
        title: l.settingsAndroidPlayer,
        also: kAndroidPlayerWords,
        hint: l.settingsAndroidPlayerHint,
        value: player,
        options: AndroidPlayer.values,
        label: (p) => switch (p) {
          AndroidPlayer.standard => l.settingsAndroidPlayerStandard,
          AndroidPlayer.media3 => l.settingsAndroidPlayerMedia3,
        },
        onChanged: services.setAndroidPlayer,
      ),
    ),
  ];
}
