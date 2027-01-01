// SPDX-License-Identifier: MPL-2.0
//
// SUB-052: the app over the browser the person has just signed in with.

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/come_forward.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('app.kinolune/links');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('asks the runner; an older one is no error', () async {
    final asked = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      asked.add(call.method);
      return null;
    });
    await comeForward();
    expect(asked, ['front']);
    messenger.setMockMethodCallHandler(channel, null);
    await comeForward();
  });

  test('only where the page opens in a browser of this computer', () {
    for (final p in TargetPlatform.values) {
      debugDefaultTargetPlatformOverride = p;
      expect(
        comeForwardHere() != null,
        p == TargetPlatform.windows || p == TargetPlatform.linux,
        reason: p.name,
      );
    }
  });
}
