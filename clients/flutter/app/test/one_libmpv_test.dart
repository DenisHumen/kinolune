// SPDX-License-Identifier: MPL-2.0
//
// BUG-172: the decoder list of media_kit_video searched for libmpv again
// (`libmpv.so` first) after the app had initialized media_kit with the
// bundled `lib/libmpv.so.2`. With a system libmpv.so (libmpv-dev, Arch's
// mpv) a second libmpv came into the process and the first video crashed
// the app. The decoder list now uses the library media_kit was given.

// The app reaches media_kit through pa_player; these are its internals.
// ignore_for_file: depend_on_referenced_packages, implementation_imports

import 'dart:io';

import 'package:media_kit/src/player/native/core/native_library.dart';
import 'package:media_kit_video/src/utils/query_decoders.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the decoder list keeps the libmpv media_kit was initialized with', () {
    if (!Platform.isLinux) return;
    // Any library that opens stands for the bundled libmpv.
    NativeLibrary.ensureInitialized(libmpv: 'libc.so.6');
    expect(libmpvInUse(), 'libc.so.6');
    expect(NativeLibrary.path, 'libc.so.6');
  });
}
