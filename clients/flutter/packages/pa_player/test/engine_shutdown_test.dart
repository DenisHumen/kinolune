// SPDX-License-Identifier: MPL-2.0
import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/src/engine/media_kit_engine.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('BUG-253: the app quits after its players, not before', () async {
    final players = Completer<void>();
    final listener = EngineShutdown.onExit(() => players.future);
    addTearDown(listener.dispose);
    AppExitResponse? answer;
    unawaited(binding.handleRequestAppExit().then((a) => answer = a));
    await pumpEventQueue();
    expect(answer, isNull);
    players.complete();
    await pumpEventQueue();
    expect(answer, AppExitResponse.exit);
  });

  test('BUG-253: a player that hangs or fails does not keep the app', () async {
    for (final dispose in <Future<void> Function()>[
      () => Completer<void>().future,
      () async => throw StateError('gone'),
    ]) {
      final listener = EngineShutdown.onExit(
        dispose,
        limit: const Duration(milliseconds: 20),
      );
      expect(await binding.handleRequestAppExit(), AppExitResponse.exit);
      listener.dispose();
    }
  });
}
