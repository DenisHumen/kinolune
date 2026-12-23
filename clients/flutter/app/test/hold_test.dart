// SPDX-License-Identifier: MPL-2.0
//
// BUG-257: a press and a hold of OK. A hold is a key that repeats; some
// remotes over HDMI never send the release, and their press must stay a
// press. A phone sends a whole hold as one message.

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/key_press.dart';
import 'package:kinolune/remote/remote_protocol.dart';
import 'package:kinolune/widgets/key_hold.dart';

void main() {
  late List<String> log;
  late KeyHold hold;

  const ok = LogicalKeyboardKey.select;
  const physical = PhysicalKeyboardKey.select;
  void down() => hold.handle(
    const KeyDownEvent(
      logicalKey: ok,
      physicalKey: physical,
      timeStamp: Duration.zero,
    ),
  );
  void repeat() => hold.handle(
    const KeyRepeatEvent(
      logicalKey: ok,
      physicalKey: physical,
      timeStamp: Duration.zero,
    ),
  );
  void up({bool synthesized = false}) => hold.handle(
    KeyUpEvent(
      logicalKey: ok,
      physicalKey: physical,
      timeStamp: Duration.zero,
      synthesized: synthesized,
    ),
  );

  setUp(() {
    KeyHold.forgetDevices();
    log = [];
    hold = KeyHold(
      onPress: () => log.add('press'),
      onHold: () => log.add('hold'),
    );
  });

  testWidgets('a press works on release', (t) async {
    down();
    await t.pump(const Duration(milliseconds: 200));
    expect(log, isEmpty);
    up();
    expect(log, ['press']);
    await t.pump(const Duration(seconds: 2));
    expect(log, ['press']);
  });

  testWidgets('a hold works when it is long enough, not on release', (t) async {
    down();
    await t.pump(const Duration(milliseconds: 300));
    repeat();
    expect(log, isEmpty);
    await t.pump(const Duration(milliseconds: 210));
    expect(log, ['hold']);
    repeat();
    up();
    expect(log, ['hold']);
  });

  testWidgets('a keyboard that begins to repeat late still holds', (t) async {
    // X11: 660 ms, longer than the hold itself.
    down();
    await t.pump(const Duration(milliseconds: 660));
    expect(log, isEmpty);
    repeat();
    expect(log, ['hold']);
    up();
    expect(log, ['hold']);
  });

  testWidgets('no repeat and no release: a press; the third is at once', (
    t,
  ) async {
    for (var i = 1; i <= 2; i++) {
      down();
      expect(log.length, i - 1);
      await t.pump(kNoRelease);
      expect(log.length, i);
      // Flutter makes the release up before the next press.
      up(synthesized: true);
      expect(log.length, i);
    }
    down();
    expect(log, ['press', 'press', 'press']);
    await t.pump(kNoRelease);
    expect(log.length, 3);
  });

  testWidgets('quick presses without a release are not lost', (t) async {
    down();
    await t.pump(const Duration(milliseconds: 200));
    down();
    expect(log, ['press']);
    await t.pump(kNoRelease);
    expect(log, ['press', 'press']);
  });

  testWidgets('a release after all: the device is not such a one', (t) async {
    for (var i = 0; i < 3; i++) {
      down();
      await t.pump(kNoRelease);
      up();
    }
    expect(log.length, 3);
    down();
    expect(log.length, 3, reason: 'waits for the release as before');
    up();
    expect(log.length, 4);
  });

  // Windows and Linux report the next press of a key whose release is lost
  // as a repeat. It looks like a key held since the page before, so it is
  // not a press.
  testWidgets('repeats without a press open nothing', (t) async {
    down();
    await t.pump(kNoRelease);
    expect(log, ['press']);
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(seconds: 2));
      repeat();
    }
    expect(log, ['press']);
  });

  testWidgets('a key taken away opens nothing', (t) async {
    down();
    hold.handle(
      const CancelledKeyUpEvent(
        logicalKey: ok,
        physicalKey: physical,
        timeStamp: Duration.zero,
      ),
    );
    await t.pump(const Duration(seconds: 2));
    expect(log, isEmpty);
  });

  testWidgets('a whole hold of a phone is one hold', (t) async {
    await t.pumpWidget(
      Focus(
        autofocus: true,
        onKeyEvent: (_, e) {
          hold.handle(e);
          return KeyEventResult.handled;
        },
        child: const SizedBox(),
      ),
    );
    await t.pump();
    expect(holdKey(ok, physical), isTrue);
    expect(log, ['hold']);
    pressKey(ok, physical);
    expect(log, ['hold', 'press']);
  });

  test('the phone says it in one command', () {
    for (final b in [RemoteButton.okHold, RemoteButton.backHold]) {
      final raw = RemoteCommand(b).encode();
      expect(raw, contains('"do":"${b.name}"'));
      expect(RemoteCommand.decode(raw)?.button, b);
    }
    expect(RemoteCommand.decode('{"v":1,"do":"menuHold"}'), isNull);
  });
}
