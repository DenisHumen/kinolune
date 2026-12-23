// SPDX-License-Identifier: MPL-2.0
//
// UI-076: the trace of the start: what a step took and how long it held the
// main thread, and a report of names and numbers only.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/start/start_picture.dart';
import 'package:kinolune/start/start_trace.dart';

void main() {
  var now = 0;
  StartTrace trace() {
    now = 1000000;
    return StartTrace(clock: () => now, processStart: 900000);
  }

  test(
    'a step that waits is long, but does not hold the main thread',
    () async {
      final t = trace();
      final answer = Completer<int>();
      final step = t.step('library.open', () async {
        now += 3000; // Work before the wait.
        final v = await answer.future;
        now += 7000; // And after it.
        return v;
      });
      now += 200000; // Somebody else's time.
      answer.complete(5);
      expect(await step, 5);

      final s = t.steps.single;
      expect(s.endUs! - s.beginUs, 210000);
      expect(s.busyUs, 10000);
      expect(s.longestUs, 7000);
      expect(s.beforeScreen, isTrue);
    },
  );

  test('what goes on right after a step is not its time', () async {
    final t = trace();
    await t.step('artwork', () async {
      await Future<void>.value();
      now += 2000;
    });
    now += 90000;
    await Future<void>.value();
    expect(t.steps.single.busyUs, 2000);
  });

  test('a step that fails is marked and still fails', () async {
    final t = trace();
    await expectLater(
      t.step('plex', () async => throw StateError('no')),
      throwsStateError,
    );
    expect(
      () => t.sync('glass', () => throw StateError('no')),
      throwsStateError,
    );
    expect(t.steps.map((s) => s.failed), [true, true]);
  });

  test('the report tells before and after the first screen, once', () async {
    final t = trace()..mark('main');
    t.sync('binding', () => now += 12300);
    t.screenShown = true;
    final hung = t.step('secrets', () => Completer<void>().future);
    unawaited(hung);
    t
      ..mark('home')
      ..mark('home');
    final lines = <String>[];
    t
      ..reportTo(lines.add)
      ..reportTo(lines.add);
    expect(lines, [
      'mark main at=100.0',
      'mark home at=112.3',
      'step binding at=100.0 took=12.3 busy=12.3 longest=12.3 before',
      'step secrets at=112.3 took=running busy=0.0 longest=0.0 after',
    ]);
  });

  test('the services wait for Home, a start without one does not', () async {
    final t = trace();
    var waited = false;
    unawaited(t.homeBuilt().then((_) => waited = true));
    t.mark('run_app');
    await Future<void>.delayed(Duration.zero);
    expect(waited, isFalse);
    t.mark('home');
    await Future<void>.delayed(Duration.zero);
    expect(waited, isTrue);
    await trace().homeBuilt(atMost: const Duration(milliseconds: 5));
  });

  group('the start picture', () {
    testWidgets('a quick start never shows it', (t) async {
      var shown = 0;
      final opened = Completer<int>();
      final done = showIfSlow(opened.future, show: () => shown++);
      await t.pump(startPictureAfter - const Duration(milliseconds: 1));
      opened.complete(1);
      expect(await done, 1);
      await t.pump(const Duration(seconds: 1));
      expect(shown, 0);
    });

    testWidgets('a slow one shows it once', (t) async {
      var shown = 0;
      final opened = Completer<int>();
      final done = showIfSlow(opened.future, show: () => shown++);
      await t.pump(const Duration(seconds: 3));
      expect(shown, 1);
      opened.complete(1);
      await done;
      expect(shown, 1);
    });
  });
}
