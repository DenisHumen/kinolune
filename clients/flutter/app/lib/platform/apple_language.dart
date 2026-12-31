// SPDX-License-Identifier: MPL-2.0
//
// BUG-447: what the system itself writes inside the app — the button «Sign in
// with Apple», the share sheet — is in the language of the app as iOS and
// macOS know it. A language chosen in Settings is told to them on the channel
// of Sign in with Apple (AppleSignInBridge.swift); they take it from the next
// start on.

import 'dart:async';
import 'dart:ui' show Locale;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../account/apple_sheet.dart' show appleSheetHere;

/// Follows the language chosen in Settings; null is that of the system.
class AppleLanguage {
  AppleLanguage(this.locale);

  final ValueListenable<Locale?> locale;

  static const _channel = MethodChannel('app.kinolune/apple_sign_in');

  void start() {
    if (appleSheetHere() == null) return;
    locale.addListener(_send);
    _send();
  }

  void dispose() => locale.removeListener(_send);

  void _send() => unawaited(_tell(locale.value?.toLanguageTag()));

  Future<void> _tell(String? tag) async {
    try {
      await _channel.invokeMethod<void>('language', tag);
    } on PlatformException catch (e) {
      debugPrint('Language for the system: ${e.code}');
    } on MissingPluginException {
      // An older native part.
    }
  }
}
