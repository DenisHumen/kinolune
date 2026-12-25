// SPDX-License-Identifier: MPL-2.0
//
// DSN-054: Streams in "glass and light". What the look promises and a
// picture does not show: the lead follows the card that is looked at, one
// menu holds the choices of a chip, the heard stream is the larger one, a
// page that slides in still has its light, words taken off a list come back.

import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_twitch.dart';
import 'package:kinolune/fakes/fake_twitch_archive.dart';
import 'package:kinolune/features/twitch/chat/chat_settings.dart';
import 'package:kinolune/features/twitch/chat/chat_settings_page.dart';
import 'package:kinolune/features/twitch/chat/chat_view.dart';
import 'package:kinolune/features/twitch/chat/name_color.dart';
import 'package:kinolune/flavor.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/twitch/stream_parts.dart';
import 'package:kinolune/screens/twitch/channel/channel_data.dart';
import 'package:kinolune/screens/twitch/twitch_archive_screens.dart';
import 'package:kinolune/screens/twitch/twitch_browse.dart';
import 'package:kinolune/screens/twitch/twitch_channel_screen.dart';
import 'package:kinolune/screens/twitch/twitch_clip.dart';
import 'package:kinolune/screens/twitch/twitch_player_screen.dart';
import 'package:kinolune/screens/twitch/twitch_widgets.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/shell/film_route.dart';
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
      // Not the letter under the round picture.
      String lead() => t
          .widgetList<Text>(
            find.descendant(
              of: _key('twitch-lead'),
              matching: find.byType(Text),
            ),
          )
          .map((w) => w.data!)
          .firstWhere((s) => s.length > 1);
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

  group('the live dot is whole', () {
    /// Every dot on a round picture lies inside the circle the picture (and
    /// the focus round it) is cut by.
    void whole(WidgetTester t, Finder within) {
      final avatars = find.descendant(
        of: within,
        matching: find.byWidgetPredicate((w) => w is TwitchAvatar && w.live),
      );
      expect(avatars, findsWidgets);
      for (final a in avatars.evaluate()) {
        final circle = t.getRect(find.byWidget(a.widget));
        final dot = t.getRect(
          find.descendant(
            of: find.byWidget(a.widget),
            matching: find.byType(LiveDot),
          ),
        );
        expect(dot.width, greaterThanOrEqualTo(6));
        expect(
          (dot.center - circle.center).distance + dot.width / 2,
          lessThanOrEqualTo(circle.width / 2),
        );
      }
    }

    testWidgets('on the rail and in the rows of channels', (t) async {
      await _open(t);
      whole(t, _key('twitch-rail'));
      await t.tap(_key('twitch-tab-channels'));
      await settle(t);
      whole(t, _key('twitch-channel-pixelheron'));
      await _close(t);
    });

    testWidgets('in the favourites of a phone', (t) async {
      await _open(t, ff: FormFactor.phone, size: const Size(390, 1600));
      whole(t, _key('twitch-row-favorites'));
      await _close(t);
    });
  });

  group('tabs', () {
    const phone = Size(390, 844);
    Finder strip(String tab) =>
        find.ancestor(of: _key(tab), matching: find.byType(TabStrip));
    void shown(WidgetTester t, String tab) {
      final box = t.getRect(strip(tab)), at = t.getRect(_key(tab));
      expect(at.left, greaterThanOrEqualTo(box.left - .5));
      expect(at.right, lessThanOrEqualTo(box.right + .5));
      expect(box.right, lessThanOrEqualTo(phone.width));
    }

    testWidgets('the chosen one comes into view: opened at it, tapped', (
      t,
    ) async {
      await _open(t, ff: FormFactor.phone, size: phone);
      const channel = TwitchChannel(
        login: 'pixelheron',
        displayName: 'PixelHeron',
        userId: '7001',
      );
      await _push(
        t,
        const TwitchChannelScreen(
          channel: channel,
          initialTab: TwitchChannelTab.about,
        ),
      );
      shown(t, 'twitch-channel-tab-about');
      // The end that goes on fades.
      expect(
        find.descendant(
          of: strip('twitch-channel-tab-about'),
          matching: find.byType(ShaderMask),
        ),
        findsOne,
      );
      await t.tap(_key('twitch-channel-tab-schedule'));
      await settle(t, 20);
      shown(t, 'twitch-channel-tab-schedule');
      await _close(t);
    });

    for (final locale in ['ru', 'uk']) {
      for (final width in [360.0, 390.0]) {
        testWidgets('large text: one capsule beside the tools, $locale, '
            '${width.toInt()}', (t) async {
          t.platformDispatcher.textScaleFactorTestValue = 2;
          addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
          setSurface(t, Size(width, 800));
          final services = await twitchServices();
          await services.setLocale(Locale(locale));
          await t.pumpWidget(
            testApp(
              services,
              section: Section.twitch,
              formFactor: FormFactor.phone,
            ),
          );
          await settle(t);
          expect(t.takeException(), isNull);
          final tabs = t.getRect(strip('twitch-tab-home'));
          final search = t.getRect(_key('twitch-tab-search'));
          expect(tabs.left, greaterThan(0));
          expect(tabs.right, lessThan(search.left));
          expect(search.right, lessThan(width));
          // The glass is as wide as what lies on it.
          final glass = t.widget<PaGlassDrops>(
            find.descendant(
              of: find.byType(TabsAndTools),
              matching: find.byType(PaGlassDrops),
            ),
          );
          expect(glass.drops, hasLength(2));
          expect(glass.drops.first.rect.width, closeTo(tabs.width, .5));
          await _close(t);
        });
      }
    }
  });

  testWidgets('no more than three blurs lie on a page', (t) async {
    // Without the lens of the real device every piece of glass is one filter.
    int blurs() => find.byType(BackdropFilter).hitTestable().evaluate().length;
    int all() => find.byType(BackdropFilter).evaluate().length;
    for (final (ff, size) in [
      (FormFactor.desktop, const Size(1440, 900)),
      (FormFactor.phone, const Size(390, 844)),
    ]) {
      await _open(t, ff: ff, size: size);
      expect(blurs() <= 3 && all() <= 3, isTrue, reason: '$ff home: ${all()}');
      final tabs = [
        for (final e
            in find
                .byWidgetPredicate(
                  (w) => switch (w.key) {
                    ValueKey<String>(:final value) => value.startsWith(
                      'twitch-tab-',
                    ),
                    _ => false,
                  },
                )
                .evaluate())
          e.widget.key!,
      ];
      expect(tabs.length, greaterThan(1));
      for (final k in tabs) {
        await t.ensureVisible(find.byKey(k));
        await settle(t, 4);
        await t.tap(find.byKey(k));
        await settle(t, 12);
        expect(all(), lessThanOrEqualTo(3), reason: '$ff $k');
      }
      await t.ensureVisible(find.byKey(tabs.first));
      await t.tap(find.byKey(tabs.first));
      await settle(t, 12);
      await _push(
        t,
        const TwitchChannelScreen(
          channel: TwitchChannel(
            login: 'pixelheron',
            displayName: 'PixelHeron',
            userId: '7001',
          ),
        ),
      );
      expect(all(), lessThanOrEqualTo(3), reason: '$ff channel');
      await _close(t);
    }
  });

  group('on a TV white is only the focus', () {
    /// The capsules filled with the colour of the focus or of the main button.
    int white(WidgetTester t) => find
        .byWidgetPredicate((w) {
          if (w is! AnimatedContainer) return false;
          final d = w.decoration;
          return d is BoxDecoration &&
              (d.color == KColors.focusFill || d.color == KColors.accent);
        })
        .evaluate()
        .length;

    testWidgets('an empty page', (t) async {
      setSurface(t, const Size(960, 540));
      final services = await demoServices(
        twitch: FakeTwitchBackend(now: demoNow),
      );
      await services.setShowTwitch(true);
      await t.pumpWidget(
        testApp(services, section: Section.twitch, formFactor: FormFactor.tv),
      );
      await settle(t);
      expect(find.byType(PaCrescent), findsOne);
      expect(white(t), lessThanOrEqualTo(1));
      await _close(t);
    });

    testWidgets('a window with a main button', (t) async {
      await _open(t, ff: FormFactor.tv, size: const Size(960, 540));
      final nav = t
          .state<AppShellState>(find.byType(AppShell))
          .navigatorOf(Section.twitch)!;
      // Not awaited: the window is closed with the page.
      // ignore: unawaited_futures
      showTwitchClipReady(
        nav.context,
        const TwitchNewClip(
          slug: 'MadeUpClip',
          url: 'https://clips.twitch.tv/MadeUpClip',
          editUrl: 'https://clips.twitch.tv/MadeUpClip/edit',
          title: 'PixelHeron live',
        ),
      );
      await settle(t);
      final card = find.byType(TwitchClipReadyCard);
      expect(card, findsOne);
      final buttons = find.descendant(
        of: card,
        matching: find.byWidgetPredicate(
          (w) =>
              w is AnimatedContainer &&
              w.decoration is BoxDecoration &&
              (w.decoration! as BoxDecoration).color == KColors.accent,
        ),
      );
      expect(buttons, findsNothing);
      await _close(t);
    });
  });

  group('a page grows out of what was touched', () {
    Route<Object?>? top(WidgetTester t, Finder page) =>
        ModalRoute.of(t.element(page));

    Future<void> channel(WidgetTester t) async {
      await t.tap(_key('twitch-tab-channels'));
      await settle(t);
      await t.tap(
        find
            .descendant(
              of: _key('twitch-channel-novamarsh'),
              matching: find.text('NovaMarsh'),
            )
            .first,
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 60));
    }

    testWidgets('a channel out of its picture, a category out of its cover', (
      t,
    ) async {
      await _open(t);
      await channel(t);
      final route = top(t, find.byType(TwitchChannelScreen));
      expect(route, isA<FilmRoute<void>>());
      // The round picture of the row, not the row.
      final from = (route! as FilmRoute<void>).origin.rect;
      expect(from.width, from.height);
      await settle(t, 20);
      expect(find.byType(TwitchChannelScreen), findsOne);
      route.navigator!.pop();
      await settle(t, 20);
      expect(find.byType(TwitchChannelScreen), findsNothing);
      await t.tap(_key('twitch-tab-browse'));
      await settle(t);
      await t.tap(find.byType(TwitchCategoryCard).first);
      await t.pump();
      await t.pump(const Duration(milliseconds: 60));
      expect(top(t, find.byType(TwitchCategoryScreen)), isA<FilmRoute<void>>());
      await settle(t, 20);
      await _close(t);
    });

    testWidgets('with reduced motion it opens as any other', (t) async {
      t.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
      await _open(t);
      await channel(t);
      expect(
        top(t, find.byType(TwitchChannelScreen)),
        isA<MaterialPageRoute<void>>(),
      );
      await settle(t);
      await _close(t);
    });
  });

  test('the chat over the picture keeps 4.5:1 over a white frame', () {
    final before = KColors.palette;
    addTearDown(() => KColors.palette = before);
    for (final palette in PaPalette.values.values) {
      KColors.palette = palette;
      final c = palette.dark;
      const white = Color(0xFFFFFFFF);
      final ground = Color.alphaBlend(ChatOverPicture.shade, white);
      final mention = Color.alphaBlend(
        KColors.overlay(ChatStyle.mentionTint),
        ground,
      );
      double on(Color text, Color ground) =>
          contrastRatio(Color.alphaBlend(text, ground), ground);
      expect(on(c.textPrimary, ground), greaterThanOrEqualTo(7));
      expect(on(c.textSecondary, ground), greaterThanOrEqualTo(4.5));
      expect(on(c.textPrimary, mention), greaterThanOrEqualTo(4.5));
      final quiet = Color.lerp(c.textSecondary, c.textPrimary, .5)!;
      expect(on(quiet, mention), greaterThanOrEqualTo(4.5));
      for (final name in const [
        Color(0xFF0000FF), Color(0xFF8A2BE2), Color(0xFFB22222), //
        Color(0xFF2E8B57), Color(0xFF483D8B), Color(0xFF000000), //
      ]) {
        expect(
          on(readable(name, ChatOverPicture.lightest), ground),
          greaterThanOrEqualTo(4.5),
        );
        expect(on(readable(name, mention), mention), greaterThanOrEqualTo(4.5));
      }
    }
  });

  testWidgets('the shade under it is whole before the first letter', (t) async {
    await t.pumpWidget(
      MaterialApp(
        theme: buildKinoluneTheme(FormFactor.phone),
        home: const Align(
          alignment: Alignment.centerRight,
          child: SizedBox(
            width: 320 + ChatShade.feather,
            child: ChatShade(child: Text('w', key: ValueKey('word'))),
          ),
        ),
      ),
    );
    final even = find.descendant(
      of: find.byType(ChatShade),
      matching: find.byWidgetPredicate(
        (w) => w is ColoredBox && w.color == ChatOverPicture.shade,
      ),
    );
    expect(even, findsOne);
    expect(
      t.getRect(_key('word')).left,
      greaterThanOrEqualTo(t.getRect(even).left),
    );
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
