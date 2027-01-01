// SPDX-License-Identifier: MPL-2.0
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:media_kit_video/media_kit_video.dart' as mkv;

import 'pip.dart' show SystemPip;

/// Makes the app's window fullscreen or not, as the video player's F key
/// does (media_kit_video: Win32 on Windows, GTK on Linux, the system UI
/// on phones; the runner on a Mac, where the change is an animation and only
/// the runner knows when the next one can start, BUG-263). Other screens with
/// video (the Twitch embed, TWI-029) use it so they need no window code of
/// their own.
///
/// [viewer]: the screen with video that asks (its State); null: the app
/// itself (F11, TV mode). What the app asked for is the app's, also when a
/// viewer had filled the window before or leaves full screen for a while.
Future<void> setWindowFullscreen(bool on, {Object? viewer}) {
  if (viewer == null) _app = on;
  _viewer = on && !_app ? viewer : null;
  final done = debugRunnerFullscreen ?? (!kIsWeb && Platform.isMacOS)
      ? _askRunner(on)
      : on
      ? mkv.defaultEnterNativeFullscreen()
      : mkv.defaultExitNativeFullscreen();
  _fullscreen.value = on;
  return done;
}

/// Tests: whether the runner makes the window full screen; null: on a Mac.
@visibleForTesting
bool? debugRunnerFullscreen;

Future<void> _askRunner(bool on) async {
  try {
    await const MethodChannel(
      SystemPip.channelName,
    ).invokeMethod<void>('setFullscreen', {'on': on});
  } on Exception catch (e) {
    debugPrint('full screen: $e');
  }
}

/// What [setWindowFullscreen] did last: one state for the player's F, F11
/// and TV mode (BUG-233), so each knows what the others did. On a Mac the
/// system tells the rest ([noteWindowFullscreen]); the shortcuts of other
/// desktops are not seen here.
ValueListenable<bool> get windowFullscreen => _fullscreen;
final _fullscreen = ValueNotifier<bool>(false);

/// The app itself wants full screen.
bool _app = false;

/// The viewer that filled the window, if the app did not.
Object? _viewer;

/// The window is fullscreen because of [viewer]: Back and closing it undo
/// that.
bool ownsWindowFullscreen(Object viewer) => identical(_viewer, viewer);

/// [viewer] closes: its own full screen ends with it. If it left the app's,
/// the window is an ordinary one from now on.
Future<void> closeWindowFullscreen(Object viewer) async {
  if (ownsWindowFullscreen(viewer)) {
    await setWindowFullscreen(false, viewer: viewer);
  } else if (!_fullscreen.value) {
    _app = false;
  }
}

/// The next viewer that opens fills the window: the app started again and the
/// film goes on as it was watched (BUG-427).
void nextViewerFillsWindow() => _nextFills = true;
bool _nextFills = false;

/// [viewer] opens: whether it is to fill the window, asked once.
Future<void> openWindowFullscreen(Object viewer) async {
  if (!_nextFills) return;
  _nextFills = false;
  if (!_fullscreen.value) await setWindowFullscreen(true, viewer: viewer);
}

/// The app's full screen comes back after the mini window, unless the app
/// left it meanwhile.
Future<void> restoreAppFullscreen(Object viewer) async {
  if (_app && !_fullscreen.value) {
    await setWindowFullscreen(true, viewer: viewer);
  }
}

/// The window went in or out of full screen, maybe without the app (a Mac's
/// green button, its menu; BUG-237). [own]: Dart's own doing (the mini window,
/// [setWindowFullscreen]), so what the app wants stays.
void noteWindowFullscreen(bool on, {bool own = false}) {
  if (!on) {
    _viewer = null;
    if (!own) _app = false;
  }
  _fullscreen.value = on;
}

/// The full screen that no viewer made (the green button's, too) is to come
/// back after the mini window: [restoreAppFullscreen].
void keepWindowFullscreen() => _app = true;
