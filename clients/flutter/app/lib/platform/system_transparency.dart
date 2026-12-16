// SPDX-License-Identifier: MPL-2.0
//
// DSN-031 (ADR-0232 №5): «Уменьшить прозрачность» follows the system. The
// runner reports the system flag on the channel `app.kinolune/transparency`:
// `get` answers it, `changed` brings a new value while the app runs.
//
// - iOS / iPadOS: UIAccessibility.isReduceTransparencyEnabled and its
//   change notification (ios/Runner/AppDelegate.swift);
// - macOS: NSWorkspace.accessibilityDisplayShouldReduceTransparency and
//   accessibilityDisplayOptionsDidChangeNotification
//   (macos/Runner/MainFlutterWindow.swift);
// - Windows: «Transparency effects» off — HKCU\…\Themes\Personalize
//   EnableTransparency = 0, re-read on WM_SETTINGCHANGE
//   (windows/runner/flutter_window.cpp).
//
// Android and Linux have no such flag: there «as in the system» is off (weak
// devices get opaque glass from the performance profile anyway).

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// The channel of the system «reduce transparency» flag.
const systemTransparencyChannel = MethodChannel('app.kinolune/transparency');

/// The «Уменьшить прозрачность» setting: as in the system (default), on or
/// off.
enum ReduceTransparencyMode {
  system,
  on,
  off;

  /// The stored value. `'true'` is what DSN-030's switch stored for «on», so
  /// an old «on» stays on; nothing (the old «off») is «as in the system».
  static ReduceTransparencyMode fromPreference(String? value) =>
      switch (value) {
        'true' => on,
        'off' => off,
        _ => system,
      };

  /// The value to store; null for the default.
  String? get preference => switch (this) {
    system => null,
    on => 'true',
    off => 'off',
  };

  /// Whether the glass is opaque with this choice and the system [flag].
  bool effective(bool flag) => switch (this) {
    system => flag,
    on => true,
    off => false,
  };
}

/// The system flag, live. On a platform without one it stays false.
class SystemTransparency {
  SystemTransparency({MethodChannel? channel, bool? supported})
    : _channel = channel ?? systemTransparencyChannel,
      supported = supported ?? _platformHasFlag;

  /// What [supported] defaults to, instead of the host's answer. Tests set
  /// false: on a Windows or macOS host nobody answers the channel inside a
  /// widget test, and `AppServices.init` would wait forever (BUG-137).
  @visibleForTesting
  static bool? debugPlatformHasFlag;

  static bool get _platformHasFlag =>
      debugPlatformHasFlag ??
      (!kIsWeb && (Platform.isIOS || Platform.isMacOS || Platform.isWindows));

  final MethodChannel _channel;

  /// The platform reports the flag (iOS, iPadOS, macOS, Windows).
  final bool supported;

  /// The system asks for less transparency.
  final ValueNotifier<bool> reduce = ValueNotifier(false);

  bool _started = false;

  /// Reads the flag and listens for changes. Errors leave it false.
  Future<void> start() async {
    if (!supported || _started) return;
    _started = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'changed') reduce.value = call.arguments == true;
      return null;
    });
    try {
      reduce.value = await _channel.invokeMethod<bool>('get') ?? false;
    } on PlatformException catch (e) {
      debugPrint('system transparency: $e');
    } on MissingPluginException {
      // An older runner without the channel: as on Linux.
    }
  }

  void dispose() {
    if (_started) _channel.setMethodCallHandler(null);
    reduce.dispose();
  }
}
