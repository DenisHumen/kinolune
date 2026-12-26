// SPDX-License-Identifier: MPL-2.0
//
// SRV-029 (ADR-0262): what the app says when somebody away from home wants
// to watch something from the own server. Only when they surely are away and
// no way answers; what is true in each state; never at home, never in a
// kid's profile, never by itself. The window on phone, desktop and TV, in
// ru, en and uk.

import 'dart:async';
import 'dart:io' show InternetAddress;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/flavor.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/integration/player.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/plus/plus_availability.dart';
import 'package:kinolune/plus/plus_entitlements.dart';
import 'package:kinolune/plus/plus_store.dart';
import 'package:kinolune/screens/away_offer.dart';
import 'package:kinolune/screens/playback.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/availability.dart';
import 'package:kinolune/sources/away_access.dart';
import 'package:kinolune/sources/home_memory.dart';
import 'package:kinolune/sources/plus_relay.dart' show relayRuns;
import 'package:kinolune/sources/remote_access.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/widgets/form_window.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_remote_access.dart';
import 'support/test_app.dart';

const _address = 'https://192.168.1.50:8487';

DeviceNetwork _net(
  List<ConnectivityResult> links, [
  List<String> own = const [],
]) => (links: links, own: [for (final a in own) InternetAddress(a)]);

const _mobile = [ConnectivityResult.mobile];
const _wifi = [ConnectivityResult.wifi];

const _waiting = RemoteAccessState(
  enabled: true,
  automatic: true,
  relay: RemoteRelay.plus,
  nodeId: 'n',
  problem: RemoteProblem.plusInactive,
);

const _film = LibraryItem(
  id: 'film-1',
  kind: ItemKind.movie,
  title: 'Film',
  filePath: '$_address/Movies/Film.mkv',
  streamUri: 'http://127.0.0.1:9/x',
);

void main() {
  setUpAll(loadAppFonts);

  group('surely away', () {
    bool away(
      DeviceNetwork n, {
      String address = _address,
      bool seen = false,
      Set<String> home = const {'192.168.1'},
    }) =>
        surelyAway(network: n, address: address, familySeen: seen, home: home);

    test('mobile data alone', () {
      expect(away(_net(_mobile)), isTrue);
      expect(away(_net(_mobile), address: 'https://nas.local:8487'), isTrue);
    });

    test('another Wi-Fi: no address of the server\'s network', () {
      expect(away(_net(_wifi, ['10.20.30.4'])), isTrue);
      expect(away(_net(_wifi, ['127.0.0.1', '192.168.0.7'])), isTrue);
    });

    test('in doubt it is not', () {
      // At home, the server is off.
      expect(away(_net(_wifi, ['192.168.1.7'])), isFalse);
      // One of several interfaces is of that network.
      expect(away(_net(_wifi, ['172.20.0.1', '192.168.1.7'])), isFalse);
      // A device of the family is here.
      expect(away(_net(_wifi, ['10.20.30.4']), seen: true), isFalse);
      // Wi-Fi beside mobile data counts as Wi-Fi.
      expect(away(_net([..._mobile, ..._wifi], ['192.168.1.7'])), isFalse);
      expect(away(_net([..._mobile, ConnectivityResult.vpn])), isFalse);
      expect(away(_net(const [ConnectivityResult.none])), isFalse);
      expect(away(_net(const [])), isFalse);
      expect(away(_net(_wifi)), isFalse);
      // The server is behind a second router: it answered from here before.
      expect(
        away(_net(_wifi, ['192.168.0.7']), home: {'192.168.1', '192.168.0'}),
        isFalse,
      );
      // Never seen at home by this device: it cannot know.
      expect(away(_net(_wifi, ['192.168.0.7']), home: {}), isFalse);
      for (final address in [
        'https://nas.local:8487',
        'https://203.0.113.4:8487',
        'https://127.0.0.1:8487',
        '',
      ]) {
        expect(
          away(_net(_wifi, ['10.20.30.4']), address: address),
          isFalse,
          reason: address,
        );
      }
    });
  });

  group('the memory of home', () {
    test('networks and silence are kept over restarts', () async {
      final prefs = MemoryPreferences();
      final first = HomeMemory(prefs);
      final home = _net(_wifi, ['192.168.0.7', '127.0.0.1']);
      // Silent before anything is known about home: says nothing.
      await first.silent('1', home);
      expect(await first.silentAtHome('1'), isFalse);
      await first.answered('1', home, lan: true);
      await first.answered('1', _net(_wifi, ['192.168.1.9']), lan: true);
      // Through our relay from a hotel: not a home.
      await first.answered('1', _net(_wifi, ['10.1.2.3']), lan: false);
      expect(await HomeMemory(prefs).networks('1'), {'192.168.0', '192.168.1'});
      // It fell silent on the way out: not at home, no word about it.
      await first.silent('1', _net(_mobile));
      await first.silent('1', _net(_wifi, ['10.1.2.3']));
      expect(await first.silentAtHome('1'), isFalse);
      await first.silent('1', home);
      expect(await HomeMemory(prefs).silentAtHome('1'), isTrue);
      await first.answered('1', _net(_mobile), lan: false);
      expect(await HomeMemory(prefs).silentAtHome('1'), isFalse);
      expect(await first.networks('2'), isEmpty);
    });
  });

  group('what is true', () {
    AwayOffer offer({
      RemoteAccessState state = _waiting,
      bool supervised = false,
      bool backend = true,
      bool subscribed = false,
      bool relayRuns = true,
      bool store = false,
      bool selling = false,
    }) => awayOffer(
      state: state,
      supervised: supervised,
      backend: backend,
      subscribed: subscribed,
      relayRuns: relayRuns,
      store: store,
      selling: selling,
    );
    RemoteAccessState problem(RemoteProblem? p) =>
        RemoteAccessState(enabled: true, relay: RemoteRelay.plus, problem: p);

    test('without Kinolune+', () {
      expect(offer(relayRuns: false), AwayOffer.soon);
      expect(offer(relayRuns: false, selling: true), AwayOffer.soon);
      expect(offer(), AwayOffer.gift);
      expect(offer(selling: true), AwayOffer.buy);
      // A store build: its own purchase, or no word about paying.
      expect(offer(store: true), AwayOffer.neutral);
      expect(offer(store: true, relayRuns: false), AwayOffer.neutral);
      expect(offer(store: true, selling: true), AwayOffer.buy);
    });

    test('with Kinolune+ nothing is sold', () {
      for (final store in [false, true]) {
        for (final (p, relay, want) in [
          (RemoteProblem.waiting, true, AwayOffer.openAtHome),
          (RemoteProblem.notLearned, true, AwayOffer.openAtHome),
          (RemoteProblem.waiting, false, AwayOffer.relayNotReady),
          (RemoteProblem.relayLimitReached, true, AwayOffer.usedUp),
          (RemoteProblem.relayFull, true, AwayOffer.usedUp),
          // The server itself is silent.
          (RemoteProblem.unreachable, true, AwayOffer.none),
        ]) {
          expect(
            offer(
              state: problem(p),
              subscribed: true,
              relayRuns: relay,
              store: store,
              selling: true,
            ),
            want,
            reason: '$p, relay $relay',
          );
        }
      }
    });

    test('nothing of its own', () {
      expect(offer(supervised: true), AwayOffer.none);
      expect(offer(backend: false), AwayOffer.none);
      // The person switched it off or has a way of their own.
      expect(offer(state: problem(RemoteProblem.off)), AwayOffer.none);
      expect(offer(state: problem(RemoteProblem.serverOff)), AwayOffer.none);
      expect(
        offer(state: const RemoteAccessState(relay: RemoteRelay.plus)),
        AwayOffer.none,
      );
      for (final relay in [
        RemoteRelay.none,
        RemoteRelay.builtin,
        RemoteRelay.custom,
      ]) {
        expect(
          offer(
            state: RemoteAccessState(
              enabled: true,
              relay: relay,
              problem: RemoteProblem.unreachable,
            ),
          ),
          AwayOffer.none,
        );
      }
    });
  });

  group('the window', () {
    const sizes = {
      FormFactor.phone: Size(390, 844),
      FormFactor.desktop: Size(1280, 900),
      FormFactor.tv: Size(960, 540),
    };
    for (final form in FormFactor.values) {
      for (final lang in ['ru', 'en', 'uk']) {
        testWidgets('${form.name} $lang: every state', (t) async {
          final l = lookupAppLocalizations(Locale(lang));
          setSurface(t, sizes[form]!, dpr: form == FormFactor.desktop ? 1 : 2);
          for (final (offer, body, key, privacy) in [
            (
              AwayOffer.openAtHome,
              l.serverRemoteProblemWaiting,
              'away-retry',
              false,
            ),
            (
              AwayOffer.relayNotReady,
              l.serverRemoteProblemNotReady,
              'away-retry',
              false,
            ),
            (
              AwayOffer.usedUp,
              relayReasonText(l, RelayRefusalReason.limitReached),
              'away-retry',
              false,
            ),
            (AwayOffer.soon, l.serverAwaySoon, 'away-ok', true),
            (AwayOffer.gift, l.serverAwayOffer, 'away-gift', true),
            (AwayOffer.neutral, l.serverAwayNeutral, 'away-ok', false),
          ]) {
            await t.pumpWidget(
              FormFactorScope(
                formFactor: form,
                child: MaterialApp(
                  key: ValueKey(offer),
                  locale: Locale(lang),
                  supportedLocales: AppLocalizations.supportedLocales,
                  localizationsDelegates: kLocalizationsDelegates,
                  home: Builder(
                    builder: (context) => Scaffold(
                      body: TextButton(
                        onPressed: () => showKForm<bool>(
                          context: context,
                          maxWidth: 480,
                          builder: (_) => AwayOfferWindow(offer: offer),
                        ),
                        child: const Text('open'),
                      ),
                    ),
                  ),
                ),
              ),
            );
            await t.tap(find.text('open'));
            await settle(t);
            expect(find.text(l.serverAwayTitle), findsOneWidget);
            expect(find.text(body), findsOneWidget, reason: offer.name);
            expect(find.byKey(ValueKey(key)), findsOneWidget);
            // The small print is there exactly where our servers are named.
            expect(
              find.text(l.serverRemotePrivacy),
              privacy ? findsOneWidget : findsNothing,
              reason: offer.name,
            );
            expect(
              find.text(l.serverAwayOnceHome),
              offer == AwayOffer.gift ? findsOneWidget : findsNothing,
            );
            if (offer == AwayOffer.neutral) {
              expect(find.textContaining('Kinolune+'), findsNothing);
            }
            expect(t.takeException(), isNull, reason: offer.name);
          }
        });
      }
    }
  });

  group('«Смотреть»', () {
    late FakeRemoteAccess remote;
    late FakeAvailability availability;
    late AppServices services;
    final plus = plusAvailability;
    final network = readDeviceNetwork;

    setUp(() {
      plusAvailability = PlusAvailability(
        mode: PlusMode.sandbox,
        accountUrl: 'https://api.example.test',
      );
      readDeviceNetwork = () async => _net(_mobile);
    });
    tearDown(() {
      plusAvailability = plus;
      readDeviceNetwork = network;
      plusEntitlements.clear();
      relayRuns.value = null;
    });

    Future<BuildContext> open(
      WidgetTester t, {
      Availability status = Availability.unavailable,
      bool kid = false,
    }) async {
      final lib = FakeLibrary(scanStepDelay: Duration.zero);
      final manager = FakeSourceManager(lib);
      final source = await manager.create(
        const SourceDraft(
          type: SourceType.kinolune,
          name: 'Home',
          address: _address,
          username: 'Alex',
        ),
      );
      final prefs = MemoryPreferences();
      await prefs.write(Preferences.onboardingDone, 'true');
      if (kid) await prefs.write(Preferences.profilesPickerOnStart, 'false');
      remote = FakeRemoteAccess(_waiting);
      availability = FakeAvailability([
        TargetAvailability(
          id: 'source:${source.id}',
          kind: 'kinolune',
          name: 'Home',
          status: status,
        ),
      ]);
      services = await demoServices(
        library: lib,
        preferences: prefs,
        sourceManager: (_) => manager,
        availability: availability,
        profiles: kid ? FakeProfiles.demo(kidActive: true) : null,
      );
      services.remoteAccess = remote;
      setSurface(t, const Size(390, 844));
      await t.pumpWidget(testApp(services, formFactor: FormFactor.phone));
      await settle(t);
      return t.element(find.byType(AppShell));
    }

    Finder window(AwayOffer o) => find.byKey(ValueKey('away-offer-${o.name}'));

    testWidgets('away without Kinolune+: said, the player stays closed', (
      t,
    ) async {
      final at = await open(t);
      // Nothing by itself.
      expect(find.byType(AwayOfferWindow), findsNothing);
      unawaited(playVideo(at, _film));
      await settle(t, 8);
      // A build of a store without a purchase says nothing about paying.
      expect(
        window(AppFlavor.isFull ? AwayOffer.soon : AwayOffer.neutral),
        findsOneWidget,
      );
      await t.tap(find.byKey(const ValueKey('away-ok')));
      await settle(t);
      expect(find.byType(AwayOfferWindow), findsNothing);
      expect(find.byType(PlayerScreen), findsNothing);
      expect(remote.checks, 1);
    });

    testWidgets('with Kinolune+ «Повторить» asks again and plays', (t) async {
      final at = await open(t);
      plusEntitlements.value = const PlusGrant(
        source: PlusGrantSource.backend,
        features: {'remote_relay'},
      );
      relayRuns.value = true;
      remote.current = const RemoteAccessState(
        enabled: true,
        relay: RemoteRelay.plus,
        problem: RemoteProblem.waiting,
      );
      unawaited(playVideo(at, _film));
      await settle(t, 8);
      expect(window(AwayOffer.openAtHome), findsOneWidget);
      remote.current = const RemoteAccessState(
        enabled: true,
        relay: RemoteRelay.plus,
        route: RemoteRoute.ourRelay,
        relayed: true,
      );
      await t.tap(find.byKey(const ValueKey('away-retry')));
      await settle(t, 8);
      expect(find.byType(AwayOfferWindow), findsNothing);
      expect(find.byType(PlayerScreen), findsOneWidget);
      expect(availability.retried, hasLength(1));
      await t.pumpWidget(const SizedBox());
      await settle(t);
    });

    testWidgets('no offer: the server was silent at home already', (t) async {
      final at = await open(t);
      final id = services.managedSources
          .firstWhere((m) => m.type == SourceType.kinolune)
          .id;
      final home = _net(_wifi, ['192.168.1.7']);
      await services.homeMemory.answered(id, home, lan: true);
      await services.homeMemory.silent(id, home);
      unawaited(playVideo(at, _film));
      await settle(t, 8);
      expect(find.byType(AwayOfferWindow), findsNothing);
      expect(find.byType(PlayerScreen), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await settle(t);
    });

    for (final (what, status, kid, home) in [
      ('the server answers', Availability.available, false, false),
      ('at home', Availability.unavailable, false, true),
      ('a kid', Availability.unavailable, true, false),
      ('no network at all', Availability.noNetwork, false, false),
    ]) {
      testWidgets('no offer: $what', (t) async {
        if (home) {
          readDeviceNetwork = () async => _net(_wifi, ['192.168.1.7']);
        }
        final at = await open(t, status: status, kid: kid);
        unawaited(playVideo(at, _film));
        await settle(t, 8);
        expect(find.byType(AwayOfferWindow), findsNothing);
        expect(remote.checks, 0);
        expect(find.byType(PlayerScreen), findsOneWidget);
        await t.pumpWidget(const SizedBox());
        await settle(t);
      });
    }
  });
}
