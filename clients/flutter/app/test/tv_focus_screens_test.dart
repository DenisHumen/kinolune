// SPDX-License-Identifier: MPL-2.0
//
// TV-002: no focus traps on the TV screens the shell walk does not reach —
// the first-run setup, the settings sub-pages and the source forms. On
// each screen every control in view is reached with the arrows alone
// (remote, keyboard, gamepad cross) from where the screen puts focus, no
// arrow loses focus or moves it off the screen or under the screen, a
// text field is left with Up and Down, and Back (Esc, gamepad B) leaves
// the screen. The same for the dialogs the settings pages open (Trakt
// sign-in, language picker, PIN, speed test, a source's own form).

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/diagnostics/health_screen.dart' show openHealthScreen;
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/profiles/pin_pad.dart' show showNewPinDialog;
import 'package:kinolune/profiles/profiles_screen.dart';
import 'package:kinolune/screens/about_screen.dart';
import 'package:kinolune/screens/add_source_dialog.dart';
import 'package:kinolune/screens/devices_screen.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/screens/onboarding_screen.dart';
import 'package:kinolune/screens/settings_screen.dart';
import 'package:kinolune/screens/show_detail_screen.dart';
import 'package:kinolune/screens/sources_screen.dart';
import 'package:kinolune/screens/subtitle_settings_screen.dart';
import 'package:kinolune/screens/track_settings_screen.dart'
    show TrackSettingsScreen, pickLanguages;
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/image_cache_control.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/kinolune_link.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/trakt/trakt_settings.dart' show showTraktSignIn;
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';

import 'support/fake_cloud.dart';
import 'support/fake_jellyfin.dart';
import 'support/fake_nextcloud.dart';
import 'support/fake_plex.dart';
import 'support/fake_subsonic.dart';
import 'support/fake_trakt.dart';
import 'support/test_app.dart';

const _size = Size(960, 540);
final _screen = Offset.zero & _size;

const _arrows = [
  LogicalKeyboardKey.arrowUp,
  LogicalKeyboardKey.arrowDown,
  LogicalKeyboardKey.arrowLeft,
  LogicalKeyboardKey.arrowRight,
];

/// The route [node] is in.
ModalRoute<Object?>? _route(FocusNode node) {
  final ctx = node.context;
  if (ctx == null || !ctx.mounted) return null;
  return ModalRoute.of(ctx);
}

/// What the user can focus on the top route: focusable, in the traversal
/// and at least partly on the screen.
List<FocusNode> _controls(ModalRoute<Object?> route) => [
  for (final n in FocusManager.instance.rootScope.traversalDescendants)
    if (n.context != null &&
        n is! FocusScopeNode &&
        n.canRequestFocus &&
        !n.skipTraversal &&
        n.context!.mounted &&
        _route(n) == route &&
        n.rect.width > 0 &&
        n.rect.height > 0 &&
        _screen.overlaps(n.rect))
      n,
];

String _name(FocusNode n) {
  final ctx = n.context;
  String? text;
  if (ctx != null && ctx.mounted) {
    void visit(Element e) {
      if (text != null) return;
      final w = e.widget;
      if (w is Text && (w.data?.isNotEmpty ?? false)) {
        text = w.data;
        return;
      }
      if (w is EditableText) {
        text = 'field «${w.controller.text}»';
        return;
      }
      e.visitChildren(visit);
    }

    (ctx as Element).visitChildren(visit);
  }
  final kind = ctx == null || !ctx.mounted
      ? n.runtimeType
      : (ctx as Element).widget.runtimeType;
  return '${text ?? n.debugLabel ?? ''} [$kind] @${n.rect}';
}

bool _isField(FocusNode n) {
  final ctx = n.context;
  return ctx != null &&
      ctx.mounted &&
      (ctx.widget is EditableText ||
          ctx.findAncestorWidgetOfExactType<EditableText>() != null);
}

/// Walks the screen on top from its current focus: every arrow from every
/// control reached. Fails on a lost focus, a control off screen, a text
/// field that keeps Up and Down, or a control in view never reached.
Future<void> _expectNoTraps(
  WidgetTester t,
  String screen, {
  String? menu,
  bool upOpensTrailer = false,
}) async {
  await settle(t, 4);
  var start = FocusManager.instance.primaryFocus;
  final route = start == null ? null : _route(start);
  // A screen that leaves focus outside itself: Down brings it in.
  if (start == null || route == null || !route.isCurrent) {
    await pressKey(t, LogicalKeyboardKey.arrowDown);
    start = FocusManager.instance.primaryFocus;
  }
  expect(start, isNotNull, reason: '$screen: nothing focused');
  final top = _route(start!);
  expect(top?.isCurrent, isTrue, reason: '$screen: focus not on the screen');
  final seen = <FocusNode>{start};
  final all = <FocusNode>{..._controls(top!)};
  final queue = [start];
  // How each was come to: a card of a row that is built as it scrolls goes
  // while the walk is elsewhere, and is come to again by the same press.
  final way = <FocusNode, (FocusNode, LogicalKeyboardKey)>{};
  final problems = <String>[];
  while (queue.isNotEmpty) {
    var from = queue.removeAt(0);
    if (!(from.context?.mounted ?? false)) {
      final came = way[from];
      if (came == null || !(came.$1.context?.mounted ?? false)) continue;
      came.$1.requestFocus();
      await settle(t, 3);
      await pressKey(t, came.$2);
      final again = FocusManager.instance.primaryFocus;
      if (again == null || !top.isCurrent || _route(again) != top) continue;
      seen.add(again);
      from = again;
    }
    for (final key in _arrows) {
      if (!(from.context?.mounted ?? false)) break;
      from.requestFocus();
      await settle(t, 1);
      // As the D-pad got there: the element scrolled into view.
      if (from.context?.mounted ?? false) {
        await Scrollable.ensureVisible(from.context!);
      }
      await settle(t, 2);
      if (!top.isCurrent) break;
      await pressKey(t, key);
      if (!top.isCurrent &&
          upOpensTrailer &&
          key == LogicalKeyboardKey.arrowUp) {
        // UI-036: ↑ from the top row opens the trailer, Back closes it.
        await pressKey(t, LogicalKeyboardKey.escape);
        await settle(t, 8);
        if (top.isCurrent) continue;
      }
      if (!top.isCurrent) {
        // An arrow that closed the screen: a trap of another kind.
        problems.add('${key.debugName} from ${_name(from)} left the screen');
        fail('$screen: ${problems.join('\n')}');
      }
      final to = FocusManager.instance.primaryFocus;
      if (to == null || !(to.context?.mounted ?? false)) {
        problems.add('${key.debugName} from ${_name(from)}: focus lost');
        continue;
      }
      // Up from the top of a page goes to its section in the menu.
      if (to.debugLabel?.startsWith('menu-') ?? false) {
        if (to.debugLabel != menu) {
          problems.add(
            '${key.debugName} from ${_name(from)}: to ${to.debugLabel}',
          );
          fail('$screen:\n${problems.join('\n')}');
        }
        continue;
      }
      if (_route(to) != top) {
        problems.add(
          '${key.debugName} from ${_name(from)}: focus left the screen to '
          '${_name(to)}',
        );
        continue;
      }
      if (!_screen.inflate(1).overlaps(to.rect)) {
        problems.add(
          '${key.debugName} from ${_name(from)}: ${_name(to)} off screen',
        );
      }
      final up = key == LogicalKeyboardKey.arrowUp;
      if (_isField(from) &&
          (up || key == LogicalKeyboardKey.arrowDown) &&
          identical(to, from)) {
        // Kept in the field: fine only at the edge of the screen.
        final others = _controls(top).where(
          (n) => up
              ? n.rect.bottom <= from.rect.top
              : n.rect.top >= from.rect.bottom,
        );
        if (others.isNotEmpty) {
          problems.add('${key.debugName} kept in ${_name(from)}');
        }
      }
      all.addAll(_controls(top));
      if (seen.add(to)) {
        queue.add(to);
        way[to] = (from, key);
      }
    }
  }
  final missed = all.where(
    (n) => !seen.contains(n) && (n.context?.mounted ?? false),
  );
  for (final n in missed) {
    problems.add('never reached: ${_name(n)}');
  }
  expect(problems, isEmpty, reason: '$screen:\n${problems.join('\n')}');
}

/// Presses Back (Esc or gamepad B) until [route] is gone; false when it
/// stays (a trap).
Future<bool> _backLeaves(
  WidgetTester t,
  ModalRoute<Object?> route, {
  required bool gamepad,
}) async {
  for (var i = 0; i < 6 && route.isActive; i++) {
    await pressKey(
      t,
      gamepad ? LogicalKeyboardKey.gameButtonB : LogicalKeyboardKey.escape,
    );
  }
  return !route.isActive;
}

ModalRoute<Object?> _topRoute() => _route(FocusManager.instance.primaryFocus!)!;

/// The own server's client: only the first step (the address) is walked.
class _KinoluneLink implements KinoluneLink {
  @override
  Future<KinoluneServerInfo> probe(String address) async =>
      KinoluneServerInfo(address: 'https://$address:8487', version: '0.2.0');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<AppServices> _services() async {
  final s = await demoServices(
    advancedSettings: true,
    jellyfin: FakeJellyfinLink(),
    plex: FakePlexLink(),
    nextcloud: FakeNextcloudLink(),
    cloud: FakeCloudLink(),
    subsonic: FakeSubsonicLink(),
    kinolune: _KinoluneLink(),
    // The sign-in dialog stays open: the code is never confirmed.
    trakt: FakeTrakt()..pollsUntilApproved = 1 << 30,
    discovery: demoDiscovery,
  );
  await s.setLocale(const Locale('en'));
  return s;
}

Future<void> _done(WidgetTester t, AppServices services) async {
  services.music.pause();
  services.traktSync?.dispose();
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

void main() {
  setUpAll(loadAppFonts);

  group('the first-run setup on TV', () {
    Future<AppServices> fresh() async {
      final lib = FakeLibrary(scanStepDelay: Duration.zero);
      final s = AppServices(
        library: lib,
        secureStore: MemorySecureStore(),
        preferences: MemoryPreferences(),
        playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
        sourceManager: FakeSourceManager(lib),
        discovery: demoDiscovery,
        sync: FakeDeviceSync.demo(),
        clock: () => demoNow,
        imageCache: demoImageCache(),
      );
      await s.init();
      await s.setLocale(const Locale('en'));
      return s;
    }

    testWidgets('every step is walked with the arrows, OK goes on', (t) async {
      setSurface(t, _size, dpr: 2);
      final services = await fresh();
      await t.pumpWidget(testApp(services, formFactor: FormFactor.tv));
      await settle(t, 10);
      expect(find.byType(OnboardingScreen), findsOneWidget);
      for (var step = 1; step <= 3; step++) {
        await _expectNoTraps(t, 'setup step $step');
        if (step == 3) break;
        // «Next» is reached with the arrows and taken with OK.
        final next = find.byKey(const ValueKey('onboarding-next'));
        // Its own node: the one above it is the page's, which gives the
        // focus back to whatever had it last.
        final node = Focus.of(
          t.element(find.descendant(of: next, matching: find.byType(Text))),
        );
        node.requestFocus();
        await settle(t, 2);
        await pressKey(t, LogicalKeyboardKey.select);
        await settle(t, 6);
      }
      await _done(t, services);
    });
  });

  // BUG-206: every control of a show and a movie page, «Все серии» too.
  group('detail pages', () {
    for (final ff in [FormFactor.tv, FormFactor.desktop]) {
      for (final kind in [ItemKind.show, ItemKind.movie]) {
        testWidgets('${ff.name}: the ${kind.name} page', (t) async {
          setSurface(t, _size, dpr: 2);
          final services = await _services();
          final show = kind == ItemKind.show;
          await t.pumpWidget(
            testApp(
              services,
              formFactor: ff,
              section: show ? Section.shows : Section.movies,
            ),
          );
          await settle(t, 10);
          final item =
              (await (show
                          ? services.library.shows()
                          : services.library.movies())
                      .first)
                  .first;
          Navigator.of(t.element(find.byType(AppShell))).push(
            MaterialPageRoute<void>(
              builder: (_) => show
                  ? ShowDetailScreen(show: item)
                  : MovieDetailScreen(item: item),
            ),
          );
          await settle(t, 12);
          await _expectNoTraps(
            t,
            '${ff.name} ${kind.name}',
            upOpensTrailer: !show && ff == FormFactor.tv,
          );
          await _done(t, services);
        });
      }
    }
  });

  group('settings sub-pages on TV', () {
    final pages = <(String, Widget Function())>[
      ('Sources', () => const SourcesScreen()),
      ('Subtitles', () => const SubtitleSettingsScreen()),
      ('Tracks', () => const TrackSettingsScreen()),
      ('Devices', () => const DevicesScreen()),
      ('Profiles', () => const ProfilesScreen()),
      ('About', () => const AboutScreen()),
    ];
    for (final (name, page) in pages) {
      for (final gamepad in [false, true]) {
        testWidgets('$name: ${gamepad ? 'gamepad' : 'remote'}', (t) async {
          setSurface(t, _size, dpr: 2);
          final services = await _services();
          await t.pumpWidget(
            testApp(
              services,
              formFactor: FormFactor.tv,
              section: Section.settings,
            ),
          );
          await settle(t, 10);
          final ctx = t.element(find.byType(SettingsScreen));
          Navigator.of(ctx)
              .push(MaterialPageRoute<void>(builder: (_) => page()));
          await settle(t, 10);
          await _expectNoTraps(t, name, menu: 'menu-settings');
          final route = _topRoute();
          expect(
            await _backLeaves(t, route, gamepad: gamepad),
            isTrue,
            reason: 'Back stays on $name',
          );
          await _done(t, services);
        });
      }
    }

    testWidgets('Health: remote', (t) async {
      setSurface(t, _size, dpr: 2);
      final services = await _services();
      await t.pumpWidget(
        testApp(services, formFactor: FormFactor.tv, section: Section.settings),
      );
      await settle(t, 10);
      openHealthScreen(t.element(find.byType(SettingsScreen)));
      await settle(t, 10);
      await _expectNoTraps(t, 'Health', menu: 'menu-settings');
      expect(await _backLeaves(t, _topRoute(), gamepad: true), isTrue);
      await _done(t, services);
    });
  });

  group('source forms on TV', () {
    final kinds = <SourceType?>[
      null,
      SourceType.webdav,
      SourceType.smb,
      SourceType.ftp,
      SourceType.sftp,
      SourceType.jellyfin,
      SourceType.plex,
      SourceType.nextcloud,
      SourceType.mega,
      SourceType.local,
      SourceType.emby,
      SourceType.subsonic,
      SourceType.dlna,
      SourceType.nfs,
      SourceType.playlist,
      SourceType.kinolune,
      SourceType.gdrive,
      SourceType.onedrive,
      SourceType.dropbox,
    ];
    for (final kind in kinds) {
      for (final gamepad in [false, true]) {
        testWidgets('${kind?.name ?? 'kind chooser'}: '
            '${gamepad ? 'gamepad' : 'remote'}', (t) async {
          setSurface(t, _size, dpr: 2);
          final services = await _services();
          await t.pumpWidget(
            testApp(
              services,
              formFactor: FormFactor.tv,
              section: Section.settings,
            ),
          );
          await settle(t, 10);
          showAddSourceDialog(
            t.element(find.byType(SettingsScreen)),
            type: kind,
          );
          await settle(t, 10);
          await _expectNoTraps(t, kind?.name ?? 'kind chooser');
          expect(
            await _backLeaves(t, _topRoute(), gamepad: gamepad),
            isTrue,
            reason: 'Back stays on the form',
          );
          await _done(t, services);
        });
      }
    }
  });

  group('dialogs of the settings pages on TV', () {
    const source = ManagedSource(
      id: 'tv-1',
      type: SourceType.webdav,
      name: 'NAS',
      address: 'https://nas.local/dav',
      username: 'kira',
      hasPassword: true,
    );
    // The page the dialog is opened from (null: Settings itself) and the
    // dialog.
    final dialogs = <(String, Widget Function()?, void Function(BuildContext))>[
      ('Trakt sign-in', null, (c) => showTraktSignIn(c)),
      (
        'languages',
        () => const TrackSettingsScreen(),
        (c) => pickLanguages(c, const ['en']),
      ),
      (
        'new PIN',
        () => const ProfilesScreen(),
        (c) => showNewPinDialog(c, title: 'PIN'),
      ),
      (
        'speed test',
        () => const SourcesScreen(),
        (c) => showDialog<void>(
          context: c,
          builder: (_) => const SpeedTestDialog(source: source),
        ),
      ),
      (
        'source form',
        () => const SourcesScreen(),
        (c) => showEditSourceDialog(c, source),
      ),
    ];
    for (final (name, page, open) in dialogs) {
      for (final gamepad in [false, true]) {
        testWidgets('$name: ${gamepad ? 'gamepad' : 'remote'}', (t) async {
          setSurface(t, _size, dpr: 2);
          final services = await _services();
          await t.pumpWidget(
            testApp(
              services,
              formFactor: FormFactor.tv,
              section: Section.settings,
            ),
          );
          await settle(t, 10);
          var ctx = t.element(find.byType(SettingsScreen)) as BuildContext;
          if (page != null) {
            final key = GlobalKey();
            Navigator.of(ctx).push(
              MaterialPageRoute<void>(
                builder: (_) => KeyedSubtree(key: key, child: page()),
              ),
            );
            await settle(t, 10);
            ctx = key.currentContext!;
          }
          final under = ModalRoute.of(ctx)!;
          open(ctx);
          await settle(t, 10);
          final dialog = _topRoute();
          expect(dialog, isNot(same(under)), reason: '$name did not open');
          await _expectNoTraps(t, name);
          expect(
            await _backLeaves(t, dialog, gamepad: gamepad),
            isTrue,
            reason: 'Back stays on $name',
          );
          // Back closed only the dialog.
          expect(under.isActive, isTrue, reason: 'Back closed the page too');
          await _done(t, services);
        });
      }
    }
  });
}
