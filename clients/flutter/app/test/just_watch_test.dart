// SPDX-License-Identifier: MPL-2.0
//
// UI-047: the "just watch" mode of a profile. A profile in the mode sees
// one screen of large cards (Continue, One more episode, favourites) with
// no navigation, settings, search or menus; leaving it needs the PIN of an
// adult profile. In-memory profiles (FakeProfiles.demo: Alex with PIN 1234,
// Sam, kid Mia). With KINOLUNE_SCREENSHOTS_DIR set the frames are written
// to docs/screenshots/progress/ui-047:
//   KINOLUNE_SCREENSHOTS_DIR=$PWD/../../../docs/screenshots/progress/ui-047 \
//     flutter test test/just_watch_test.dart

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/shell/phone_tab_bar.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/app_links.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/profiles/just_watch_pick_screen.dart';
import 'package:kinolune/profiles/just_watch_screen.dart';
import 'package:kinolune/profiles/profile_controller.dart';
import 'package:kinolune/profiles/profiles_screen.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/screens/search_screen.dart';
import 'package:kinolune/screens/settings_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/notification_taps.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/long_press_menu.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart' show PlayerScreen, PlayerScreenState;

import 'support/test_app.dart';

Finder _key(String k) => find.byKey(ValueKey(k));

/// Preferences without the start picker; Sam in the mode when [samMode].
MemoryPreferences _prefs({bool samMode = true}) {
  final p = MemoryPreferences();
  p.values[Preferences.profilesPickerOnStart] = 'false';
  if (samMode) p.values[Preferences.profileJustWatch('p-sam')] = 'true';
  return p;
}

LibraryProfile _named(ProfileController c, String name) =>
    c.all.firstWhere((p) => p.name == name);

/// Demo services with two favourites, Sam active and in the mode.
Future<AppServices> _services({bool samMode = true}) async {
  final library = FakeLibrary.demo(scanStepDelay: Duration.zero);
  final s = await demoServices(
    library: library,
    preferences: _prefs(samMode: samMode),
    profiles: FakeProfiles.demo(),
  );
  final movies = await library.movies().first;
  final shows = await library.shows().first;
  await library.setFavorite(movies.first.id, true);
  if (shows.isNotEmpty) await library.setFavorite(shows.first.id, true);
  final c = s.profileControl;
  expect(await c.switchTo(_named(c, 'Sam')), PinCheck.ok);
  return s;
}

Future<void> _open(
  WidgetTester t,
  AppServices s, {
  FormFactor ff = FormFactor.phone,
}) async {
  if (ff == FormFactor.tv) {
    setSurface(t, const Size(960, 540), dpr: 2);
  } else if (ff == FormFactor.phone) {
    setSurface(t, const Size(390, 844), dpr: 2);
  } else {
    setSurface(t, const Size(1280, 800));
  }
  await t.pumpWidget(testApp(s, formFactor: ff));
  await settle(t);
}

Future<void> _tapPin(WidgetTester t, String pin) async {
  for (final d in pin.split('')) {
    await t.tap(find.byKey(ValueKey('pin-key-$d')).last);
    await t.pump();
  }
  await t.tap(find.byKey(const ValueKey('pin-key-ok')).last);
  await settle(t, 4);
}

/// Nothing of the full app is on screen.
void _expectNoChrome() {
  expect(find.byType(JustWatchScreen), findsOneWidget);
  expect(find.byType(AppShell), findsNothing);
  expect(find.byType(SettingsScreen), findsNothing);
  expect(find.byType(SearchScreen), findsNothing);
  expect(find.byType(PhoneTabBar), findsNothing);
  expect(find.byType(NavigationRail), findsNothing);
  expect(find.byType(Drawer), findsNothing);
  expect(find.byType(PopupMenuButton<Object>), findsNothing);
  expect(_key('nav-profile'), findsNothing);
}

void main() {
  setUpAll(loadAppFonts);
  tearDown(() {
    AppLinkQueue.instance.reset();
    LaunchLinks.reset();
  });

  group('ProfileController', () {
    Future<ProfileController> ctl({bool samMode = false}) async {
      final c = ProfileController(
        store: FakeProfiles.demo(),
        preferences: _prefs(samMode: samMode),
      );
      await c.init();
      return c;
    }

    test('the mode is kept per profile and leaving it needs the parent '
        'PIN', () async {
      final c = await ctl(samMode: true);
      final sam = _named(c, 'Sam');
      final alex = _named(c, 'Alex');
      final mia = _named(c, 'Mia');
      expect(c.justWatch(sam), isTrue);
      expect(c.justWatch(alex), isFalse);
      expect(await c.switchTo(sam), PinCheck.ok);
      expect(c.justWatchActive, isTrue);
      // Any other profile: the parent PIN first (Alex: his own PIN, which
      // is the parent PIN, once).
      expect(c.needsFor(mia).parentPin, isTrue);
      expect(c.needsFor(alex).parentPin, isFalse);
      expect(c.needsFor(alex).profilePin, isTrue);
      expect(await c.switchTo(alex, pin: '0000'), PinCheck.wrong);
      expect(c.justWatchActive, isTrue);
      expect(await c.switchTo(alex, pin: '1234'), PinCheck.ok);
      expect(c.justWatchActive, isFalse);
    });

    test('the mode turned on in Settings does not stay open for the child '
        '(BUG-480)', () async {
      final c = await ctl(samMode: false);
      final sam = _named(c, 'Sam');
      final pin = sam.hasPin && !sam.isKid ? '1234' : null;
      expect(await c.switchTo(sam, pin: pin), PinCheck.ok);
      expect(await c.unlockSettings('1234'), PinCheck.ok);
      await c.update(sam.id, sam.settings, justWatch: true);
      expect(c.justWatchActive, isTrue);
      expect(c.needsFor(_named(c, 'Mia')).parentPin, isTrue);
      expect(c.manageLocked, isTrue);
    });

    test('the mode needs a parent PIN on another profile and keeps none of '
        'its own', () async {
      final c = await ctl();
      final alex = _named(c, 'Alex');
      final sam = _named(c, 'Sam');
      // Alex's PIN is the only parent PIN: he cannot be in the mode.
      expect(c.needsParentPinForJustWatch(id: alex.id), isTrue);
      await expectLater(
        c.update(alex.id, alex.settings, justWatch: true),
        throwsA(
          isA<ProfileChangeException>().having(
            (e) => e.error,
            'error',
            ProfileChangeError.needsParentPin,
          ),
        ),
      );
      expect(c.justWatch(c.all.firstWhere((p) => p.id == alex.id)), isFalse);

      // Sam with a PIN: the mode removes it (the core would take it for a
      // parent PIN that opens the mode).
      await c.setPin(sam.id, '5555');
      expect(_named(c, 'Sam').hasPin, isTrue);
      await c.update(sam.id, sam.settings, justWatch: true);
      expect(c.justWatch(_named(c, 'Sam')), isTrue);
      expect(_named(c, 'Sam').hasPin, isFalse);
      await expectLater(
        c.setPin(sam.id, '5555'),
        throwsA(
          isA<ProfileChangeException>().having(
            (e) => e.error,
            'error',
            ProfileChangeError.justWatchPin,
          ),
        ),
      );
      // The last parent PIN stays while a profile is in the mode.
      await expectLater(
        c.setPin(alex.id, null),
        throwsA(isA<ProfileChangeException>()),
      );

      // Off again: nothing stays.
      await c.update(sam.id, sam.settings, justWatch: false);
      expect(c.justWatch(_named(c, 'Sam')), isFalse);
    });

    test('a new profile can start in the mode', () async {
      final c = await ctl();
      final p = await c.create(
        const ProfileSettings(name: 'Grandma'),
        justWatch: true,
      );
      expect(c.justWatch(p), isTrue);
      expect(p.hasPin, isFalse);
    });
  });

  for (final ff in [FormFactor.phone, FormFactor.tv, FormFactor.desktop]) {
    final name = ff.name;

    testWidgets('$name: only large cards, no settings or menus', (t) async {
      final s = await _services();
      await _open(t, s, ff: ff);
      _expectNoChrome();
      expect(_key('just-watch-continue'), findsOneWidget);
      expect(find.byKey(justWatchExitKey), findsOneWidget);
      if (ff != FormFactor.desktop) {
        await capture(t, '$name-just-watch');
        s.locale.value = const Locale('ru');
        await settle(t, 4);
        await capture(t, '$name-just-watch-ru');
        s.locale.value = null;
        await settle(t, 4);
      }
      await t.scrollUntilVisible(
        _key('just-watch-favorites'),
        200,
        scrollable: find
            .descendant(
              of: find.byType(JustWatchScreen),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await settle(t, 2);
      expect(_key('just-watch-favorites'), findsOneWidget);

      // A long press or the menu key opens no item menu.
      final card = find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key! as ValueKey<String>).value.startsWith('just-watch-fav-'),
      );
      await t.longPress(card.first);
      await settle(t, 4);
      expect(find.byType(PopupMenuItem<Object>), findsNothing);
      expect(find.byType(LongPressMenuEntry), findsNothing);
      expect(find.byType(BottomSheet), findsNothing);
      _expectNoChrome();
    });

    testWidgets('$name: leaving needs the adult PIN', (t) async {
      final s = await _services();
      await _open(t, s, ff: ff);
      await t.tap(find.byKey(justWatchExitKey));
      await settle(t, 6);
      expect(_key('profile-picker'), findsOneWidget);

      // Kid Mia: the parent PIN; a wrong one keeps the mode.
      await t.tap(_key('profile-pick-3'));
      await settle(t, 6);
      expect(_key('pin-dialog'), findsOneWidget);
      await _tapPin(t, '0000');
      expect(_key('pin-error'), findsOneWidget);
      if (ff != FormFactor.desktop) await capture(t, '$name-just-watch-pin');
      await t.tap(_key('pin-cancel').last);
      await settle(t, 6);
      expect(s.profileControl.active!.name, 'Sam');

      // Back from the picker: still the simple screen.
      await t.pageBack();
      await settle(t, 6);
      _expectNoChrome();

      // Alex with his PIN: the full app again.
      await t.tap(find.byKey(justWatchExitKey));
      await settle(t, 6);
      await t.tap(_key('profile-pick-1'));
      await settle(t, 6);
      await _tapPin(t, '1234');
      await settle(t, 6);
      expect(s.profileControl.active!.name, 'Alex');
      expect(find.byType(JustWatchScreen), findsNothing);
      expect(find.byType(AppShell), findsOneWidget);
    });
  }

  testWidgets('the switch in the profile editor turns the mode on', (t) async {
    final s = await demoServices(
      preferences: _prefs(samMode: false),
      profiles: FakeProfiles.demo(),
    );
    final c = s.profileControl;
    final sam = _named(c, 'Sam');
    // The owner's language in the screenshot.
    s.locale.value = const Locale('ru');
    await _open(t, s);
    expect(find.byType(AppShell), findsOneWidget);
    final context = t.element(find.byType(Scaffold).first);
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ProfileEditorScreen(profile: sam),
        ),
      ),
    );
    await settle(t, 8);
    expect(_key('profile-section-pin'), findsOneWidget);
    await t.ensureVisible(_key('profile-just-watch'));
    await settle(t, 2);
    await t.tap(_key('profile-just-watch'));
    await settle(t, 4);
    // Its own PIN is gone from the editor.
    expect(_key('profile-section-pin'), findsNothing);
    expect(_key('profile-just-watch-no-pin'), findsOneWidget);
    await t.ensureVisible(_key('profile-just-watch'));
    await settle(t, 2);
    await capture(t, 'phone-editor-ru');
    await t.ensureVisible(_key('profile-save'));
    await settle(t, 2);
    await t.tap(_key('profile-save'));
    await settle(t, 8);
    expect(c.justWatch(_named(c, 'Sam')), isTrue);
    // The list marks it.
    final en = lookupAppLocalizations(const Locale('en'));
    expect(
      profileSummary(en, _named(c, 'Sam'), justWatch: true),
      contains(en.profilesJustWatch),
    );
  });

  // UI-084: the mode has no library, so a grown-up picks its films here.
  group('choosing films', () {
    /// Sam in the mode with an empty screen: nothing started, no favourites.
    Future<(AppServices, FakeLibrary)> empty() async {
      final library = FakeLibrary.items([
        for (final (id, title) in [('m1', 'Alpha'), ('m2', 'Beta')])
          LibraryItem(
            id: id,
            kind: ItemKind.movie,
            title: title,
            year: 2020,
            filePath: '/media/$id.mkv',
          ),
        const LibraryItem(
          id: 's1',
          kind: ItemKind.show,
          title: 'Gamma',
          filePath: '',
        ),
      ]);
      final s = await demoServices(
        library: library,
        preferences: _prefs(),
        profiles: FakeProfiles.demo(),
      );
      final c = s.profileControl;
      expect(await c.switchTo(_named(c, 'Sam')), PinCheck.ok);
      return (s, library);
    }

    for (final ff in [FormFactor.phone, FormFactor.tv, FormFactor.desktop]) {
      testWidgets('${ff.name}: the parent PIN, then a tick is a large card', (
        t,
      ) async {
        final (s, library) = await empty();
        await _open(t, s, ff: ff);
        expect(_key('just-watch-empty'), findsOneWidget);

        // A wrong PIN opens nothing.
        await t.ensureVisible(find.byKey(justWatchPickKey));
        await t.tap(find.byKey(justWatchPickKey));
        await settle(t, 6);
        expect(_key('pin-dialog'), findsOneWidget);
        await _tapPin(t, '0000');
        expect(find.byType(JustWatchPickScreen), findsNothing);
        await _tapPin(t, '1234');
        await settle(t, 6);
        expect(find.byType(JustWatchPickScreen), findsOneWidget);
        // The PIN opens this page only: the mode stays on.
        expect(s.profileControl.justWatchActive, isTrue);

        await t.enterText(_key('just-watch-pick-search'), 'bet');
        await settle(t, 2);
        expect(_key('just-watch-pick-m1'), findsNothing);
        final beta = _key('just-watch-pick-m2');
        await t.ensureVisible(beta);
        await settle(t, 2);
        await t.tap(
          find.descendant(of: beta, matching: find.byType(AspectRatio)).first,
        );
        await settle(t, 4);
        expect(await library.isFavorite('m2'), isTrue);
        expect(find.byType(SnackBar), findsNothing);
        await capture(t, '${ff.name}-just-watch-pick');

        await t.ensureVisible(_key('just-watch-pick-done'));
        await t.tap(_key('just-watch-pick-done'));
        await settle(t, 12);
        expect(find.byType(JustWatchPickScreen), findsNothing);
        expect(_key('just-watch-empty'), findsNothing);
        expect(_key('just-watch-fav-m2'), findsOneWidget);

        // The button stays under the cards and asks again.
        await t.ensureVisible(find.byKey(justWatchPickKey));
        await settle(t, 2);
        await t.tap(find.byKey(justWatchPickKey));
        await settle(t, 6);
        expect(_key('pin-dialog'), findsOneWidget);
        await _tapPin(t, '1234');
        await settle(t, 6);
        await t.ensureVisible(beta);
        await settle(t, 2);
        await t.tap(
          find.descendant(of: beta, matching: find.byType(AspectRatio)).first,
        );
        await settle(t, 4);
        expect(await library.isFavorite('m2'), isFalse);
      });
    }
  });

  // BUG-272: the mode plays what its cards may play; the rest is gone.
  group('links from outside', () {
    final players = find.byType(PlayerScreen, skipOffstage: false);

    Future<void> send(WidgetTester t, AppLink link) async {
      AppLinkQueue.instance.add(link);
      await settle(t, 30);
    }

    /// A film with no card here.
    Future<LibraryItem> hidden(AppServices s) async {
      final feed = await s.library.continueWatching().first;
      final favorite = (await s.library.movies().first).first.id;
      final started = {for (final (item, _) in feed) item.id};
      return (await s.library.movies().first).firstWhere(
        (m) =>
            m.kind == ItemKind.movie &&
            m.id != favorite &&
            !started.contains(m.id),
      );
    }

    Future<void> close(WidgetTester t) async {
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    }

    testWidgets('a favourite plays, the rest never reaches the parent', (
      t,
    ) async {
      final s = await _services();
      final favorite = (await s.library.movies().first).first;
      final other = await hidden(s);
      await _open(t, s);
      for (final link in [
        PlayLink(other.id),
        ItemLink(favorite.id),
        const SearchLink('orbit'),
        const FileLink('/elsewhere/holiday.mkv'),
        const TwitchLiveLink('somechannel'),
        const DownloadsLink(),
      ]) {
        await send(t, link);
        expect(players, findsNothing, reason: '$link');
        expect(AppLinkQueue.instance.pending, isEmpty, reason: '$link');
        _expectNoChrome();
      }

      // From the system, as a second start of the app.
      await t.binding.defaultBinaryMessenger.handlePlatformMessage(
        'app.kinolune/links',
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('open', [AppLink.play(favorite.id)]),
        ),
        (_) {},
      );
      await settle(t, 30);
      expect(players, findsOneWidget);
      final player = t.state<PlayerScreenState>(players);
      expect(player.request.title, favorite.title);
      // Again: the film goes on.
      await send(t, PlayLink(favorite.id));
      expect(t.state<PlayerScreenState>(players), same(player));
      Navigator.of(t.element(players)).pop();
      await settle(t);

      final c = s.profileControl;
      expect(await c.switchTo(_named(c, 'Alex'), pin: '1234'), PinCheck.ok);
      await settle(t, 30);
      expect(find.byType(AppShell), findsOneWidget);
      expect(players, findsNothing);
      expect(find.byType(MovieDetailScreen), findsNothing);
      await close(t);
    });

    testWidgets('continue plays the first card of Continue', (t) async {
      final s = await _services();
      final film = await hidden(s);
      await s.library.saveProgress(
        Progress(
          itemId: film.id,
          positionMs: 1800000,
          durationMs: 6000000,
          updatedAt: DateTime(2100),
        ),
      );
      await _open(t, s);
      await send(t, const ContinueLink());
      expect(players, findsOneWidget);
      expect(t.state<PlayerScreenState>(players).request.title, film.title);
      // Paused: it goes on.
      final engine = s.handoff.engine!;
      for (final link in [const ContinueLink(), PlayLink(film.id)]) {
        await engine.pause();
        await send(t, link);
        expect(engine.state.value.playing, isTrue, reason: '$link');
      }
      expect(players, findsOneWidget);
      await close(t);
    });

    testWidgets('under App Lock it waits, but not for another profile', (
      t,
    ) async {
      final s = await _services();
      final favorite = (await s.library.movies().first).first;
      final c = s.profileControl;
      await c.setAppLock(true);
      await _open(t, s);
      c.onBackground();
      await settle(t);
      expect(c.locked, isTrue);
      await send(t, PlayLink(favorite.id));
      expect(players, findsNothing);
      // Nothing is left for a shell that comes next.
      expect(AppLinkQueue.instance.pending, isEmpty);
      expect(await c.unlockApp('1234'), PinCheck.ok);
      await settle(t, 30);
      expect(players, findsOneWidget);
      await close(t);
    });

    testWidgets('a tap on a notification opens nothing', (t) async {
      final s = await _services();
      await _open(t, s);
      NotificationTaps.instance.handle('twitch/channel/somechannel');
      await settle(t, 6);
      _expectNoChrome();
      expect(
        ModalRoute.of(t.element(find.byType(JustWatchScreen)))!.isCurrent,
        isTrue,
      );
      await close(t);
    });
  });
}
