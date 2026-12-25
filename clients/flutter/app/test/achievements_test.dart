// SPDX-License-Identifier: MPL-2.0
//
// SUB-023: achievements in the app — the window over a playing video, the
// page, the strip of a title, and what is left of them without Kinolune+.
// With KINOLUNE_SCREENSHOTS_DIR set the frames go there.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/achievements/achievement_window.dart';
import 'package:kinolune/achievements/achievements_controller.dart';
import 'package:kinolune/achievements/achievements_ui.dart';
import 'package:kinolune/achievements/foreign_player.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/plus/plus_entitlements.dart';
import 'package:kinolune/plus/plus_store.dart';
import 'package:kinolune/screens/experimental_settings.dart';
import 'package:kinolune/screens/home_screen.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/screens/playback.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/widgets/kinolune_plus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart' show PlayerEngine, PlayerScreen;
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

final ru = lookupAppLocalizations(const Locale('ru'));
final window = find.byKey(const ValueKey('achievement-window'));

Achievement ach(
  String id,
  String title, {
  String icon = 'film',
  AchievementLevel level = AchievementLevel.common,
  int have = 0,
  int need = 1,
  bool hidden = false,
  String? ladder,
  DateTime? at,
}) => Achievement(
  id: id,
  title: title,
  text: 'Текст «$title»',
  icon: icon,
  level: level,
  have: at == null ? have : need,
  need: need,
  hidden: hidden,
  ladder: ladder,
  unlockedAt: at,
);

final done = DateTime(2026, 12, 10);

List<Achievement> sample() => [
  ach('a', 'Гаснет свет', at: done, ladder: 'films'),
  ach('b', 'Киноман', have: 7, need: 10, ladder: 'films'),
  ach('c', 'Синефил', have: 7, need: 50, ladder: 'films'),
  ach(
    'd',
    'Ночной сеанс',
    icon: 'moon',
    level: AchievementLevel.rare,
    at: done.add(const Duration(days: 2)),
  ),
  ach('e', 'Тайна', icon: 'ghost', level: AchievementLevel.epic, hidden: true),
  ach(
    'f',
    'Сезон за выходные',
    icon: 'sofa',
    level: AchievementLevel.legendary,
    have: 2,
    need: 8,
  ),
  ach('g', 'Вокруг света', icon: 'globe', level: AchievementLevel.uncommon),
];

void plus(bool on) {
  debugKinolunePlusLaunched = true;
  plusEntitlements.value = on
      ? PlusGrant(
          source: PlusGrantSource.store,
          features: kPlusFeatures.toSet(),
        )
      : PlusGrant.none;
}

/// A library whose checks end when the test says so.
class SlowChecks implements Library, LibraryAchievements {
  final checks = <Completer<List<Achievement>>>[];

  @override
  Stream<void> get achievementsDue => const Stream.empty();

  @override
  Future<List<Achievement>> checkAchievements(String language) {
    checks.add(Completer());
    return checks.last.future;
  }

  @override
  void updateTimeZone(Duration offset) {}

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  setUpAll(loadAppFonts);
  tearDown(() {
    debugKinolunePlusLaunched = null;
    plusEntitlements.value = PlusGrant.none;
  });

  Future<(AppServices, FakeLibrary)> open(
    WidgetTester t, {
    FormFactor ff = FormFactor.desktop,
    Size size = const Size(1280, 800),
    bool kid = false,
    bool on = true,
    PlayerEngine? engine,
    void Function(FakeLibrary l)? fill,
  }) async {
    setSurface(t, size);
    final prefs = MemoryPreferences()
      ..values[Preferences.profilesPickerOnStart] = 'false';
    if (on) prefs.values[Preferences.experimentalAchievements] = 'true';
    final s = await demoServices(
      preferences: prefs,
      engineFactory: engine == null ? null : ({bool video = true}) => engine,
      profiles: FakeProfiles.demo(kidActive: kid),
    );
    s.locale.value = const Locale('ru');
    final l = s.library as FakeLibrary..achievementList = sample();
    fill?.call(l);
    await t.pumpWidget(testApp(s, formFactor: ff));
    await settle(t);
    return (s, l);
  }

  Future<void> push(WidgetTester t, Widget page) async {
    final nav = t.state<NavigatorState>(find.byType(Navigator).first);
    nav.push(MaterialPageRoute<void>(builder: (_) => page));
    await settle(t);
  }

  Future<void> end(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 30));
  }

  testWidgets('unlocked ones show one after another, take no touches and '
      'leave by themselves', (t) async {
    plus(true);
    final (_, l) = await open(t);
    expect(window, findsNothing);
    l.freshAchievements = [sample()[3], sample()[0]];
    l.achievementsDueEvents.add(null);
    // The check on start was a moment ago: the next one waits its turn.
    await t.pump(const Duration(seconds: 16));
    await settle(t);
    expect(window, findsOneWidget);
    expect(find.text('Ночной сеанс'), findsOneWidget);
    expect(find.text('Гаснет свет'), findsNothing);
    expect(
      find.ancestor(of: window, matching: find.byType(IgnorePointer)),
      findsWidgets,
    );
    await capture(t, 'sub-023-window-desktop');
    await t.pump(AchievementWindowHost.stay);
    await settle(t);
    expect(find.text('Ночной сеанс'), findsNothing);
    expect(find.text('Гаснет свет'), findsOneWidget);
    await t.pump(AchievementWindowHost.stay);
    await settle(t);
    expect(window, findsNothing);
    await end(t);
  });

  testWidgets('over a playing film: no pause, the player keeps its keys', (
    t,
  ) async {
    plus(true);
    final engine = FakePlayerEngine();
    final (s, l) = await open(t, engine: engine);
    final movie = (await s.library.movies().first).first;
    playVideo(t.element(find.byType(HomeScreen)), movie);
    await settle(t);
    expect(find.byType(PlayerScreen), findsOneWidget);
    engine.calls.clear();
    final focus = FocusManager.instance.primaryFocus;
    l.freshAchievements = [sample()[3]];
    l.achievementsDueEvents.add(null);
    await t.pump(const Duration(seconds: 16));
    await settle(t);
    expect(window, findsOneWidget);
    expect(engine.calls, isNot(contains('pause')));
    expect(FocusManager.instance.primaryFocus, same(focus));
    await capture(t, 'sub-023-window-player');
    await end(t);
  });

  testWidgets('waits while a foreign player is on the screen', (t) async {
    plus(true);
    final (_, l) = await open(
      t,
      fill: (l) => l.freshAchievements = [sample()[3]],
    );
    // The one found on start has been shown; now under a foreign player.
    await t.pump(AchievementWindowHost.stay);
    await settle(t);
    await push(t, const ForeignPlayerScope(child: Scaffold()));
    l.freshAchievements = [sample()[0]];
    l.achievementsDueEvents.add(null);
    await t.pump(const Duration(seconds: 16));
    await settle(t);
    expect(window, findsNothing);
    t.state<NavigatorState>(find.byType(Navigator).first).pop();
    await settle(t);
    expect(window, findsOneWidget);
    await end(t);
  });

  testWidgets('the window can be turned off', (t) async {
    plus(true);
    final (s, l) = await open(t);
    await s.achievements.setWindowEnabled(false);
    l.freshAchievements = [sample()[3]];
    l.achievementsDueEvents.add(null);
    await t.pump(const Duration(seconds: 16));
    await settle(t);
    expect(l.achievementChecks, 2);
    expect(window, findsNothing);
    await end(t);
  });

  testWidgets('a report every second does not check every second', (t) async {
    plus(true);
    final (_, l) = await open(t);
    for (var i = 0; i < 30; i++) {
      l.achievementsDueEvents.add(null);
      await t.pump(const Duration(seconds: 1));
    }
    expect(l.achievementChecks, lessThanOrEqualTo(3));
    await end(t);
  });

  for (final (name, ff, size) in [
    ('desktop', FormFactor.desktop, const Size(1280, 800)),
    ('phone', FormFactor.phone, const Size(390, 844)),
    ('tv', FormFactor.tv, const Size(1280, 720)),
  ]) {
    testWidgets('the page, $name', (t) async {
      plus(true);
      await open(t, ff: ff, size: size);
      await push(t, const AchievementsScreen());
      expect(find.text(ru.achievementsSummary(2, 7, 28)), findsOneWidget);
      // Unlocked first, the newest on top.
      // Two in a line on a computer (DSN-054): before it in reading order.
      final newest = t.getTopLeft(find.text('Ночной сеанс'));
      final older = t.getTopLeft(find.text('Гаснет свет'));
      expect(
        newest.dy < older.dy || (newest.dy == older.dy && newest.dx < older.dx),
        isTrue,
      );
      await capture(t, 'sub-023-page-$name');
      // Then the closest to the end; a secret keeps its name.
      await t.scrollUntilVisible(
        find.byKey(const ValueKey('achievements-hidden')),
        200,
        scrollable: find
            .descendant(
              of: find.byType(AchievementsScreen),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(find.text(ru.achievementsHidden(1)), findsOneWidget);
      expect(find.text('Тайна'), findsNothing);
      expect(t.takeException(), isNull);
      await end(t);
    });

    testWidgets('without Kinolune+ only shapes, $name', (t) async {
      plus(false);
      final (_, l) = await open(
        t,
        ff: ff,
        size: size,
        fill: (l) => l.freshAchievements = [sample()[3]],
      );
      expect(window, findsNothing);
      await push(t, const AchievementsScreen());
      expect(find.text(ru.achievementsInviteTitle), findsOneWidget);
      expect(
        find.byKey(const ValueKey('achievement-silhouettes')),
        findsOneWidget,
      );
      for (final a in l.achievementList) {
        expect(find.textContaining(a.title), findsNothing);
        expect(find.bySemanticsLabel(RegExp(a.title)), findsNothing);
      }
      expect(t.takeException(), isNull);
      await capture(t, 'sub-023-shapes-$name');
      await end(t);
    });
  }

  testWidgets('a title has a strip only once it has achievements', (t) async {
    plus(true);
    final (s, l) = await open(t);
    final movie = (await s.library.movies().first).first;
    await push(t, MovieDetailScreen(item: movie));
    final strip = find.byKey(const ValueKey('item-achievements'));
    expect(strip, findsNothing);
    l.achievementsByItem[movie.id] = [sample()[3], sample()[5]];
    l.achievementsDueEvents.add(null);
    await t.pump(const Duration(seconds: 16));
    await settle(t);
    await t.scrollUntilVisible(
      strip,
      200,
      scrollable: find
          .descendant(
            of: find.byType(MovieDetailScreen),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.text(ru.achievementsSummary(1, 2, 50)), findsOneWidget);
    await settle(t);
    await capture(t, 'sub-023-strip-desktop');
    await t.tap(strip);
    await settle(t);
    expect(find.byType(AchievementsScreen), findsOneWidget);
    expect(find.text('Сезон за выходные'), findsOneWidget);
    await end(t);
  });

  testWidgets('an experiment: off at first, without a check, a row or a '
      'window; turned on it starts quietly, turned off it is gone', (t) async {
    plus(true);
    final (s, l) = await open(
      t,
      on: false,
      fill: (l) => l.freshAchievements = [sample()[3]],
    );
    l.achievementsDueEvents.add(null);
    await t.pump(const Duration(seconds: 20));
    expect(l.achievementChecks, 0);
    expect(window, findsNothing);
    await push(
      t,
      const Scaffold(
        body: Column(
          children: [AchievementsSettingsTile(), ExperimentalSettingsSection()],
        ),
      ),
    );
    final tile = find.byKey(const ValueKey('settings-achievements'));
    final toggle = find.byKey(
      const ValueKey('settings-experimental-achievements'),
    );
    expect(tile, findsNothing);
    await t.tap(toggle);
    await settle(t);
    expect(tile, findsOneWidget);
    expect(l.achievementChecks, 1);
    expect(window, findsNothing, reason: 'old news');
    await capture(t, 'sub-023-experimental');
    await t.tap(toggle);
    await settle(t);
    expect(tile, findsNothing);
    l.achievementsDueEvents.add(null);
    await t.pump(const Duration(seconds: 20));
    expect(l.achievementChecks, 1);
    expect(
      await s.preferences.read(Preferences.experimentalAchievements),
      isNull,
    );
    await end(t);
  });

  testWidgets('nothing at all before Kinolune+ is on sale, nor for a kid '
      'without it', (t) async {
    debugKinolunePlusLaunched = false;
    await open(t);
    await push(t, const Scaffold(body: AchievementsSettingsTile()));
    final tile = find.byKey(const ValueKey('settings-achievements'));
    expect(tile, findsNothing);
    await end(t);
    plus(false);
    await open(t, kid: true);
    await push(t, const Scaffold(body: AchievementsSettingsTile()));
    expect(tile, findsNothing);
    await end(t);
  });

  group('BUG-395: the profile changes while a check runs', () {
    Future<(AchievementsController, SlowChecks)> start({
      required bool on,
    }) async {
      plus(true);
      final prefs = MemoryPreferences();
      if (on) prefs.values[Preferences.experimentalAchievements] = 'true';
      final slow = SlowChecks();
      final c = AchievementsController(
        library: slow,
        preferences: prefs,
        language: () => 'ru',
        kid: () => false,
      );
      await c.start();
      return (c, slow);
    }

    testWidgets('the new profile does not see what the previous one earned, '
        'and gets its own', (t) async {
      final (c, slow) = await start(on: true);
      expect(slow.checks, hasLength(1));
      c.profileChanged();
      slow.checks[0].complete([sample()[3]]);
      await t.pump();
      expect(c.current, isNull);
      await t.pump(c.gap);
      expect(slow.checks, hasLength(2));
      slow.checks[1].complete([sample()[0]]);
      await t.pump();
      expect(c.current?.id, 'a');
      c.dispose();
    });

    testWidgets('just turned on, the new profile starts quietly too', (
      t,
    ) async {
      final (c, slow) = await start(on: false);
      await c.setEnabled(true);
      c.profileChanged();
      slow.checks[0].complete([sample()[3]]);
      await t.pump();
      await t.pump(c.gap);
      slow.checks[1].complete([sample()[0]]);
      await t.pump();
      expect(c.current, isNull, reason: 'old news');
      c.dispose();
    });
  });
}
