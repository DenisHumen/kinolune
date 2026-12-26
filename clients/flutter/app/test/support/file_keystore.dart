// SPDX-License-Identifier: MPL-2.0
//
// The secrets of a live test in a plain file of its own folder. Never
// `secretsOpenDefault` there: on Windows and macOS that is the keychain of
// the person at the computer, with the entries of the installed app. A test
// device would replace their account session and family key.
import 'dart:convert';
import 'dart:io';

import 'package:pa_core/pa_core.dart';

/// Opens the core's secret store in [dir]; the system's keychain is never
/// asked.
Future<void> openFileKeystore(Directory dir) async {
  final file = File('${dir.path}/test-secrets.json');
  final held = <String, String>{
    if (file.existsSync())
      ...(jsonDecode(file.readAsStringSync()) as Map<String, Object?>)
          .cast<String, String>(),
  };
  void write() => file.writeAsStringSync(jsonEncode(held), flush: true);
  final opened = await secretsOpenPlatform(
    callback: (call) {
      switch (call.op) {
        case 'load':
          return PlatformSecretReply(
            value: held[call.key],
            existed: held.containsKey(call.key),
          );
        case 'save':
          held[call.key] = call.value!;
          write();
          return const PlatformSecretReply(existed: true);
        case 'remove':
          final existed = held.remove(call.key) != null;
          write();
          return PlatformSecretReply(existed: existed);
      }
      return const PlatformSecretReply(existed: false, errorCode: 'failed');
    },
  );
  if (opened.backend != 'platform') {
    throw StateError('the live test opened ${opened.backend}');
  }
}
