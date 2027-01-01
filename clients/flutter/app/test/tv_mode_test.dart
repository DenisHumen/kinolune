// SPDX-License-Identifier: MPL-2.0
//
// TV-005: «Режим ТВ» of a computer and a gamepad in it. With
// KINOLUNE_SCREENSHOTS_DIR set the frames go there.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gamepads/gamepads.dart' show GamepadButton;
import 'package:kinolune/cast/cast_controller.dart';
import 'package:kinolune/cast/cast_platform.dart';
import 'package:kinolune/cast/cast_plan.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/app_menu.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/tv_mode_settings.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/theme/kinolune_theme.dart' show KDensity;
import 'package:kinolune/tv_mode/gamepad_input.dart';
import 'package:kinolune/tv_mode/pad_actions.dart';
import 'package:kinolune/tv_mode/tv_mode.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_cast.dart';
import 'support/test_app.dart';

AppShellState _shell(WidgetTester t) => t.state(find.byType(AppShell));
final _tvMenu = find.byKey(const ValueKey('nav-top-menu'));

void main() {
  setUpAll(loadAppFonts);

  Future<AppServices> open(
    WidgetTester t, {
    Size size = const Size(1440, 900),
    FormFactor ff = FormFactor.desktop,
  }) async {
    setSurface(t, size);
    final s = await demoServices();
    s.locale.value = const Locale('ru');
    await t.pumpWidget(testApp(s, formFactor: ff));
    await settle(t);
    return s;
  }

  testWidgets('BUG-213: a screen reader sees the button at its own size', (
    t,
  ) async {
    final handle = t.ensureSemantics();
    await open(t);
    final button = find.byKey(const ValueKey('nav-tv-mode'));
    final node = t.getSemantics(button);
    expect(node.label, 'Режим ТВ');
    expect(node.rect.size, t.getSize(button));
    handle.dispose();
  });

  testWidgets('opens and closes while the app runs; the section stays', (
    t,
  ) async {
    final s = await open(t);
    expect(_tvMenu, findsNothing);
    _shell(t).select(Section.movies);
    await settle(t);
    await t.tap(find.byKey(const ValueKey('nav-tv-mode')));
    await throughCurtain(t);
    expect(_tvMenu, findsOneWidget);
    expect(_shell(t).section, Section.movies);
    // Drawn as on a TV, whatever the monitor; a 16:10 one has more height.
    final page = t.element(_tvMenu);
    expect(MediaQuery.sizeOf(page), const Size(960, 600));
    expect(FormFactorScope.of(page), FormFactor.tv);
    expect(t.takeException(), isNull);
    await capture(t, 'tv-005-movies');
    _shell(t).select(Section.home);
    await settle(t);
    await capture(t, 'tv-005-home');
    // DSN-064: the way out is the first line of the quick menu.
    await t.tap(find.byKey(const ValueKey('nav-tv-clock')));
    await settle(t, 8);
    await capture(t, 'dsn-064-quick-menu');
    await t.tap(find.byKey(const ValueKey('tv-quick-window')));
    await throughCurtain(t);
    expect(_tvMenu, findsNothing);
    expect(s.tvMode.on, isFalse);
    expect(MediaQuery.sizeOf(t.element(find.byType(AppShell))).height, 900);
  });

  testWidgets('the frames of a 1080p television, through the real scale', (
    t,
  ) async {
    final s = await open(t, size: const Size(1920, 1080));
    s.tvMode.set(true);
    await settle(t);
    await capture(t, 'bug-257-home');
    _shell(t).select(Section.movies);
    await settle(t);
    await capture(t, 'bug-257-movies');
    _shell(t).select(Section.settings);
    await settle(t);
    await capture(t, 'bug-257-settings');
    expect(t.takeException(), isNull);
  });

  testWidgets('Ctrl+Shift+T both ways', (t) async {
    setSurface(t, const Size(1440, 900));
    final s = await demoServices();
    await t.pumpWidget(testApp(s));
    await settle(t);
    ShellMenuActions(AppMenuModel.instance).toggleTvMode();
    await throughCurtain(t);
    expect(s.tvMode.on, isTrue);
    ShellMenuActions(AppMenuModel.instance).toggleTvMode();
    await throughCurtain(t);
    expect(s.tvMode.on, isFalse);
  });

  testWidgets('a gamepad walks the app: sections, a card, its page and back', (
    t,
  ) async {
    final s = await open(t);
    s.tvMode.set(true);
    await settle(t);
    final pad = StreamController<PadInput>.broadcast(sync: true);
    final input = GamepadInput(
      actions: ShellPadActions(() => s.tvMode),
      input: pad.stream,
      focused: () => true,
    )..start();
    Future<void> press(GamepadButton b) async {
      pad.add(PadInput.button(b, 1));
      pad.add(PadInput.button(b, 0));
      await settle(t, 6);
    }

    await press(GamepadButton.rightBumper);
    expect(_shell(t).section, Section.movies);
    await press(GamepadButton.leftBumper);
    expect(_shell(t).section, Section.home);
    await press(GamepadButton.rightBumper);
    // Into the page and onto a card.
    for (var i = 0; i < 4; i++) {
      await press(GamepadButton.dpadDown);
    }
    final nav = _shell(t).navigatorOf(Section.movies)!;
    expect(nav.canPop(), isFalse);
    await press(GamepadButton.a);
    expect(nav.canPop(), isTrue, reason: 'A opened the film');
    await press(GamepadButton.b);
    expect(nav.canPop(), isFalse, reason: 'B went back');
    input.stop();
    await pad.close();
  });

  testWidgets('BUG-287: Down from the menu goes to the page, not to the bar '
      'over it', (t) async {
    final s = await open(t);
    // DSN-064: the music is in the menu, a film cast to a TV still over the
    // page.
    final cast = await castingTo(
      const CastDevice(id: 'cc1', name: 'TV', tech: CastTech.googleCast),
    );
    CastController.instance = cast;
    addTearDown(() => CastController.instance = null);
    s.tvMode.set(true);
    await settle(t);
    final mini = find.byKey(const ValueKey('cast-mini-bar'));
    expect(mini, findsOneWidget);
    bool inside(Finder f) {
      final ctx = FocusManager.instance.primaryFocus!.context! as Element;
      return find
          .descendant(
            of: f,
            matching: find.byElementPredicate((e) => identical(e, ctx)),
          )
          .evaluate()
          .isNotEmpty;
    }

    // The tabs of the sections; a focused one opens its section.
    List<FocusNode> tabs() => [
      for (final w in t.widgetList<KFocusable>(
        find.descendant(
          of: find.byKey(const ValueKey('nav-top-glass')),
          matching: find.byType(KFocusable),
        ),
      ))
        ?w.focusNode,
    ];
    final missed = <String>[];
    expect(tabs().length, greaterThan(3));
    for (var i = 0; i < tabs().length; i++) {
      final tab = tabs()[i]..requestFocus();
      await settle(t, 6);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(t, 4);
      expect(tab.hasFocus, isFalse, reason: _shell(t).section.name);
      if (inside(mini)) missed.add(_shell(t).section.name);
    }
    expect(missed, isEmpty);

    // The bar is still within reach: down to the end of the page.
    _shell(t).select(Section.home);
    await settle(t, 6);
    FocusNode? last;
    for (var i = 0; i < 40 && !inside(mini); i++) {
      last = FocusManager.instance.primaryFocus;
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(t, 2);
    }
    expect(inside(mini), isTrue, reason: 'the end of the page');
    // Up returns to the card it was left from.
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await settle(t, 2);
    expect(FocusManager.instance.primaryFocus, same(last));

    // And from the end of the menu, without going through the page.
    tabs().first.requestFocus();
    await settle(t, 2);
    for (var i = 0; i < 15 && !inside(mini); i++) {
      last = FocusManager.instance.primaryFocus;
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await settle(t, 2);
    }
    expect(inside(mini), isTrue, reason: 'the end of the menu');
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await settle(t, 2);
    expect(FocusManager.instance.primaryFocus, same(last));
    await cast.stop();
    await t.pumpWidget(const SizedBox());
    cast.dispose();
    await settle(t, 2);
  });

  /// What a page sees on [screen]: the canvas, the pixels a point takes and
  /// the size of a text of 100.
  Future<(Size, double, double)> canvas(
    WidgetTester t,
    Size screen, {
    double interfaceSize = 1,
    double text = 1,
    double dpr = 1,
  }) async {
    setSurface(t, screen, dpr: dpr);
    late (Size, double, double) seen;
    await t.pumpWidget(
      MediaQuery(
        data: MediaQueryData(
          size: screen,
          devicePixelRatio: dpr,
          textScaler: TextScaler.linear(text),
        ),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: TvModeScale(
            enabled: true,
            interfaceSize: interfaceSize,
            child: Builder(
              builder: (context) {
                final media = MediaQuery.of(context);
                seen = (
                  media.size,
                  media.devicePixelRatio,
                  media.textScaler.scale(100),
                );
                return const SizedBox();
              },
            ),
          ),
        ),
      ),
    );
    return seen;
  }

  testWidgets('BUG-257: the canvas is the one the TV sizes are drawn for', (
    t,
  ) async {
    const tv = Size(960, 540);
    expect(await canvas(t, const Size(1920, 1080)), (tv, 2.0, 100.0));
    // 4K, by itself and with the system's own 200 %.
    expect(await canvas(t, const Size(3840, 2160)), (tv, 4.0, 100.0));
    expect(await canvas(t, const Size(1920, 1080), dpr: 2), (tv, 4.0, 100.0));
    // The body text of the TV density on a 1080p television.
    expect(KDensity.tv.type.body * 2, 29);
    // The smaller side decides: never narrower than 960.
    expect((await canvas(t, const Size(1440, 900))).$1, const Size(960, 600));
    expect((await canvas(t, const Size(1024, 768))).$1, const Size(960, 720));
    // An ultrawide one gets a longer page, not larger letters.
    final (wide, scale, _) = await canvas(t, const Size(3440, 1440));
    expect(wide.height, closeTo(540, .01));
    expect(wide.width, closeTo(1290, .01));
    expect(scale, closeTo(1440 / 540, .001));
  });

  testWidgets('BUG-257: the interface and the text together to 150 %', (
    t,
  ) async {
    const screen = Size(1920, 1080);
    final (size, scale, _) = await canvas(t, screen, interfaceSize: 1.3);
    expect(size.width, closeTo(960 / 1.3, .01));
    expect(scale, closeTo(2.6, .001));
    // At 4K too: the scale is not cut.
    expect(
      (await canvas(t, const Size(3840, 2160), interfaceSize: 1.3)).$2,
      closeTo(5.2, .001),
    );
    Future<double> text(double interfaceSize, double text) async =>
        (await canvas(t, screen, interfaceSize: interfaceSize, text: text)).$3;
    expect(await text(1, 1.3), closeTo(130, .01));
    expect(await text(1, 2), closeTo(150, .01));
    expect(await text(1.3, 1), closeTo(100, .01));
    expect(await text(1.3, 2) * 1.3, closeTo(150, .01));
  });

  /// The focused element on the screen, and the lower edge of the bar.
  (Rect, double) focusAndBar(WidgetTester t) => (
    FocusManager.instance.primaryFocus!.rect,
    t.getRect(find.byKey(const ValueKey('nav-top-glass'))).bottom,
  );

  testWidgets('DSN-053: the focused card stands whole on the enlarged canvas', (
    t,
  ) async {
    // Twice the points of a TV: what is on the screen is not what the lists
    // count in.
    const screen = Size(1920, 1080);
    final s = await open(t, size: screen);
    s.tvMode.set(true);
    await settle(t);
    for (var i = 0; i < 6; i++) {
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      await settle(t);
      final (card, bar) = focusAndBar(t);
      expect(
        card.top,
        greaterThan(bar),
        reason: 'Down ${i + 1}: under the bar',
      );
      expect(card.bottom, lessThan(screen.height), reason: 'Down ${i + 1}');
    }
    _shell(t).select(Section.settings);
    await settle(t);
    for (var i = 0; i < 4; i++) {
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      await settle(t);
      final (row, bar) = focusAndBar(t);
      expect(row.top, greaterThan(bar), reason: 'Settings, Down ${i + 1}');
      expect(row.bottom, lessThan(screen.height));
    }
  });

  testWidgets(
    'DSN-053: a film grows out of its poster on the enlarged canvas',
    (t) async {
      final s = await open(t, size: const Size(1920, 1080));
      s.tvMode.set(true);
      await settle(t);
      _shell(t).select(Section.movies);
      await settle(t);
      await pressKey(t, LogicalKeyboardKey.arrowDown, times: 2);
      await settle(t);
      final poster = FocusManager.instance.primaryFocus!.rect;
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pump();
      await t.pump(const Duration(milliseconds: 1));
      final page = t.getRect(
        find
            .ancestor(
              of: find.byType(MovieDetailScreen),
              matching: find.byType(ClipRRect),
            )
            .last,
      );
      expect(page.center.dx, closeTo(poster.center.dx, 40));
      expect(page.width, closeTo(poster.width, 80));
      await settle(t);
    },
  );

  testWidgets('DSN-053: what has the focus is clear of the bar under a strip', (
    t,
  ) async {
    // The strip of the demo stands above the pages and their bar.
    const strip = 60.0, bar = 80.0;
    setSurface(t, const Size(800, 600));
    final nodes = [for (var i = 0; i < 30; i++) FocusNode()];
    addTearDown(() {
      for (final n in nodes) {
        n.dispose();
      }
    });
    await t.pumpWidget(
      MaterialApp(
        builder: (context, child) => Column(
          children: [
            const SizedBox(height: strip),
            Expanded(
              child: MediaQuery(
                data: const MediaQueryData(padding: EdgeInsets.only(top: bar)),
                child: child!,
              ),
            ),
          ],
        ),
        home: Material(
          child: ListView(
            padding: EdgeInsets.zero,
            children: [
              for (final n in nodes)
                Focus(focusNode: n, child: const SizedBox(height: 40)),
            ],
          ),
        ),
      ),
    );
    final list = t.state<ScrollableState>(find.byType(Scrollable));
    list.position.jumpTo(400);
    await t.pump();
    // Its upper edge is 40 points into the list: under the bar.
    nodes[11].requestFocus();
    await t.pump();
    clearOfBar(nodes[11]);
    await t.pump();
    await t.pump();
    expect(nodes[11].rect.top, strip + bar + 8);
  });

  testWidgets('BUG-257: the size is picked in the settings and kept', (
    t,
  ) async {
    final s = await open(t, size: const Size(1920, 1080));
    s.tvMode.set(true);
    await settle(t);
    for (final size in TvModeScale.sizes) {
      unawaited(s.tvMode.setInterfaceSize(size));
      for (final section in [
        Section.home,
        Section.movies,
        Section.shows,
        Section.search,
        Section.settings,
      ]) {
        _shell(t).select(section);
        await settle(t);
        expect(t.takeException(), isNull, reason: '$size $section');
        await capture(t, 'bug-257-${(size * 100).round()}-${section.name}');
      }
      final width = MediaQuery.sizeOf(t.element(_tvMenu)).width;
      expect(width, closeTo(960 / size, .01));
    }
    final again = TvMode(preferences: s.preferences, supported: true);
    await again.load();
    expect(again.interfaceSize, 1.3);
    await again.setInterfaceSize(1);
    expect(await s.preferences.read(Preferences.tvModeSize), isNull);
    again.dispose();
  });

  testWidgets('BUG-257: the row of the size', (t) async {
    final s = await demoServices();
    s.locale.value = const Locale('ru');
    setSurface(t, const Size(1440, 900));
    await t.pumpWidget(
      Services(
        services: s,
        child: const MaterialApp(
          locale: Locale('ru'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: kLocalizationsDelegates,
          home: Scaffold(
            body: SingleChildScrollView(child: TvModeSettingsSection()),
          ),
        ),
      ),
    );
    await settle(t, 2);
    expect(find.text('Размер интерфейса'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('settings-tv-mode-size')));
    await settle(t, 4);
    await t.tap(find.byKey(const ValueKey('settings-tv-mode-size-1')));
    await settle(t, 4);
    expect(s.tvMode.interfaceSize, 1.15);
    expect(find.text('115\u00a0%'), findsOneWidget);
  });

  test('starts by the setting or by --tv; never where it is not for', () async {
    final prefs = MemoryPreferences();
    final changes = <bool>[];
    TvMode mode({bool supported = true}) => TvMode(
      preferences: prefs,
      supported: supported,
      fullscreen: (on) async => changes.add(on),
    );
    final plain = mode();
    await plain.load();
    expect(plain.on, isFalse);
    final asked = mode();
    await asked.load(arguments: ['--tv']);
    expect(asked.on, isTrue);
    expect(changes, [true]);
    await plain.setOnStart(true);
    final again = mode();
    await again.load();
    expect(again.on, isTrue);
    final phone = mode(supported: false);
    await phone.load(arguments: ['--tv']);
    phone.toggle();
    expect(phone.on, isFalse);
  });
}
