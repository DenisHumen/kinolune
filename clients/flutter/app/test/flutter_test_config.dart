// SPDX-License-Identifier: MPL-2.0
//
// Runs before every test file of the app: the ambient light behind each
// page (DSN-030, KBackdrop) is off in tests — `pumpAndSettle` and goldens do
// not wait on its drift, and the contrast audits (a11y_test) sample a flat
// background as before. pa_design's own tests cover the light; the
// redesign screenshots turn it back on (still).

import 'dart:async';

import 'package:flutter/foundation.dart' show BindingBase;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/system_transparency.dart';
import 'package:pa_design/pa_design.dart' show PaAmbientLight, PaAmbientMode;
import 'package:pa_player/pa_player.dart' show AudioPassthrough;

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  // The same on every host: Linux CI has no such flag (BUG-137).
  SystemTransparency.debugPlatformHasFlag = false;
  PaAmbientLight.driftEnabled = false;
  PaAmbientLight.forceMode = PaAmbientMode.off;
  // On a Windows host the player asks which sound goes to the receiver
  // untouched; in a test nobody answers, and no film opens (BUG-423).
  setUp(() {
    // Tests without widgets have no binding, and need none.
    if (BindingBase.debugBindingType() == null) return;
    // The clock of the device shows 24 hours; a test of the other sets it.
    TestWidgetsFlutterBinding
            .instance
            .platformDispatcher
            .alwaysUse24HourFormatTestValue =
        true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel(AudioPassthrough.channelName),
          (_) async => '',
        );
  });
  await testMain();
}
