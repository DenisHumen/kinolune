// SPDX-License-Identifier: MPL-2.0
//
// UI-076: the trace of the start: what a step took and how long it held the
// main thread, and a report of names and numbers only.

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/start/first_frame.dart';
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

  group('the first frame', () {
    testWidgets('is drawn when the first screen has its content', (t) async {
      final b = t.binding..resetFirstFrameSent();
      final t0 = trace();
      var done = false;
      unawaited(
        drawFirstScreen(() => now += 9000, trace: t0).then((_) => done = true),
      );
      await t.pump(const Duration(milliseconds: 20));
      expect(b.sendFramesToEngine, isFalse);
      expect(done, isFalse);
      expect(t0.screenShown, isFalse);
      t0.mark('home');
      await t.pump(const Duration(milliseconds: 8));
      expect(done, isTrue);
      expect(b.sendFramesToEngine, isTrue);
      expect(t0.screenShown, isTrue);
      final home = t0.steps.single;
      expect((home.name, home.beforeScreen), ('home', true));
      expect(home.longestUs, 9000, reason: 'building it held the thread');
      await t.pump();
    });

    testWidgets('waits for the parts Home reads itself', (t) async {
      final b = t.binding..resetFirstFrameSent();
      final t0 = trace();
      final first = Completer<int>(), second = Completer<int>();
      var done = false;
      unawaited(
        drawFirstScreen(() {
          t0.mark('home');
          runApp(_Part(first.future, brings: _Part(second.future)));
        }, trace: t0).then((_) => done = true),
      );
      await t.pump(const Duration(milliseconds: 40));
      expect(done, isFalse);
      // The first one brings another one with it.
      first.complete(1);
      await t.pump(const Duration(milliseconds: 40));
      expect(done, isFalse);
      expect(b.sendFramesToEngine, isFalse);
      second.complete(2);
      for (var i = 0; i < 5; i++) {
        await t.pump(const Duration(milliseconds: 4));
      }
      expect(done, isTrue);
      expect(FirstFramePart.allRead, isTrue);
      await t.pump();
      expect(find.byType(_Part), findsNWidgets(2));
    });

    testWidgets('does not wait long for a slow part', (t) async {
      final t0 = trace();
      var done = false;
      t.binding.resetFirstFrameSent();
      unawaited(
        drawFirstScreen(() {
          t0.mark('home');
          runApp(_Part(Completer<int>().future));
        }, trace: t0).then((_) => done = true),
      );
      final steps = firstFramePartsAtMost.inMilliseconds ~/ 4;
      for (var i = 0; i < steps - 5; i++) {
        await t.pump(const Duration(milliseconds: 4));
      }
      expect(done, isFalse);
      for (var i = 0; i < 10; i++) {
        await t.pump(const Duration(milliseconds: 4));
      }
      expect(done, isTrue);
      await t.pumpWidget(const SizedBox());
      expect(FirstFramePart.allRead, isTrue, reason: 'gone parts let go');
    });

    testWidgets('comes anyway when the library is slow', (t) async {
      final b = t.binding..resetFirstFrameSent();
      var done = false;
      unawaited(
        drawFirstScreen(() {}, trace: trace()).then((_) => done = true),
      );
      for (var i = 0; i < 300 && !done; i++) {
        await t.pump(const Duration(milliseconds: 4));
      }
      expect(done, isTrue);
      expect(b.sendFramesToEngine, isTrue);
      await t.pump();
    });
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

/// A part of the screen that shows [brings] once [read] is done.
class _Part extends StatefulWidget {
  const _Part(this.read, {this.brings});

  final Future<int> read;
  final Widget? brings;

  @override
  State<_Part> createState() => _PartState();
}

class _PartState extends State<_Part> with FirstFramePart {
  bool _known = false;

  @override
  void initState() {
    super.initState();
    widget.read.then((_) {
      partRead();
      if (mounted) setState(() => _known = true);
    });
  }

  @override
  Widget build(BuildContext context) =>
      _known ? widget.brings ?? const SizedBox() : const SizedBox();
}
