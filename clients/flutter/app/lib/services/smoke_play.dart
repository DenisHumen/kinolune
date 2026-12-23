// SPDX-License-Identifier: MPL-2.0
//
// PKG-021: release smoke test of playback. With KINOLUNE_SMOKE_PLAY=<file>
// in the environment (desktop, iOS simulator), the app opens the player on that local
// file a few seconds after the first frame, the way the file browser does,
// and prints one line:
//
//   KINOLUNE_SMOKE_PLAY open /path/to/sample.avi
//
// The release workflow starts the packaged app like this and checks that it
// survives playback (alpha.11 on macOS crashed as soon as a video started).
// KINOLUNE_SMOKE_ENGINE=apple plays it on our own Apple engine whatever the
// settings say (PLAY-APL-014), where the build has it.
//
// Off by default: without the variable nothing is registered.
//
// BUG-237: with KINOLUNE_SMOKE_PIP=1 as well, the player then goes into the
// mini window and back, from an ordinary window and from a full screen that
// the player did not make (the green button of a Mac does the same call),
// and the app prints the window's sizes and the outcome:
//
//   KINOLUNE_SMOKE_PIP full screen: 1920x1080 -> 420x236 -> 1920x1080
//   KINOLUNE_SMOKE_PIP ok

import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart' show PlayerScreenState;

import '../integration/player.dart';
import 'app_services.dart';

/// An environment variable, empty when it is not set. `Platform.environment`
/// is always empty on iOS, so there the C library is asked.
String _env(String name) {
  if (!Platform.isIOS) return Platform.environment[name] ?? '';
  final getenv = ffi.DynamicLibrary.process()
      .lookupFunction<
        ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>),
        ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8>)
      >('getenv');
  return using((arena) {
    final value = getenv(name.toNativeUtf8(allocator: arena));
    return value == ffi.nullptr ? '' : value.toDartString();
  });
}

/// Opens the player on `KINOLUNE_SMOKE_PLAY` when it is set; call once
/// from the app's root state.
void armSmokePlay(
  GlobalKey<NavigatorState> navigator,
  AppServices Function() services,
) {
  final path = _env('KINOLUNE_SMOKE_PLAY');
  if (path.isEmpty) return;
  WidgetsBinding.instance.addPostFrameCallback((_) {
    Timer(const Duration(seconds: 3), () {
      final nav = navigator.currentState;
      if (nav == null) return;
      final s = services();
      // ignore: avoid_print
      print('KINOLUNE_SMOKE_PLAY open $path');
      final player = GlobalKey<PlayerScreenState>();
      if (_env('KINOLUNE_SMOKE_PIP') == '1') {
        unawaited(_smokePip(player));
      }
      unawaited(
        nav.push(
          MaterialPageRoute<void>(
            fullscreenDialog: true,
            builder: (_) => PlayerScreen(
              key: player,
              request: PlayRequest(
                uri: path,
                title: path.split(Platform.pathSeparator).last,
              ),
              onProgress: (_, _) {},
              engineFactory:
                  _env('KINOLUNE_SMOKE_ENGINE') == 'apple' &&
                      AppleEngine.available.value
                  ? AppleEngine.wrap()
                  : s.filmEngineFactory,
              subtitleSettings: s.subtitleSettings,
              subtitleLanguages: s.subtitleLanguages,
              seekStep: Duration(seconds: s.skipSeconds.value),
              sleepTimer: s.sleepTimer,
            ),
          ),
        ),
      );
    });
  });
}

Future<void> _smokePip(GlobalKey<PlayerScreenState> player) async {
  const pause = Duration(seconds: 4);
  // ignore: avoid_print
  void say(String line) => print('KINOLUNE_SMOKE_PIP $line');
  Size size() => MediaQuery.sizeOf(player.currentContext!);
  String text(Size s) => '${s.width.round()}x${s.height.round()}';
  try {
    await Future<void>.delayed(pause);
    // The sample is short, and its end would close the player.
    await player.currentState!.engine.pause();
    var ok = true;
    for (final full in [false, true]) {
      if (full) {
        await setWindowFullscreen(true);
        await Future<void>.delayed(pause);
      }
      final before = size();
      await player.currentState!.enterPip();
      await Future<void>.delayed(pause);
      final active = SystemPip.instance.active.value;
      final mini = size();
      await player.currentState!.leaveMiniWindow();
      await Future<void>.delayed(pause);
      final after = size();
      say(
        '${full ? 'full screen' : 'window'}: '
        '${text(before)} -> ${text(mini)} -> ${text(after)}',
      );
      ok = ok && active && mini.width <= 420 && after == before;
    }
    say(ok ? 'ok' : 'failed');
  } on Object catch (e) {
    say('failed: $e');
  }
}
