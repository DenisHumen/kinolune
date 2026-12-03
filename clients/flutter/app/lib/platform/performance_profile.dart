// SPDX-License-Identifier: MPL-2.0
//
// DSN-012: the device performance profile for the liquid glass and ambient
// light. On Android the platform side reports a few facts (maker, model,
// TV, low RAM, memory, battery saver) and pa_design's PaDeviceFacts turns
// them into a profile: a Fire TV Stick, a weak TV box, a low-RAM phone or
// battery saver get no backdrop blur. Desktops and Apple devices keep the
// full profile. `--dart-define=KINOLUNE_PERFORMANCE=reduced|full` forces it.

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:pa_design/pa_design.dart';

const _deviceChannel = MethodChannel('app.kinolune/device');

/// `--dart-define=KINOLUNE_PERFORMANCE=…`; empty — detect.
const _forced = String.fromEnvironment('KINOLUNE_PERFORMANCE');

/// Detects the performance profile once at start-up.
Future<PaPerformanceProfile> detectPerformanceProfile() async {
  switch (_forced) {
    case 'reduced':
      return PaPerformanceProfile.reduced;
    case 'full':
      return PaPerformanceProfile.full;
  }
  if (kIsWeb || !Platform.isAndroid) return PaPerformanceProfile.full;
  try {
    final facts = await _deviceChannel.invokeMapMethod<Object?, Object?>(
      'performanceFacts',
    );
    if (facts == null) return PaPerformanceProfile.full;
    return PaDeviceFacts.fromMap(facts).profile;
  } on PlatformException {
    return PaPerformanceProfile.full;
  } on MissingPluginException {
    return PaPerformanceProfile.full;
  }
}
