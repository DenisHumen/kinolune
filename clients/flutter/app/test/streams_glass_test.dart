// SPDX-License-Identifier: MPL-2.0
//
// DSN-054: Streams in "glass and light". What the look promises and a
// picture does not show: the lead follows the card that is looked at, one
// menu holds the choices of a chip, the heard stream is the larger one, a
// page that slides in still has its light, words taken off a list come back.

import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_twitch_archive.dart';
import 'package:kinolune/features/twitch/chat/chat_settings.dart';
import 'package:kinolune/features/twitch/chat/chat_settings_page.dart';
import 'package:kinolune/features/twitch/chat/name_color.dart';
import 'package:kinolune/flavor.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/twitch/stream_parts.dart';
import 'package:kinolune/screens/twitch/twitch_archive_screens.dart';
import 'package:kinolune/screens/twitch/twitch_widgets.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/theme/room.dart';
import 'package:kinolune/twitch/twitch_models.dart';
import 'package:kinolune/twitch/twitch_multiview.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';

import 'support/test_app.dart';

Finder _key(String k) => find.byKey(ValueKey<String>(k));

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 3);
}

Future<void> _open(
  WidgetTester t, {
  FormFactor ff = FormFactor.desktop,
  Size size = const Size(1440, 900),
}) async {
  setSurface(t, size);
  await t.pumpWidget(
    testApp(await twitchServices(), section: Section.twitch, formFactor: ff),
  );
  await settle(t);
}

/// Puts [page] on the section's navigator.
Future<void> _push(WidgetTester t, Widget page) async {
  final nav = t
      .state<AppShellState>(find.byType(AppShell, skipOffstage: false))
      .navigatorOf(Section.twitch)!;
  // Not awaited: the route completes when it is popped.
  // ignore: unawaited_futures
  nav.push(MaterialPageRoute<void>(builder: (_) => page));
  await settle(t);
}

void main() {
  setUpAll(loadAppFonts);

  group('on air is what is lit', () {
    testWidgets('the lead of Home becomes the stream that is looked at', (
      t,
    ) async {
      FocusManager.instance.highlightStrategy =
          FocusHighlightStrategy.alwaysTraditional;
      addTearDown(
        () => FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.automatic,
      );
      await _open(t);
      String lead() => t
          .widget<Text>(
            find
                .descendant(
                  of: _key('twitch-lead'),
                  matching: find.byType(Text),
                )
                .first,
          )
          .data!;
      expect(lead(), 'PixelHeron');
      final mouse = await t.createGesture(kind: .mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(t.getCenter(_key('twitch-live-viewers-novamarsh')));
      await settle(t, 20);
      expect(lead(), 'NovaMarsh');
      // It stays when the mouse goes to its button.
      await mouse.moveTo(t.getCenter(_key('twitch-lead-watch')));
      await settle(t, 20);
      expect(lead(), 'NovaMarsh');
      await _close(t);
    });

    testWidgets('the red dot is the only red of the page', (t) async {
      await _open(t);
      expect(find.byType(LiveDot), findsWidgets);
      for (final e in find.byType(Text).evaluate()) {
        final c = DefaultTextStyle.of(e).style
            .merge((e.widget as Text).style)
            .color;
        if (c == null) continue;
        final hsl = HSLColor.fromColor(c);
        final red = hsl.hue < 20 || hsl.hue > 340;
        expect(
          hsl.saturation > .4 && red && c.a > .2,
          isFalse,
          reason: 'red words: ${(e.widget as Text).data}',
        );
      }
      await _close(t);
    });

    testWidgets('the dot breathes, and stands still under reduced motion', (
      t,
    ) async {
      Future<int> moves({required bool still}) async {
        if (still) {
          t.platformDispatcher.accessibilityFeaturesTestValue =
              const FakeAccessibilityFeatures(disableAnimations: true);
          addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
        }
        await t.pumpWidget(
          MaterialApp(
            key: ValueKey(still),
            theme: buildKinoluneTheme(FormFactor.phone),
            home: const Center(child: LiveDot(size: 10, breathing: true)),
          ),
        );
        await t.pump(const Duration(seconds: 1));
        return t.binding.transientCallbackCount;
      }

      expect(await moves(still: false), greaterThan(0));
      expect(await moves(still: true), 0);
    });

    test('chapters are tones of one light, the longest the brightest', () {
      const hour = Duration(hours: 1);
      final tones = chapterTones(const [
        TwitchChapter(gameId: 'talk', start: Duration.zero, end: hour),
        TwitchChapter(gameId: 'game', start: hour, end: Duration(hours: 4)),
        TwitchChapter(gameId: 'talk', start: Duration(hours: 4)),
      ], const Duration(hours: 5));
      expect(tones.keys, unorderedEquals(['talk', 'game']));
      expect(tones['game'], greaterThan(tones['talk']!));
    });

    test('who is heard has the larger frame; all stay in the area', () {
      const area = Size(1600, 900);
      for (var heard = 0; heard < 4; heard++) {
        final slots = multiviewSlots(
          MultiviewLayout.grid,
          4,
          area,
          heard: heard,
        );
        double of(Rect r) => r.width * r.height;
        for (var i = 0; i < 4; i++) {
          if (i != heard) expect(of(slots[heard]), greaterThan(of(slots[i])));
          for (var j = i + 1; j < 4; j++) {
            expect(slots[i].overlaps(slots[j]), isFalse);
          }
        }
        expect(slots.last.bottomRight, Offset(area.width, area.height));
      }
      // Nobody is heard: even.
      final even = multiviewSlots(MultiviewLayout.pair, 2, area);
      expect(even[0].size, even[1].size);
    });
  });

  test('names of the chat keep 4.5:1 on the page in any light', () {
    // The page under the brightest lamp of each hue, as the shader adds it.
    final base = KColors.bgBase;
    double lift(double b, double c) =>
        math.min(1, b + math.pow(math.min(c, 1), 1 / 2.2) * (1 - b));
    for (final (r, g, b) in [
      (1.0, 1.0, 1.0), (1.0, .0, .0), (.0, 1.0, .0), (.0, .0, 1.0), //
      (1.0, .5, .0), (.0, 1.0, 1.0), (1.0, .0, 1.0), (.5, .5, 1.0), //
    ]) {
      final k = roomCeiling / (.2126 * r + .7152 * g + .0722 * b);
      final page = Color.from(
        alpha: 1,
        red: lift(base.r, r * k),
        green: lift(base.g, g * k),
        blue: lift(base.b, b * k),
      );
      for (final name in const [
        Color(0xFF0000FF), Color(0xFF8A2BE2), Color(0xFFB22222), //
        Color(0xFF2E8B57), Color(0xFF483D8B), Color(0xFF000000), //
      ]) {
        expect(
          contrastRatio(readable(name, roomLightest), page),
          greaterThanOrEqualTo(4.5),
          reason: '$name on $page',
        );
      }
    }
  });

  testWidgets('a page with its own room that slides in: its lamp stands '
      'where the picture is', (t) async {
    PaAmbientLight.forceMode = PaAmbientMode.still;
    addTearDown(() => PaAmbientLight.forceMode = PaAmbientMode.off);
    setSurface(t, const Size(390, 844));
    final light = await t.runAsync(
      () => PaRoomField.solid(const Color(0xFFB04080), 390 / 340, .05),
    );
    final nav = GlobalKey<NavigatorState>();
    await t.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        theme: buildKinoluneTheme(FormFactor.phone),
        home: const SizedBox(),
      ),
    );
    // Not awaited: the route completes when it is popped.
    // ignore: unawaited_futures
    nav.currentState!.push(
      PageRouteBuilder<void>(
        transitionDuration: const Duration(milliseconds: 400),
        pageBuilder: (_, _, _) => KRoomBackdrop(
          base: KColors.bgBase,
          child: Align(
            alignment: Alignment.topCenter,
            child: KRoomSource(
              art: 'lamp',
              peek: (_) => light,
              load: (_) async => light,
              child: const SizedBox(width: 390, height: 340),
            ),
          ),
        ),
        transitionsBuilder: (_, animation, _, child) => SlideTransition(
          position: Tween(
            begin: const Offset(0, 1),
            end: Offset.zero,
          ).animate(animation),
          child: child,
        ),
      ),
    );
    await settle(t, 20);
    final (_, lamp) = KRoom.maybeOf(t.element(find.byType(KRoomSource)))!.lamps;
    expect(lamp!.screen, const Rect.fromLTWH(0, 0, 390, 340));
    expect(lamp.gain, closeTo(1, .01));
    await _close(t);
  });

  testWidgets('a chip opens its choices, the chosen one is marked; a pick '
      'closes it and is told once', (t) async {
    final picked = <int>[];
    await _open(t);
    await _push(
      t,
      Center(
        child: ChoicePill<int>(
          key: const ValueKey('chip'),
          name: 'Order',
          value: 1,
          choices: const [
            (value: 1, label: 'First', key: ValueKey('c1')),
            (value: 2, label: 'Second', key: ValueKey('c2')),
          ],
          onPicked: picked.add,
        ),
      ),
    );
    expect(find.text('First'), findsOne);
    expect(find.text('Second'), findsNothing);
    await t.tap(_key('chip'));
    await settle(t, 8);
    // Only the chosen one has the tick.
    Finder tick(String k) => find.descendant(
      of: _key(k),
      matching: find.byIcon(Icons.check_rounded),
    );
    expect(tick('c1'), findsOne);
    expect(tick('c2'), findsNothing);
    await t.tap(_key('c2'));
    await settle(t, 8);
    expect(picked, [2]);
    expect(_key('c1'), findsNothing);
    await _close(t);
  });

  testWidgets('the rule of a channel is a sentence with four chips', (t) async {
    if (!AppFlavor.twitchArchive) return;
    setSurface(t, const Size(1440, 900));
    final archive = FakeTwitchArchive();
    final services = await twitchServices(twitchArchive: archive);
    await services.preferences.write(
      Preferences.twitchRecordWarningAccepted,
      'true',
    );
    await t.pumpWidget(testApp(services, section: Section.twitch));
    await settle(t);
    await _push(
      t,
      const TwitchRecordRuleScreen(
        userId: '7002',
        displayName: 'LunaForge',
        categories: [('504', 'Neon Drift')],
      ),
    );
    expect(find.byType(ChoicePill<String>), findsOne);
    expect(find.byType(ChoicePill<int>), findsNWidgets(2));
    await t.tap(_key('twitch-rule-enabled'));
    await settle(t);
    // Another number than those of the menu.
    await t.tap(_key('twitch-rule-keep-last'));
    await settle(t);
    await t.tap(_key('twitch-rule-number-other'));
    await settle(t);
    await t.enterText(_key('twitch-rule-number'), '7');
    await t.tap(_key('twitch-rule-number-ok'));
    await settle(t);
    final rule = (await archive.rules(services.archiveProfileId))
        .singleWhere((r) => r.userId == '7002');
    expect(rule.enabled, isTrue);
    expect(rule.keepLast, 7);
    expect(find.text('the last 7'), findsOne);
    await _close(t);
  });

  testWidgets('chat settings: a word leaves with one press and «Undo» '
      'brings it back', (t) async {
    var saved = const ChatSettings(highlightKeywords: ['lantern']);
    await _open(t, ff: FormFactor.phone, size: const Size(390, 844));
    await _push(
      t,
      TwitchChatSettingsPage(settings: saved, onChanged: (s) => saved = s),
    );
    final word = find.text('lantern');
    await t.ensureVisible(word);
    await settle(t, 4);
    await t.tap(word);
    await settle(t, 6);
    expect(saved.highlightKeywords, isEmpty);
    await t.tap(find.text('Undo'));
    await settle(t, 6);
    expect(saved.highlightKeywords, ['lantern']);
    await _close(t);
  });

  testWidgets('no Material menu, list tile or chip is left in the section', (
    t,
  ) async {
    await _open(t, ff: FormFactor.phone, size: const Size(390, 844));
    for (final tab in ['home', 'browse', 'channels']) {
      await t.tap(_key('twitch-tab-$tab'));
      await settle(t);
      expect(find.byType(ListTile), findsNothing);
      expect(find.byType(PopupMenuButton), findsNothing);
      expect(find.byType(ChoiceChip), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byType(KFocusable), findsWidgets);
      expect(t.takeException(), isNull);
    }
    await _close(t);
  });
}
