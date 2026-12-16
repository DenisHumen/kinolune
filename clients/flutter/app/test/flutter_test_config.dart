// SPDX-License-Identifier: MPL-2.0
//
// Runs before every test file of the app: the ambient light behind each
// page (DSN-030, KBackdrop) is off in tests — `pumpAndSettle` and goldens do
// not wait on its drift, and the contrast audits (a11y_test) sample a flat
// background as before. pa_design's own tests cover the light; the
// redesign screenshots turn it back on (still).

import 'dart:async';

import 'package:kinolune/platform/system_transparency.dart';
import 'package:pa_design/pa_design.dart' show PaAmbientLight, PaAmbientMode;

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  // The same on every host: Linux CI has no such flag (BUG-137).
  SystemTransparency.debugPlatformHasFlag = false;
  PaAmbientLight.driftEnabled = false;
  PaAmbientLight.forceMode = PaAmbientMode.off;
  await testMain();
}
