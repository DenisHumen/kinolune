// SPDX-License-Identifier: MPL-2.0
//
// DSN-074 (docs/design/tv-mode.md 10.14): whether some program asks the
// computer to keep the screen on: a video call, a presentation, a film in a
// browser. The idle screen of the TV mode does not come over that. Windows
// tells it; elsewhere nobody is asked and the answer is no.

import 'dart:ffi';
import 'dart:io' show Platform;

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

/// `SystemExecutionState` of `POWER_INFORMATION_LEVEL`.
const _systemExecutionState = 16;

/// `ES_DISPLAY_REQUIRED`.
const _displayRequired = 0x2;

typedef _InformationC = Int32 Function(
  Int32,
  Pointer<Void>,
  Uint32,
  Pointer<Void>,
  Uint32,
);
typedef _Information = int Function(
  int,
  Pointer<Void>,
  int,
  Pointer<Void>,
  int,
);

/// Instead of the system, for the tests: what runs on the computer of a test
/// is not a part of it.
@visibleForTesting
bool Function()? debugScreenHeld;

/// All programs together, this one too. It costs microseconds and needs no
/// rights.
bool screenHeld() {
  if (debugScreenHeld case final held?) return held();
  if (!Platform.isWindows || Platform.environment.containsKey('FLUTTER_TEST')) {
    return false;
  }
  final state = calloc<Uint32>();
  try {
    final ask = DynamicLibrary.open('powrprof.dll')
        .lookupFunction<_InformationC, _Information>('CallNtPowerInformation');
    final status = ask(
      _systemExecutionState,
      nullptr,
      0,
      state.cast(),
      sizeOf<Uint32>(),
    );
    return status == 0 && state.value & _displayRequired != 0;
  } on ArgumentError catch (e) {
    debugPrint('Screen held: $e');
    return false;
  } finally {
    calloc.free(state);
  }
}
