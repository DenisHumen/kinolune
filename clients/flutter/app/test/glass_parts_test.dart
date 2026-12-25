// SPDX-License-Identifier: MPL-2.0
//
// The parts DSN-054 gave to devices, the remote, notices and windows: what
// they do, not how they look (that is glass_devices_screenshots_test.dart).

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/remote/remote_protocol.dart';
import 'package:kinolune/remote/remote_wheel.dart';
import 'package:kinolune/screens/home_screen.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:kinolune/widgets/k_message.dart';
import 'package:kinolune/widgets/k_overlays.dart';
import 'package:kinolune/widgets/k_window.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

/// The app on its home page; what is tested is laid over it.
Future<BuildContext> _home(
  WidgetTester t, {
  FormFactor formFactor = FormFactor.phone,
  Size size = const Size(390, 844),
}) async {
  setSurface(t, size, dpr: formFactor == FormFactor.phone ? 2 : 1);
  final s = await demoServices();
  await t.pumpWidget(testApp(s, formFactor: formFactor));
  await settle(t);
  return t.element(find.byType(HomeScreen));
}

void main() {
  setUpAll(loadAppFonts);

  group('the wheel of the remote', () {
    Future<List<RemoteButton>> wheel(WidgetTester t) async {
      final sent = <RemoteButton>[];
      final context = await _home(t);
      showKDialog<void>(
        context: context,
        builder: (_) => Center(
          child: Material(
            type: MaterialType.transparency,
            child: RemoteWheel(size: 280, onPress: sent.add),
          ),
        ),
      ).ignore();
      await settle(t, 6);
      return sent;
    }

    testWidgets('a short touch of a side is one arrow, the lens is OK', (
      t,
    ) async {
      final sent = await wheel(t);
      await t.tap(find.byKey(const ValueKey('remote-left')));
      await settle(t, 4);
      expect(sent, [RemoteButton.left]);
      await t.tap(find.byKey(const ValueKey('remote-ok')));
      await settle(t, 4);
      expect(sent, [RemoteButton.left, RemoteButton.ok]);
    });

    testWidgets('a thumb sliding over it is one arrow for every step', (
      t,
    ) async {
      final sent = await wheel(t);
      final touch = await t.startGesture(
        t.getCenter(find.byType(RemoteWheel)) + const Offset(-60, 60),
      );
      // The side it landed on.
      expect(sent, [RemoteButton.left]);
      sent.clear();
      const step = RemoteWheel.swipeStep;
      for (var i = 0; i < 6; i++) {
        await touch.moveBy(const Offset(step / 2, 0));
      }
      expect(sent, List.filled(sent.length, RemoteButton.right));
      expect(sent.length, 3);
      sent.clear();
      for (var i = 0; i < 4; i++) {
        await touch.moveBy(const Offset(0, -step / 2));
      }
      expect(sent, List.filled(sent.length, RemoteButton.up));
      expect(sent.length, inInclusiveRange(1, 2));
      await touch.up();
      await settle(t, 6);
    });
  });

  group('a thumb that rests on the wheel', () {
    Future<(List<RemoteButton>, List<String>, Offset)> wheel(
      WidgetTester t,
    ) async {
      final sent = <RemoteButton>[];
      final felt = <String>[];
      final context = await _home(t);
      showKDialog<void>(
        context: context,
        builder: (_) => Center(
          child: Material(
            type: MaterialType.transparency,
            // As on the page of the remote: something that scrolls under it.
            child: SingleChildScrollView(
              child: RemoteWheel(size: 280, onPress: sent.add),
            ),
          ),
        ),
      ).ignore();
      await settle(t, 6);
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'HapticFeedback.vibrate') {
            felt.add('${call.arguments}');
          }
          return null;
        },
      );
      addTearDown(
        () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      return (sent, felt, t.getCenter(find.byType(RemoteWheel)));
    }

    testWidgets('on OK and slides sends the slide only, one click a step', (
      t,
    ) async {
      final (sent, felt, middle) = await wheel(t);
      final touch = await t.startGesture(middle);
      await t.pump(const Duration(milliseconds: 200));
      expect(sent, isEmpty);
      await touch.moveBy(const Offset(RemoteWheel.swipeStep + 2, 0));
      expect(sent, [RemoteButton.right]);
      await touch.moveBy(const Offset(RemoteWheel.swipeStep, 0));
      await touch.up();
      await settle(t, 6);
      expect(sent, [RemoteButton.right, RemoteButton.right]);
      expect(felt, List.filled(2, 'HapticFeedbackType.selectionClick'));
    });

    testWidgets('and leaves without sliding is OK, once', (t) async {
      final (sent, _, middle) = await wheel(t);
      final touch = await t.startGesture(middle);
      await t.pump(const Duration(milliseconds: 900));
      await touch.moveBy(const Offset(4, 3));
      expect(sent, isEmpty);
      await touch.up();
      await settle(t, 6);
      expect(sent, [RemoteButton.ok]);
    });

    testWidgets('on an arrow: at once, again while held, never after a slide', (
      t,
    ) async {
      final (sent, _, middle) = await wheel(t);
      final touch = await t.startGesture(middle + const Offset(0, 110));
      // No wait for the page that scrolls.
      expect(sent, [RemoteButton.down]);
      await t.pump(const Duration(milliseconds: 460));
      await t.pump(const Duration(milliseconds: 330));
      expect(sent, List.filled(4, RemoteButton.down));
      sent.clear();
      await touch.moveBy(const Offset(-20, 0));
      await t.pump(const Duration(milliseconds: 900));
      expect(sent, isEmpty);
      await touch.up();
      await settle(t, 6);
      expect(sent, isEmpty);
    });
  });

  group('a short message', () {
    testWidgets('is one capsule; «Undo» works once and it goes', (t) async {
      final context = await _home(t);
      var undone = 0;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Removed'),
          persist: false,
          action: SnackBarAction(label: 'Undo', onPressed: () => undone++),
        ),
      );
      await settle(t, 6);
      expect(find.byType(KMessage), findsOneWidget);
      // As wide as its words, in the middle of the screen.
      final words = t.getRect(find.text('Removed'));
      final undo = t.getRect(find.text('Undo'));
      expect(words.left, greaterThan(40));
      expect(undo.right, lessThan(390 - 40));
      await t.tap(find.text('Undo'));
      await t.tap(find.text('Undo'), warnIfMissed: false);
      await settle(t, 10);
      expect(undone, 1);
      expect(find.byType(KMessage), findsNothing);
    });

    testWidgets('keeps the time and the way of going of the message', (
      t,
    ) async {
      final context = await _home(t);
      for (final persist in [true, false]) {
        final dressed = dressMessage(
          context,
          SnackBar(
            content: const Text('Words'),
            duration: const Duration(seconds: 9),
            persist: persist,
          ),
        );
        expect(dressed.content, isA<KMessage>());
        expect(dressed.persist, persist);
        expect(dressed.duration, const Duration(seconds: 9));
      }
    });

    testWidgets('with an action goes away by itself', (t) async {
      final context = await _home(t);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Removed'),
          duration: const Duration(seconds: 2),
          persist: false,
          action: SnackBarAction(label: 'Undo', onPressed: () {}),
        ),
      );
      await settle(t, 6);
      expect(find.byType(KMessage), findsOneWidget);
      await t.pump(const Duration(seconds: 3));
      await settle(t, 10);
      expect(find.byType(KMessage), findsNothing);
    });
  });

  group('the actions of a window', () {
    Future<(Rect, Rect)> actions(WidgetTester t, String main) async {
      final context = await _home(t);
      showKDialog<void>(
        context: context,
        builder: (_) => Center(
          child: SizedBox(
            width: 300,
            child: KActions(
              children: [
                KButton(
                  key: const ValueKey('out'),
                  onPressed: () {},
                  label: 'No',
                ),
                KButton(
                  key: const ValueKey('main'),
                  onPressed: () {},
                  label: main,
                ),
              ],
            ),
          ),
        ),
      ).ignore();
      await settle(t, 6);
      return (
        t.getRect(find.byKey(const ValueKey('out'))),
        t.getRect(find.byKey(const ValueKey('main'))),
      );
    }

    testWidgets('share a row while the words fit', (t) async {
      final (out, main) = await actions(t, 'Yes');
      expect(out.width, moreOrLessEquals(main.width, epsilon: 1));
      expect(out.right, lessThan(main.left));
      expect(out.center.dy, moreOrLessEquals(main.center.dy, epsilon: 1));
    });

    testWidgets('stand one under the other with long words, the main on top', (
      t,
    ) async {
      final (out, main) = await actions(t, 'Remove it from the server');
      expect(main.bottom, lessThan(out.top));
      expect(main.width, moreOrLessEquals(300, epsilon: 1));
      expect(out.width, moreOrLessEquals(300, epsilon: 1));
      expect(t.takeException(), isNull);
    });
  });

  group('a sheet', () {
    Future<Rect> sheet(WidgetTester t, FormFactor formFactor, Size size) async {
      final context = await _home(t, formFactor: formFactor, size: size);
      showKSheet<void>(
        context: context,
        builder: (_) =>
            const SizedBox(key: ValueKey('inside'), height: 200, width: 320),
      ).ignore();
      await settle(t, 8);
      return t.getRect(find.byKey(const ValueKey('inside')));
    }

    testWidgets('comes from below on a phone', (t) async {
      final r = await sheet(t, FormFactor.phone, const Size(390, 844));
      expect(r.bottom, greaterThan(780));
    });

    for (final (name, ff, size) in const [
      ('a tablet', FormFactor.phone, Size(834, 1112)),
      ('a computer', FormFactor.desktop, Size(1280, 800)),
      ('a TV', FormFactor.tv, Size(960, 540)),
    ]) {
      testWidgets('is a window in the middle on $name', (t) async {
        final r = await sheet(t, ff, size);
        expect(r.center.dx, moreOrLessEquals(size.width / 2, epsilon: 4));
        expect(r.center.dy, moreOrLessEquals(size.height / 2, epsilon: 40));
      });
    }
  });
}
