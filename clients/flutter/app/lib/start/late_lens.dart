// SPDX-License-Identifier: MPL-2.0
//
// UI-076: on Windows the glass gets its lens a moment after the first screen.
//
// Impeller compiles its shaders (about 70 programs through ANGLE) on a thread
// of its own for the first 1.5-2 s, and the graphics calls of the first frame
// are slow while it runs. The lens of the glass (DSN-050) is the dearest
// part of Home's first frame: with it the frame took 0.4-1 s to draw, and a
// Windows window opens only when it is drawn. So the panels first show their
// veil alone, in the same place with the same content, and the lens grows in
// once the compiling is over: turned on earlier, it would freeze the picture
// for as long.
//
// Every other pass of the first frame waits the same way, so what takes one
// only for its looks comes with the lens too: the shade behind the logo, the
// light on the edges and on the glass moon of an empty Home.
// test/first_frame_passes_test.dart keeps blurs out.
//
// Windows only: elsewhere this was not measured, and the lens stays in the
// first frame. Linux draws with Skia and has no lens.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:pa_design/pa_design.dart' show PaLiquidGlass, PaRoomShader;

/// From the first frame on the screen to the lens. Measured on a busy
/// computer: docs/dev/app-start.md, «Первый кадр на
/// Windows».
const lensWait = Duration(milliseconds: 1500);

/// How long the lens takes to grow in.
const lensGrows = Duration(milliseconds: 240);

/// Holds the lens back from the first frame; call before `runApp`. The future
/// is for tests: it ends when the glass is whole.
Future<void> lensAfterFirstScreen({
  TargetPlatform? platform,
  Future<void>? firstFrame,
  Duration wait = lensWait,
}) async {
  // DSN-053: the light of the room comes up once the picture is measured,
  // after the first frame, and looks the same without its shader.
  if ((platform ?? defaultTargetPlatform) != TargetPlatform.windows) {
    return PaRoomShader.preload();
  }
  final strength = PaLiquidGlass.strength;
  strength.value = 0;
  try {
    await (firstFrame ?? WidgetsBinding.instance.waitUntilFirstFrameRasterized);
    await Future<void>.delayed(wait);
    unawaited(PaRoomShader.preload());
    final done = Completer<void>();
    late final Ticker ticker;
    ticker = Ticker((t) {
      final x = (t.inMicroseconds / lensGrows.inMicroseconds).clamp(0.0, 1.0);
      strength.value = Curves.easeOut.transform(x);
      if (x < 1) return;
      ticker.stop();
      done.complete();
    }, debugLabel: 'lens');
    unawaited(ticker.start());
    await done.future;
    ticker.dispose();
  } finally {
    strength.value = 1;
  }
}
