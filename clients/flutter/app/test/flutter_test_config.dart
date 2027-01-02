// SPDX-License-Identifier: MPL-2.0
//
// Runs before every test file of the app: the ambient light behind each
// page (DSN-030, KBackdrop) is off in tests — `pumpAndSettle` and goldens do
// not wait on its drift, and the contrast audits (a11y_test) sample a flat
// background as before. pa_design's own tests cover the light; the
// redesign screenshots turn it back on (still).

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show BindingBase, FlutterError;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/system_transparency.dart';
import 'package:pa_design/pa_design.dart' show PaAmbientLight, PaAmbientMode;
import 'package:pa_player/pa_player.dart' show AudioPassthrough;

/// The pictures are taken on Linux, and only there they decide. Another system
/// smooths letters in its own way, so there a picture fails only when a good
/// part of it changed: a page that broke, not a letter that looks softer.
class _OtherSystemPictures extends LocalFileComparator {
  _OtherSystemPictures(Uri basedir) : super(basedir.resolve('_test.dart'));

  static const double _letters = 0.3;

  @override
  Future<bool> compare(Uint8List imageBytes, Uri golden) async {
    final result = await GoldenFileComparator.compareLists(
      imageBytes,
      await getGoldenBytes(golden),
    );
    final same = result.passed || result.diffPercent <= _letters;
    if (!same) {
      final error = await generateFailureOutput(result, golden, basedir);
      result.dispose();
      throw FlutterError(error);
    }
    result.dispose();
    return true;
  }
}

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  final pictures = goldenFileComparator;
  if (!Platform.isLinux &&
      !autoUpdateGoldenFiles &&
      pictures is LocalFileComparator) {
    goldenFileComparator = _OtherSystemPictures(pictures.basedir);
  }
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
