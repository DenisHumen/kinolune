// SPDX-License-Identifier: MPL-2.0
//
// BUG-061: links of the cold start are not lost and not opened too early.
// * The queue keeps a link until a shell takes it; one the shell could not
//   take (it went away) waits for the next shell, in order.
// * A link that comes during the first-run setup opens after it.
// * BUG-097: a link of the cold start on iOS (the runner's `take`, or an
//   `open` before Dart listens) waits through «who is watching?» and opens
//   in the shell of the picked profile.
// * A stream asked for before the embed has checked its runtime waits for
//   that check and plays in the embed, not «Open on Twitch» with "playback
//   comes in later versions".

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/app_links.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/onboarding_screen.dart';
import 'package:kinolune/screens/search_screen.dart';
import 'package:kinolune/screens/twitch/twitch_embed_screen.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/cloud_link.dart' show CloudRedirects;
import 'package:kinolune/twitch/twitch_embed.dart';
import 'package:kinolune/twitch/twitch_service.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

final _en = lookupAppLocalizations(const Locale('en'));

final _fileWaits = find.byKey(const ValueKey('onboarding-file-waits'));

AppShellState _shell(WidgetTester t) =>
    t.state<AppShellState>(find.byType(AppShell));

void main() {
  tearDown(() {
    AppLinkQueue.instance.reset();
    LaunchLinks.reset();
  });

  group('AppLinkQueue', () {
    test('keeps links until a taker comes, then opens them in order', () async {
      final q = AppLinkQueue();
      q
        ..add(const SearchLink('a'))
        ..add(const ItemLink('b'));
      await pumpEventQueue();
      expect(q.pending, hasLength(2));

      final taken = <AppLink>[];
      q.attach((l) async {
        taken.add(l);
        return true;
      });
      await pumpEventQueue();
      expect(taken.map((l) => l.runtimeType), [SearchLink, ItemLink]);
      expect(q.pending, isEmpty);
    });

    test('a shell that went away leaves the link to the next one', () async {
      final q = AppLinkQueue();
      final gone = Completer<bool>();
      Future<bool> first(AppLink _) => gone.future;
      q
        ..attach(first)
        ..add(const TwitchLiveLink('somechannel'));
      await pumpEventQueue();
      expect(q.pending, hasLength(1));

      // The new shell comes before the old one has answered.
      final taken = <AppLink>[];
      Future<bool> second(AppLink l) async {
        taken.add(l);
        return true;
      }

      q
        ..attach(second)
        ..detach(first);
      gone.complete(false);
      await pumpEventQueue();
      expect(taken.single, isA<TwitchLiveLink>());
      expect(q.pending, isEmpty);
    });

    test('a taker that says no keeps the link without spinning', () async {
      final q = AppLinkQueue();
      var asked = 0;
      Future<bool> no(AppLink _) async {
        asked++;
        return false;
      }

      q
        ..attach(no)
        ..add(const SearchLink('x'));
      await pumpEventQueue();
      expect(asked, 1);
      expect(q.pending, hasLength(1));
      q.detach(no);
      q.add(const SearchLink('y'));
      await pumpEventQueue();
      expect(asked, 1);
      expect(q.pending, hasLength(2));
    });
  });

  // BUG-267: a cloud sign-in comes back while the app has just locked.
  test('a cloud sign-in neither waits nor is held by other links', () async {
    final q = AppLinkQueue()..add(const SearchLink('waits'));
    final got = CloudRedirects.stream.first;
    q.add(const OAuthLink('kinolune://oauth?code=c&state=s'));
    expect(await got, 'kinolune://oauth?code=c&state=s');
    expect(q.pending.single, isA<SearchLink>());
  });

  testWidgets('a link waits under the App Lock pad (BUG-267)', (t) async {
    setSurface(t, const Size(1280, 800));
    final prefs = MemoryPreferences()
      ..values[Preferences.profilesPickerOnStart] = 'false'
      ..values[Preferences.profilesAppLock] = 'true';
    final services = await demoServices(
      preferences: prefs,
      profiles: FakeProfiles.demo(),
    );
    expect(services.profileControl.locked, isTrue);
    await t.pumpWidget(testApp(services));
    await settle(t);
    AppLinkQueue.instance.add(const SearchLink('orbit'));
    await settle(t);
    // The page of the section itself is built with the shell.
    final opened = find.byWidgetPredicate(
      (w) => w is SearchScreen && w.initialQuery == 'orbit',
      skipOffstage: false,
    );
    expect(opened, findsNothing);
    expect(AppLinkQueue.instance.pending, hasLength(1));

    await services.profileControl.unlockApp('1234');
    await settle(t);
    expect(opened, findsOneWidget);
    expect(_shell(t).section, Section.search);
    expect(AppLinkQueue.instance.pending, isEmpty);
  });

  group('players settled', () {
    test(
      'the embed registration holds the route from its first line',
      () async {
        final services = await twitchServices();
        final twitch = services.twitch;
        expect(twitch.playersSettled, isTrue);
        final runtime = Completer<bool>();
        final registration = registerTwitchEmbed(
          twitch,
          engine: TwitchEmbedEngine.webKitGtk,
          available: (_) => runtime.future,
        );
        // Synchronously, as main() starts it before runApp.
        expect(twitch.playersSettled, isFalse);
        var settled = false;
        unawaited(twitch.whenPlayersSettled.then((_) => settled = true));
        await pumpEventQueue();
        expect(settled, isFalse);
        expect(twitch.playRoute, TwitchPlayRoute.openOnTwitch);

        runtime.complete(true);
        await registration;
        await pumpEventQueue();
        expect(settled, isTrue);
        expect(twitch.playersSettled, isTrue);
        expect(twitch.playRoute, TwitchPlayRoute.embed);
      },
    );

    test('a failed runtime check settles too', () async {
      final services = await twitchServices();
      await registerTwitchEmbed(
        services.twitch,
        engine: TwitchEmbedEngine.webKitGtk,
        available: (_) async => throw StateError('no gtk'),
      );
      expect(services.twitch.playersSettled, isTrue);
      expect(services.twitch.embedMissing, TwitchEmbedMissing.webKitGtk);
    });
  });

  group('cold start', () {
    testWidgets('a live link before the embed is registered plays in the '
        'embed, not «Open on Twitch»', (t) async {
      setSurface(t, const Size(1280, 800));
      final services = await twitchServices();
      final twitch = services.twitch;
      // As main() does: the embed checks its runtime after start.
      final runtime = Completer<void>();
      final opened = <TwitchPlayTarget>[];
      unawaited(
        twitch.settingUpPlayers(() async {
          await runtime.future;
          twitch.embedPlayer = (context, target) async => opened.add(target);
        }),
      );
      // The link of the first start, there before the shell.
      LaunchLinks.reset(initial: ['kinolune://twitch/live/somechannel']);
      await t.pumpWidget(testApp(services));
      await settle(t);
      expect(find.text(_en.twitchPlayerLater), findsNothing);
      expect(opened, isEmpty);

      runtime.complete();
      await settle(t);
      expect(find.text(_en.twitchPlayerLater), findsNothing);
      expect(opened.single.login, 'somechannel');
      expect(AppLinkQueue.instance.pending, isEmpty);
    });

    testWidgets('without any player after the check: «Open on Twitch»', (
      t,
    ) async {
      setSurface(t, const Size(1280, 800));
      final services = await twitchServices();
      final runtime = Completer<void>();
      unawaited(services.twitch.settingUpPlayers(() => runtime.future));
      LaunchLinks.reset(initial: ['kinolune://twitch/live/somechannel']);
      await t.pumpWidget(testApp(services));
      await settle(t);
      expect(find.text(_en.twitchPlayerLater), findsNothing);
      runtime.complete();
      await settle(t);
      expect(find.text(_en.twitchPlayerLater), findsOneWidget);
    });

    // BUG-097: iOS hands a link of the cold start over the channel — the
    // runner keeps it for `take`, or sends `open` before Dart listens —
    // while «who is watching?» is on screen; the shell of the picked
    // profile opens it.
    for (final via in ['take', 'open']) {
      testWidgets('a link of the cold start waits through the profile picker '
          '($via)', (t) async {
        setSurface(t, const Size(390, 844));
        final prefs = MemoryPreferences()
          ..values[Preferences.onboardingDone] = 'true';
        final services = await demoServices(
          preferences: prefs,
          profiles: FakeProfiles.demo(),
        );
        expect(services.profileControl.pickerPending, isTrue);
        const channel = MethodChannel('app.kinolune/links');
        const link = 'kinolune://search?q=orbit';
        var kept = via == 'take' ? [link] : <String>[];
        final messenger = t.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method != 'take') return null;
          final out = kept;
          kept = [];
          return out;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        if (via == 'open') {
          // The runner's `open` comes before any Dart handler: the engine
          // keeps it in the channel buffer.
          ui.channelBuffers.push(
            channel.name,
            channel.codec.encodeMethodCall(const MethodCall('open', [link])),
            (_) {},
          );
        }
        await t.pumpWidget(testApp(services, formFactor: FormFactor.phone));
        await settle(t);
        expect(
          find.byKey(const ValueKey('profile-picker-start')),
          findsOneWidget,
        );
        expect(find.byType(SearchScreen), findsNothing);

        await t.tap(find.byKey(const ValueKey('profile-pick-2'))); // Sam
        await settle(t, 12);
        expect(find.byType(AppShell), findsOneWidget);
        expect(_shell(t).section, Section.search);
        final queries = [
          for (final s in t.widgetList<SearchScreen>(find.byType(SearchScreen)))
            s.initialQuery,
        ];
        expect(queries, contains('orbit'));
        expect(AppLinkQueue.instance.pending, isEmpty);
      });
    }

    testWidgets('links reach the shell of the next profile (BUG-271)', (
      t,
    ) async {
      setSurface(t, const Size(1280, 800));
      final prefs = MemoryPreferences()
        ..values[Preferences.onboardingDone] = 'true'
        ..values[Preferences.profilesPickerOnStart] = 'false';
      final services = await demoServices(
        preferences: prefs,
        profiles: FakeProfiles.demo(),
      );
      await t.pumpWidget(testApp(services));
      await settle(t);
      final first = _shell(t);
      final profiles = services.profileControl;
      final sam = profiles.all.firstWhere((p) => p.name == 'Sam');
      await profiles.switchTo(sam);
      await settle(t);
      expect(first.mounted, isFalse);

      Object? reply;
      await t.binding.defaultBinaryMessenger.handlePlatformMessage(
        'app.kinolune/links',
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('open', ['kinolune://search?q=orbit']),
        ),
        (data) {
          if (data == null) return;
          reply = const StandardMethodCodec().decodeEnvelope(data);
        },
      );
      expect(reply, isTrue);
      await settle(t);
      expect(_shell(t).section, Section.search);
      expect(
        find.byWidgetPredicate(
          (w) => w is SearchScreen && w.initialQuery == 'orbit',
          skipOffstage: false,
        ),
        findsOneWidget,
      );
    });

    testWidgets('links during the first-run setup open after it', (t) async {
      setSurface(t, const Size(1280, 900));
      final services = await demoServices(
        empty: true,
        preferences: MemoryPreferences(),
      );
      expect(services.onboardingPending, isTrue);
      // A first-start argument and an Android intent during the setup.
      LaunchLinks.reset(initial: ['kinolune://search?q=orbit']);
      await t.pumpWidget(testApp(services));
      await settle(t);
      expect(find.byType(OnboardingScreen), findsOneWidget);
      AppLinkQueue.instance.add(const SearchLink('second'));
      await settle(t);
      expect(AppLinkQueue.instance.pending, hasLength(2));
      expect(_fileWaits, findsNothing);

      await t.tap(find.byKey(const ValueKey('onboarding-next')));
      await settle(t, 6);
      await t.tap(find.byKey(const ValueKey('onboarding-skip')));
      await settle(t);
      expect(find.byType(OnboardingScreen), findsNothing);
      expect(_shell(t).section, Section.search);
      final queries = [
        for (final s in t.widgetList<SearchScreen>(find.byType(SearchScreen)))
          s.initialQuery,
      ];
      // Both were taken in order (the first-start argument, then the
      // intent); each search opens over the section's root, so the last one
      // stays on screen.
      expect(queries, contains('second'));
      expect(AppLinkQueue.instance.pending, isEmpty);
    });

    testWidgets('a file opened during the first setup is not silent '
        '(BUG-733)', (t) async {
      setSurface(t, const Size(1280, 900));
      const channel = MethodChannel('app.kinolune/links');
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => call.method == 'take' ? ['/elsewhere/film.mkv'] : null,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final services = await demoServices(
        empty: true,
        preferences: MemoryPreferences(),
      );
      await t.pumpWidget(testApp(services));
      await settle(t);
      expect(find.byType(OnboardingScreen), findsOneWidget);
      expect(_fileWaits, findsOneWidget);
      expect(AppLinkQueue.instance.pending.single, isA<FileLink>());

      // The film would need a player: who takes it after the setup is enough.
      AppLinkQueue.instance.reset();
      final taken = <AppLink>[];
      AppLinkQueue.instance
        ..attach((l) async {
          taken.add(l);
          return true;
        })
        ..add(const FileLink('/elsewhere/film.mkv'));
      await settle(t);
      expect(taken.single, isA<FileLink>());
      expect(_fileWaits, findsNothing);
    });
  });
}
