// SPDX-License-Identifier: MPL-2.0
//
// «Плеер на Android: Стандартный / Media3 (бета)» (PLAY-AND-003, ADR-NNNN).
// Media3 plays a video in the native player of pa_player_android: network
// files are read straight from the core (CoreDataSource over the core's
// ByteSource, ADR-0127), or through the loopback proxy when that is not
// possible. The controls are Media3's own (PlayerView, variant A of
// ADR-0008) until the app's OSD runs above it; the standard player
// (media_kit) stays the default and plays what Media3 cannot open.

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player_android/pa_player_android.dart';

import '../integration/android_player.dart';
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

/// A finished Media3 playback: where it stopped, for the progress.
typedef Media3Result = ({int positionMs, int durationMs});

/// Plays [request] in Media3 and returns where it stopped, or null when the
/// player could not start (the caller then opens the standard player).
/// [open] is replaceable in tests.
Future<Media3Result?> playInMedia3(
  PlayRequest request, {
  required DisplayMatchSettings display,
  required AudioOutputMode audioOutput,
  Future<Map<String, Object?>?> Function(
    List<PlayerItem> items, {
    int startPositionMs,
    bool nativeOsd,
    Map<String, Object?>? display,
    String? audioOutput,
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
    debugPrint('Media3 did not open ${request.title}: ${last['error']}');
    return null;
  }
  final duration = _int(last['duration_ms']) ?? request.durationMs ?? 0;
  final completed = last['completed'] == true;
  final position = completed && duration > 0
      ? duration
      : _int(last['position_ms']) ?? request.startPositionMs;
  return (positionMs: position, durationMs: duration);
}

Future<Map<String, Object?>?> _open(
  List<PlayerItem> items, {
  int startPositionMs = 0,
  bool nativeOsd = false,
  Map<String, Object?>? display,
  String? audioOutput,
}) => PaPlayerAndroid.open(
  items,
  startPositionMs: startPositionMs,
  nativeOsd: nativeOsd,
  display: display,
  audioOutput: audioOutput,
);

int? _int(Object? v) => v is num ? v.toInt() : null;

/// The «Плеер» tile of the playback section, on Android.
List<Widget> androidPlayerTiles(BuildContext context) {
  if (!androidPlayerChoiceAvailable) return const [];
  final services = Services.of(context);
  final l = context.l10n;
  return [
    ValueListenableBuilder<AndroidPlayer>(
      valueListenable: services.androidPlayer,
      builder: (context, player, _) => SettingsChoiceTile<AndroidPlayer>(
        key: const ValueKey('settings-android-player'),
        icon: Icons.smart_display_outlined,
        title: l.settingsAndroidPlayer,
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
