// SPDX-License-Identifier: MPL-2.0
//
// SUB-052: the person signed in in the browser of this computer. The app comes
// over it; where the system keeps the keyboard in the browser, its button on
// the taskbar asks for a look.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// The channel of the runner that brings links in (`app_links.dart`).
const _channel = MethodChannel('app.kinolune/links');

/// For this device; null where the browser gives the screen back itself.
VoidCallback? comeForwardHere() =>
    !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.windows ||
            defaultTargetPlatform == TargetPlatform.linux)
    ? () => unawaited(comeForward())
    : null;

Future<void> comeForward() async {
  try {
    await _channel.invokeMethod<void>('front');
  } on MissingPluginException {
    // An older runner, tests.
  } on PlatformException catch (e) {
    debugPrint('Window not brought forward: ${e.code}');
  }
}
