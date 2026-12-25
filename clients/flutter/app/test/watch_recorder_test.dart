// SPDX-License-Identifier: MPL-2.0
//
// DSN-018: what the players tell the journal, and that it hears nothing
// while «Учитывать мои просмотры» is off.

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/integration/android_player.dart';
import 'package:kinolune/library/watch_recorder.dart';
import 'package:kinolune/screens/playback.dart';
import 'package:kinolune/sources/jellyfin_link.dart';

import 'support/fake_for_you.dart';
import 'support/test_app.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ForYouLibrary library;
  var allowed = true, recorded = 0;
  var now = DateTime(2026, 12, 25, 20);

  setUp(() {
    library = ForYouLibrary()..on = true;
    allowed = true;
    recorded = 0;
    now = DateTime(2026, 12, 25, 20);
  });

  WatchRecorder recorder() => WatchRecorder(
    library,
    allowed: () => allowed,
    onRecorded: () => recorded++,
    clock: () => now,
  );

  test('one film: begin, reports, end', () async {
    final r = recorder()
      ..report('a', 10000, 90000)
      ..report('a', 11000, 90000);
    await r.close();
    // The screen of the player says its last word while it goes.
    r.report('a', 12000, 90000);
    await r.close();
    expect(library.calls, [
      'begin a 10',
      'report 1 10',
      'report 1 11',
      'end 1 11',
    ]);
    expect(recorded, 1);
  });

  test('the next episode ends the one before it', () async {
    final r = recorder()
      ..report('a', 80000, 90000)
      ..report('b', 1000, 90000);
    await r.close();
    expect(library.calls.where((c) => !c.startsWith('report')), [
      'begin a 80',
      'end 1 80',
      'begin b 1',
      'end 2 1',
    ]);
  });

  test('a player that answers only at its end (Media3)', () async {
    final r = recorder()..begin('a', 5000);
    now = now.add(const Duration(minutes: 90));
    r.report('a', 80000, 90000);
    await r.close();
    expect(library.calls, ['begin a 5', 'report 1 80', 'end 1 80']);
  });

  test('switched off: the library hears nothing', () async {
    allowed = false;
    final r = recorder()
      ..begin('a', 0)
      ..report('a', 1000, 90000);
    await r.close();
    expect(library.calls, isEmpty);
    expect(recorded, 0);
  });

  test('what the core does not record is not reported', () async {
    library.on = false;
    final r = recorder()
      ..report('a', 1000, 90000)
      ..report('a', 2000, 90000);
    await r.close();
    expect(library.calls, isEmpty);
    expect(recorded, 0);
  });

  test('a pause is told once, and a jump after it is a jump', () {
    fakeAsync((time) {
      final r = recorder()..report('a', 1000, 90000);
      now = now.add(const Duration(seconds: 5));
      time.elapse(const Duration(seconds: 20));
      expect(library.calls, ['begin a 1', 'report 1 1', 'report 1 1']);
      library.calls.clear();
      now = now.add(const Duration(hours: 2));
      r.report('a', 60000, 90000);
      time.flushMicrotasks();
      // Where it stood a second ago, then where it is.
      expect(library.calls, ['report 1 1', 'report 1 60']);
      r.close();
      time.flushMicrotasks();
      expect(time.pendingTimers, isEmpty);
    });
  });

  test('a film on the TV: what the receiver tells goes there too', () async {
    final s = await demoServices(library: library);
    final item = (await library.movies().first).first;
    library.calls.clear();
    final journal = s.forYou.recorder();
    castProgressSaver(s, item, JellyfinReporter(null), journal: journal)(
      60000,
      6000000,
    );
    await journal.close();
    expect(library.calls.where((c) => !c.startsWith('report')), [
      'begin ${item.id} 60',
      'end 1 60',
    ]);
  });

  test('Media3 after a crash of the app ends what was begun', () async {
    final item = (await library.movies().first).first;
    await restoreMedia3Progress(
      library,
      take: () async => (
        tag: item.id,
        state: <String, Object?>{'position_ms': 90000, 'duration_ms': 6000000},
      ),
    );
    expect(library.calls, ['recover ${item.id} 90']);
    expect((await library.progress(item.id))!.positionMs, 90000);
  });

  test('a library without a journal', () async {
    final r = WatchRecorder(null, allowed: () => true)
      ..report('a', 1000, 90000);
    await r.close();
  });
}
