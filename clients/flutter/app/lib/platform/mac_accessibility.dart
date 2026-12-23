// SPDX-License-Identifier: MPL-2.0
//
// BUG-211: on macOS Flutter tells an app neither «Reduce motion» nor that
// VoiceOver is on (its Mac embedder sends no accessibility features). The
// runner reports both on the channel `app.kinolune/accessibility`
// (macos/Runner/MainFlutterWindow.swift): `get` answers them, `changed`
// brings new ones while the app runs. SystemReduceMotion puts them into
// MediaQuery, where every screen and the player look for them.

import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

typedef MacAccessibilityFlags = ({bool voiceOver, bool reduceMotion});

class MacAccessibility extends ValueNotifier<MacAccessibilityFlags> {
  MacAccessibility({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('app.kinolune/accessibility'),
      super(none);

  static const MacAccessibilityFlags none = (
    voiceOver: false,
    reduceMotion: false,
  );

  static final MacAccessibility instance = MacAccessibility();

  final MethodChannel _channel;

  /// Reads the flags and listens for changes; elsewhere than on a Mac they
  /// stay off, Flutter knows them itself.
  static Future<void> startOnMac() async {
    if (!kIsWeb && Platform.isMacOS) await instance.start();
  }

  Future<void> start() async {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'changed') value = _read(call.arguments);
      return null;
    });
    try {
      value = _read(await _channel.invokeMethod<Object?>('get'));
    } on PlatformException catch (e) {
      debugPrint('mac accessibility: $e');
    } on MissingPluginException {
      // A runner without the channel.
    }
  }

  static MacAccessibilityFlags _read(Object? answer) {
    if (answer is! Map) return none;
    return (
      voiceOver: answer['voiceOver'] == true,
      reduceMotion: answer['reduceMotion'] == true,
    );
  }
}
