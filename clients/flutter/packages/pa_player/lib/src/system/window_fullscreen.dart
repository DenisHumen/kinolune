// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/foundation.dart';
import 'package:media_kit_video/media_kit_video.dart' as mkv;

/// Makes the app's window fullscreen or not, as the video player's F key
/// does (media_kit_video: Win32 on Windows, GTK on Linux, the system UI
/// on phones). Other screens with video (the Twitch embed, TWI-029) use it
/// so they need no window code of their own.
Future<void> setWindowFullscreen(bool on) {
  final done = on
      ? mkv.defaultEnterNativeFullscreen()
      : mkv.defaultExitNativeFullscreen();
  _fullscreen.value = on;
  return done;
}

/// What [setWindowFullscreen] did last: one state for the player's F, F11
/// and TV mode (BUG-233), so each knows what the others did. (The macOS
/// green button and the desktop's own shortcuts are not seen here.)
ValueListenable<bool> get windowFullscreen => _fullscreen;
final _fullscreen = ValueNotifier<bool>(false);
