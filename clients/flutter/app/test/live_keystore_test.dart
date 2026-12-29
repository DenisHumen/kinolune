// SPDX-License-Identifier: MPL-2.0
//
// No test opens the system's keychain: on Windows and macOS it is the one of
// the person at the computer, with the entries of the installed app.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('no test opens the keychain of the system', () {
    final call = RegExp(r'\bsecretsOpenDefault\s*\(');
    final found = [
      for (final f in Directory('test').listSync(recursive: true))
        if (f is File &&
            f.path.endsWith('.dart') &&
            call.hasMatch(f.readAsStringSync()))
          f.path,
    ];
    expect(found, isEmpty, reason: 'use test/support/file_keystore.dart');
  });
}
