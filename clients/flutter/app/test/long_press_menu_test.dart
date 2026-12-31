// SPDX-License-Identifier: MPL-2.0
//
// UI-063: the long-press menu of a card. On a phone, a tablet, a computer
// and a TV, in ru/en/uk: the gesture of the device opens the lifted
// preview over the blurred screen with the glass panel; the entries of a
// movie, a show, an episode and a restricted (kid) profile; picking one;
// closing with a tap beside it, a swipe down and «Back»; the haptic events
// (fake backend); a finger sliding across the entries; a destructive entry
// with its confirmation and «Отменить». Goldens of the menu on a phone and
// a computer; refresh deliberately:
//   flutter test --update-goldens test/long_press_menu_test.dart

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/fakes/fake_twitch.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/library_item_menu.dart';
import 'package:kinolune/screens/twitch/twitch_widgets.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/external_links.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/cards.dart' show KProgressBar;
import 'package:kinolune/widgets/focusable.dart';
import 'package:kinolune/widgets/long_press_menu.dart';
import 'package:kinolune/widgets/undo_snack.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';
import 'package:pa_haptics/pa_haptics.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

final _now = DateTime(2026, 11, 14, 12);

final _movie = LibraryItem(
  id: 'm-alpha',
  kind: ItemKind.movie,
  title: 'Alpha Station',
  year: 1995,
  filePath: '/media/Movies/Alpha Station.mkv',
  durationMs: 100 * 60000,
  addedAt: _now.subtract(const Duration(days: 9)),
);

final _other = LibraryItem(
  id: 'm-bravo',
  kind: ItemKind.movie,
  title: 'Bravo Run',
  year: 2005,
  filePath: '/media/Movies/Bravo Run.mkv',
  durationMs: 100 * 60000,
  addedAt: _now.subtract(const Duration(days: 20)),
);

final _show = LibraryItem(
  id: 's-cosmos',
  kind: ItemKind.show,
  title: 'Cosmos Bay',
  year: 2019,
  filePath: '/media/Shows/Cosmos Bay',
  addedAt: _now.subtract(const Duration(days: 30)),
);

LibraryItem _episode(int n) => LibraryItem(
  id: 'e-cosmos-$n',
  kind: ItemKind.episode,
  title: 'Episode $n',
  showId: _show.id,
  season: 1,
  episode: n,
  filePath: '/media/Shows/Cosmos Bay/S01E0$n.mkv',
  durationMs: 40 * 60000,
  addedAt: _now.subtract(const Duration(days: 30)),
);

final _progress = [
  Progress(
    itemId: 'm-alpha',
    positionMs: 25 * 60000,
    durationMs: 100 * 60000,
    updatedAt: _now,
  ),
  Progress(
    itemId: 'e-cosmos-1',
    positionMs: 40 * 60000,
    durationMs: 40 * 60000,
    updatedAt: _now.subtract(const Duration(days: 2)),
    watched: true,
  ),
  Progress(
    itemId: 'e-cosmos-2',
    positionMs: 10 * 60000,
    durationMs: 40 * 60000,
    updatedAt: _now.subtract(const Duration(hours: 3)),
  ),
];

Future<AppServices> _services({bool kid = false, Locale? locale}) async {
  final lib = FakeLibrary.items([
    _movie,
    _other,
    _show,
    _episode(1),
    _episode(2),
    _episode(3),
  ], progress: _progress);
  final s = AppServices(
    library: lib,
    secureStore: MemorySecureStore(),
    playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
    clock: () => _now,
    profileStore: kid
        ? FakeProfiles(
            profiles: const [
              LibraryProfile(id: 1, syncId: 'p-mia', name: 'Mia', isKid: true),
            ],
          )
        : null,
  );
  await s.init();
  if (locale != null) s.locale.value = locale;
  return s;
}

/// A phone's haptics service recording into a fake backend; restored
/// after the test.
FakeHapticsBackend _fakeHaptics() {
  final fake = FakeHapticsBackend();
  var now = DateTime(2026, 12, 1);
  final previous = Haptics.debugReplace(
    Haptics(
      backend: fake,
      reduceMotion: () => false,
      // A second between events: the throttle never drops one here.
      clock: () => now = now.add(const Duration(seconds: 1)),
    )..supported = true,
  );
  addTearDown(() => Haptics.debugReplace(previous));
  return fake;
}

/// The devices of UI-063: a phone, a tablet (the phone layout on a large
/// screen), a computer and a TV.
enum _Device {
  phone(FormFactor.phone, Size(390, 844), 2),
  tablet(FormFactor.phone, Size(1024, 1366), 2),
  desktop(FormFactor.desktop, Size(1280, 800), 1),
  tv(FormFactor.tv, Size(1920, 1080), 1);

  const _Device(this.ff, this.size, this.dpr);
  final FormFactor ff;
  final Size size;
  final double dpr;
}

Future<void> _pump(WidgetTester t, AppServices s, _Device d) async {
  setSurface(t, d.size, dpr: d.dpr);
  await t.pumpWidget(testApp(s, formFactor: d.ff, section: Section.movies));
  await settle(t, 8);
}

Finder _key(String k) => find.byKey(ValueKey(k));

Finder _poster(String id) =>
    find.descendant(of: _key(id), matching: find.byType(KFocusable)).first;

/// Opens the menu of [id] the way [d] does it: a long press on touch
/// screens, a right click on a computer, the menu key of a remote.
Future<void> _openBy(WidgetTester t, _Device d, String id) async {
  switch (d) {
    case _Device.phone || _Device.tablet:
      await t.longPress(_poster(id));
    case _Device.desktop:
      await t.tap(_poster(id), buttons: kSecondaryMouseButton);
    case _Device.tv:
      Focus.of(
        t.element(
          find
              .descendant(of: _poster(id), matching: find.byType(AnimatedScale))
              .first,
        ),
      ).requestFocus();
      await settle(t, 2);
      await t.sendKeyEvent(LogicalKeyboardKey.contextMenu);
  }
  await settle(t, 6);
}

/// Opens the menu of [item] directly (a show or an episode, which the
/// movie grid does not have).
Future<void> _openFor(WidgetTester t, LibraryItem item) async {
  final context = t.element(find.byType(AppShell));
  showLibraryItemMenu(context, item, position: const Offset(100, 100));
  await settle(t, 8);
}

/// The lifted card; on a TV the card itself stays lit (DSN-073).
bool _menuOpen() =>
    _key('long-press-menu-preview').evaluate().isNotEmpty ||
    _key('long-press-menu-lit').evaluate().isNotEmpty;

void main() {
  setUpAll(loadAppFonts);

  for (final locale in AppLocalizations.supportedLocales.where(
    (l) => ['ru', 'en', 'uk'].contains(l.languageCode) && l.countryCode == null,
  )) {
    final l = lookupAppLocalizations(locale);
    for (final d in _Device.values) {
      testWidgets('${d.name} ${locale.languageCode}: the gesture opens the '
          'preview over the blur, a pick and a tap beside it', (t) async {
        final haptics = _fakeHaptics();
        final s = await _services(locale: locale);
        await _pump(t, s, d);
        haptics.clear();

        await _openBy(t, d, 'm-alpha');
        expect(_menuOpen(), isTrue);
        // The lifted preview: title, year, the progress of the film. A TV
        // lights the card itself.
        final lifted = d == _Device.tv ? findsNothing : findsOneWidget;
        expect(
          find.descendant(
            of: _key('long-press-menu-preview'),
            matching: find.text('Alpha Station'),
          ),
          lifted,
        );
        expect(
          find.descendant(
            of: _key('long-press-menu-preview'),
            matching: find.byType(KProgressBar),
          ),
          lifted,
        );
        // The screen behind is blurred, the entries sit on glass.
        expect(find.byType(BackdropFilter), findsWidgets);
        expect(find.byType(PaGlass), findsWidgets);
        for (final a in [
          'play',
          'favorite',
          'details',
          'markWatched',
          'playlist',
          'more',
        ]) {
          expect(_key('item-menu-$a'), findsOneWidget, reason: a);
        }
        expect(
          find.descendant(
            of: _key('item-menu-details'),
            matching: find.text(l.libraryMenuDetails),
          ),
          findsOneWidget,
        );
        // DSN-054: the rare ones a level below.
        await openMenuMore(t);
        expect(find.text(l.commonFixMatch), findsOneWidget);
        expect(_key('item-menu-copyLink'), findsOneWidget);
        // No removal while the library cannot delete.
        expect(_key('item-menu-deleteDownload'), findsNothing);
        expect(
          haptics.played.map((e) => e.$1),
          contains(HapticEvent.longPress),
        );

        // A tap beside the menu closes it.
        await t.tapAt(const Offset(4, 4));
        await settle(t, 6);
        expect(_menuOpen(), isFalse);

        // A pick: marked watched, a tap felt.
        await _openBy(t, d, 'm-alpha');
        haptics.clear();
        await t.tap(_key('item-menu-markWatched'));
        await settle(t, 6);
        expect(_menuOpen(), isFalse);
        expect(haptics.played.map((e) => e.$1), contains(HapticEvent.tap));
        expect((await s.library.progress('m-alpha'))?.watched, isTrue);
        await t.pumpWidget(const SizedBox());
        await settle(t, 2);
      });
    }
  }

  testWidgets('«Back» and a swipe down close it', (t) async {
    final s = await _services();
    await _pump(t, s, _Device.phone);
    await _openBy(t, _Device.phone, 'm-alpha');
    expect(_menuOpen(), isTrue);
    await t.binding.handlePopRoute();
    await settle(t, 6);
    expect(_menuOpen(), isFalse);

    await _openBy(t, _Device.phone, 'm-alpha');
    expect(_menuOpen(), isTrue);
    await t.dragFrom(const Offset(195, 30), const Offset(0, 260));
    await settle(t, 6);
    expect(_menuOpen(), isFalse);

    // Escape on a computer.
    await _pump(t, s, _Device.desktop);
    await _openBy(t, _Device.desktop, 'm-alpha');
    expect(_menuOpen(), isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t, 6);
    expect(_menuOpen(), isFalse);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a show: «Resume S1 · E2» in the preview', (t) async {
    final s = await _services(locale: const Locale('en'));
    await _pump(t, s, _Device.phone);
    await _openFor(t, _show);
    expect(_menuOpen(), isTrue);
    expect(find.text('Resume S1 · E2'), findsOneWidget);
    expect(_key('item-menu-markWatched'), findsOneWidget);
    expect(_key('item-menu-details'), findsOneWidget);
    await t.binding.handlePopRoute();
    await settle(t, 6);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('an episode: its own menu', (t) async {
    final s = await _services(locale: const Locale('en'));
    await _pump(t, s, _Device.desktop);
    await _openFor(t, _episode(3));
    expect(_menuOpen(), isTrue);
    expect(
      find.descendant(
        of: _key('long-press-menu-preview'),
        matching: find.text('Episode 3'),
      ),
      findsOneWidget,
    );
    expect(_key('item-menu-play'), findsOneWidget);
    expect(_key('item-menu-markWatched'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t, 6);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
    'BUG-257: Enter held on a card opens the menu and picks nothing',
    (t) async {
      for (final d in [_Device.desktop, _Device.tv]) {
        final s = await _services(locale: const Locale('en'));
        await _pump(t, s, d);
        Focus.of(
          t.element(
            find
                .descendant(
                  of: _poster('m-alpha'),
                  matching: find.byType(AnimatedScale),
                )
                .first,
          ),
        ).requestFocus();
        await settle(t, 2);
        await t.sendKeyDownEvent(LogicalKeyboardKey.enter);
        await t.pump(const Duration(milliseconds: 500));
        for (var i = 0; i < 40; i++) {
          await t.sendKeyRepeatEvent(LogicalKeyboardKey.enter);
          await t.pump(const Duration(milliseconds: 33));
        }
        expect(_menuOpen(), isTrue, reason: '$d');
        await t.sendKeyUpEvent(LogicalKeyboardKey.enter);
        await settle(t, 6);
        expect(_menuOpen(), isTrue, reason: '$d');
        expect(
          _key('long-press-menu-lit'),
          d == _Device.tv ? findsOne : findsNothing,
        );
        await t.sendKeyEvent(LogicalKeyboardKey.escape);
        await settle(t, 6);
        await t.pumpWidget(const SizedBox());
      }
    },
  );

  testWidgets('a kid profile: no editing, no removal', (t) async {
    final s = await _services(kid: true, locale: const Locale('ru'));
    expect(s.profileControl.restricted, isTrue);
    await _pump(t, s, _Device.phone);
    await _openFor(t, _movie);
    expect(_menuOpen(), isTrue);
    expect(_key('item-menu-play'), findsOneWidget);
    expect(_key('item-menu-markWatched'), findsOneWidget);
    expect(_key('item-menu-editMetadata'), findsNothing);
    expect(_key('item-menu-personal'), findsNothing);
    expect(_key('item-menu-deleteDownload'), findsNothing);
    await t.binding.handlePopRoute();
    await settle(t, 6);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a finger slides across the entries: ticks, picks on release', (
    t,
  ) async {
    final haptics = _fakeHaptics();
    final s = await _services(locale: const Locale('en'));
    await _pump(t, s, _Device.tablet);
    await _openBy(t, _Device.tablet, 'm-alpha');
    haptics.clear();
    final from = t.getCenter(_key('item-menu-markWatched'));
    // «Trailer» sits in the quick row above (UI-063 layout).
    final to = t.getCenter(_key('item-menu-trailer'));
    final g = await t.startGesture(from);
    await t.pump();
    await g.moveTo(Offset(from.dx, from.dy - 20));
    await t.pump();
    await g.moveTo(to);
    await t.pump();
    await g.up();
    await settle(t, 8);
    final played = haptics.played.map((e) => e.$1).toList();
    expect(played.where((e) => e == HapticEvent.selection), isNotEmpty);
    expect(played, contains(HapticEvent.tap));
    expect(_menuOpen(), isFalse);
    // «Trailer» was picked: this movie has none, the snack bar says so.
    expect(find.text('No trailer found'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a menu taller than the screen scrolls and picks nothing', (
    t,
  ) async {
    final s = await _services(locale: const Locale('en'));
    await _pump(t, s, _Device.phone);
    setSurface(t, const Size(390, 500), dpr: _Device.phone.dpr);
    await settle(t, 2);
    await _openBy(t, _Device.phone, 'm-alpha');
    final row = _key('item-menu-markWatched');
    final before = t.getCenter(row);
    final g = await t.startGesture(const Offset(195, 400));
    for (var i = 0; i < 6; i++) {
      await g.moveBy(const Offset(0, -30));
      await t.pump();
    }
    expect(t.getCenter(row).dy, lessThan(before.dy - 100));
    await g.up();
    await settle(t, 8);
    expect(_menuOpen(), isTrue);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a destructive entry: red, warning, confirm and «Undo»', (
    t,
  ) async {
    final haptics = _fakeHaptics();
    setSurface(t, const Size(390, 844), dpr: 2);
    var removed = false;
    var undone = false;
    await t.pumpWidget(
      FormFactorScope(
        formFactor: FormFactor.phone,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: TextButton(
                  key: const ValueKey('open'),
                  onPressed: () async {
                    final v = await showLongPressMenu<String>(
                      context,
                      label: 'Recording',
                      preview: const LongPressMenuPreview(
                        art: ColoredBox(color: PaTokens.bgSunken),
                        title: 'Recording',
                      ),
                      quick: const [
                        LongPressMenuAction(
                          value: 'watch',
                          key: ValueKey('menu-watch'),
                          icon: Icons.play_arrow,
                          label: 'Watch',
                        ),
                      ],
                      sections: const [
                        [
                          LongPressMenuAction(
                            value: 'soon',
                            key: ValueKey('menu-soon'),
                            icon: Icons.schedule,
                            label: 'Later',
                            enabled: false,
                            note: 'soon',
                          ),
                        ],
                        [
                          LongPressMenuAction(
                            value: 'delete',
                            key: ValueKey('menu-delete'),
                            icon: Icons.delete_outline,
                            label: 'Delete recording',
                            destructive: true,
                          ),
                        ],
                      ],
                    );
                    if (v != 'delete' || !context.mounted) return;
                    final messenger = ScaffoldMessenger.of(context);
                    if (!await confirmDestructive(
                      context,
                      title: 'Delete recording?',
                      confirmLabel: 'Delete',
                    )) {
                      return;
                    }
                    removed = true;
                    undone = await showUndoSnack(
                      messenger,
                      message: 'Recording deleted',
                      undoLabel: 'Undo',
                    );
                    if (undone) removed = false;
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(_key('open'));
    await settle(t, 6);
    expect(_key('long-press-menu-preview'), findsOneWidget);
    // A disabled entry does nothing.
    expect(t.widget<LongPressMenuEntry>(_key('menu-soon')).enabled, isFalse);
    await t.tap(_key('menu-soon'));
    await settle(t, 4);
    expect(_key('long-press-menu-preview'), findsOneWidget);

    final label = t.widget<Text>(
      find.descendant(
        of: _key('menu-delete'),
        matching: find.text('Delete recording'),
      ),
    );
    expect(
      label.style?.color,
      isNot(t.widget<Text>(find.text('Watch')).style?.color),
    );
    haptics.clear();
    await t.tap(_key('menu-delete'));
    await settle(t, 6);
    expect(haptics.played.map((e) => e.$1), contains(HapticEvent.warning));
    expect(_key('long-press-menu-confirm'), findsOneWidget);
    await t.tap(_key('long-press-menu-confirm-ok'));
    await settle(t, 6);
    expect(removed, isTrue);
    expect(find.text('Recording deleted'), findsOneWidget);
    await t.tap(find.text('Undo'));
    await settle(t, 6);
    expect(undone, isTrue);
    expect(removed, isFalse);

    // «Cancel» in the confirmation keeps it.
    await t.tap(_key('open'));
    await settle(t, 6);
    await t.tap(_key('menu-delete'));
    await settle(t, 6);
    await t.tap(_key('long-press-menu-confirm-cancel'));
    await settle(t, 6);
    expect(removed, isFalse);
  });

  testWidgets('a Twitch stream card: live preview, open on Twitch, link', (
    t,
  ) async {
    setSurface(t, const Size(1280, 800));
    final opened = <Uri>[];
    final before = openExternalLink;
    openExternalLink = (url) async {
      opened.add(url);
      return true;
    };
    addTearDown(() => openExternalLink = before);
    String? copied;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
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
    final services = await twitchServices(
      twitch: FakeTwitchBackend.demo(now: demoNow),
    );
    services.locale.value = const Locale('en');
    await t.pumpWidget(testApp(services, section: Section.twitch));
    await settle(t);
    final card = find.byType(TwitchLiveCard).first;
    final stream = t.widget<TwitchLiveCard>(card).stream;
    await showClear(t, card);
    await settle(t, 4);
    await t.tap(card, buttons: kSecondaryMouseButton);
    await settle(t, 6);
    expect(_menuOpen(), isTrue);
    final preview = _key('long-press-menu-preview');
    expect(
      find.descendant(of: preview, matching: find.byType(LiveMark)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: preview, matching: find.byType(LiveViewerCount)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: preview, matching: find.text(stream.displayName)),
      findsOneWidget,
    );
    expect(_key('twitch-stream-menu-watch'), findsOneWidget);
    expect(_key('twitch-stream-menu-channel'), findsOneWidget);
    expect(_key('twitch-stream-menu-favorite'), findsOneWidget);
    await t.tap(_key('twitch-stream-menu-copy-link'));
    await settle(t, 6);
    expect(copied, 'https://www.twitch.tv/${stream.login}');
    expect(find.text('Link copied'), findsOneWidget);

    await t.tap(card, buttons: kSecondaryMouseButton);
    await settle(t, 6);
    await t.tap(_key('twitch-stream-menu-open-on-twitch'));
    await settle(t, 6);
    expect(opened, [Uri.parse('https://www.twitch.tv/${stream.login}')]);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('Reduce transparency: no blur, the panel is opaque', (t) async {
    setSurface(t, const Size(390, 844), dpr: 2);
    await t.pumpWidget(
      FormFactorScope(
        formFactor: FormFactor.phone,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) =>
              PaGlassSettings(reduceTransparency: true, child: child!),
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: TextButton(
                  key: const ValueKey('open'),
                  onPressed: () => showLongPressMenu<int>(
                    context,
                    label: 'x',
                    preview: const LongPressMenuPreview(
                      art: ColoredBox(color: PaTokens.bgSunken),
                      title: 'x',
                    ),
                    sections: const [
                      [
                        LongPressMenuAction(
                          value: 1,
                          key: ValueKey('menu-one'),
                          icon: Icons.check,
                          label: 'One',
                        ),
                      ],
                    ],
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(_key('open'));
    await settle(t, 6);
    expect(_key('menu-one'), findsOneWidget);
    expect(find.byType(BackdropFilter), findsNothing);
  });

  group('goldens', () {
    for (final d in [_Device.phone, _Device.desktop]) {
      testWidgets('menu of a movie, ${d.name}', (t) async {
        final s = await _services(locale: const Locale('ru'));
        await _pump(t, s, d);
        await _openBy(t, d, 'm-alpha');
        // The placeholder art loads on real time: let it, so the snapshot
        // does not depend on how busy the machine is.
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 500)),
        );
        await settle(t, 4);
        await expectLater(
          find.byKey(screenshotKey),
          matchesGoldenFile('goldens/long_press_menu_${d.name}.png'),
        );
        await t.pumpWidget(const SizedBox());
      });
    }
  });
}
