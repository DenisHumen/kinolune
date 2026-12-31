// SPDX-License-Identifier: MPL-2.0
//
// SUB-014: metadata through Kinolune+ — who may turn it on, when the core
// gets a token, and the sentence in Settings.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/account_backend.dart';
import 'package:kinolune/account/account_controller.dart';
import 'package:kinolune/account/device_keys.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/flavor.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/plus/provider_proxy.dart';
import 'package:kinolune/plus/provider_proxy_tile.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/subtitles/opensubtitles_section.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_account_backend.dart';
import 'support/fake_device_keys.dart';
import 'support/test_app.dart';

class _Core implements ProviderProxyLink {
  final sets = <bool>[];
  Future<ProviderProxyAccess?> Function(bool)? access;
  ProviderProxyStatus now = const ProviderProxyStatus();

  @override
  Future<void> connect(
    Future<ProviderProxyAccess?> Function(bool) access,
  ) async => this.access = access;

  @override
  void set({required bool enabled}) => sets.add(enabled);

  @override
  ProviderProxyStatus status() => now;
}

class _NoKeys extends FakeLibrary {
  @override
  bool get openSubtitlesHasProjectKey => false;
}

class _Account extends ChangeNotifier {
  void changed() => notifyListeners();
}

void main() {
  late _Core core;
  late MemoryPreferences preferences;
  late _Account account;
  String? id;
  late bool plus;
  late bool given;
  late int dropped;
  late int turnedOn;
  Object? fail;

  setUp(() {
    core = _Core();
    preferences = MemoryPreferences();
    account = _Account();
    id = 'acc';
    plus = true;
    given = true;
    dropped = 0;
    turnedOn = 0;
    fail = null;
  });

  ProviderProxyController controller() => ProviderProxyController(
    link: core,
    preferences: preferences,
    accountId: () => id,
    token: () async {
      if (fail case final Object e) throw e;
      return 'tok';
    },
    dropToken: () => dropped++,
    baseUrl: () => Uri.parse('https://api.example.test/'),
    allowed: () => plus && given,
    plus: () => plus,
    account: account,
    onTurnedOn: () => turnedOn++,
  );

  test('off until the user turns it on, and then remembered', () async {
    final c = controller();
    await c.start();
    expect(c.enabled, isFalse);
    expect(core.sets, [false]);
    expect(await core.access!(false), isNull, reason: 'no token while off');
    await c.setEnabled(true);
    expect(core.sets, [false, true]);
    final a = await core.access!(false);
    expect((a?.accountId, a?.token), ('acc', 'tok'));
    c.dispose();

    core = _Core();
    final again = controller();
    await again.start();
    expect(again.enabled, isTrue);
    expect(core.sets, [true]);
    await again.setEnabled(false);
    expect(preferences.values, isEmpty);
  });

  test('without an account or Kinolune+ nothing is given out', () async {
    final c = controller();
    await c.start();
    await c.setEnabled(true);
    plus = false;
    account.changed();
    expect(c.offered, isFalse);
    expect(core.sets.last, isFalse);
    expect(await core.access!(false), isNull);
    // Bought again: the choice of the user still stands.
    plus = true;
    account.changed();
    expect(core.sets.last, isTrue);
    id = null;
    account.changed();
    expect(core.sets.last, isFalse);
    expect(await core.access!(false), isNull);
    // Another account is told to the core, which forgets the old token.
    id = 'one';
    account.changed();
    final before = core.sets.length;
    id = 'two';
    account.changed();
    expect(core.sets.length, before + 1);
    // What changes nothing here does not disturb it.
    account.changed();
    expect(core.sets.length, before + 1);
  });

  test('a refused token is dropped, a refused account is nobody', () async {
    final c = controller();
    await c.start();
    await c.setEnabled(true);
    await core.access!(true);
    expect(dropped, 1);
    fail = const AccountException('plus_required');
    expect(await core.access!(false), isNull);
    // A locked phone, a silent key store (BUG-259), anything: an error here
    // would end the metadata run of the core.
    for (final e in [
      const DeviceKeyException('locked'),
      const DeviceKeyException('timeout'),
      StateError('x'),
    ]) {
      fail = e;
      expect(await core.access!(false), isNull);
    }
    fail = null;
    expect(await core.access!(false), isNotNull);
  });

  test('what waits for metadata is asked for when it turns on', () async {
    final c = controller();
    await c.start();
    expect(turnedOn, 0);
    await c.setEnabled(true);
    expect(turnedOn, 1);
    account.changed();
    expect(turnedOn, 1, reason: 'it was on');
    await c.setEnabled(false);
    expect(turnedOn, 1);
    await c.setEnabled(true);
    expect(turnedOn, 2);
    c.dispose();

    // The next start: the app asks by itself, unless the account comes
    // later than that.
    final next = controller();
    await next.start();
    expect(turnedOn, 2);
    next.dispose();
    id = null;
    final late = controller();
    await late.start();
    expect(turnedOn, 2);
    id = 'acc';
    account.changed();
    expect(turnedOn, 3);
  });

  // UI-076 opens the services after the first screen: ours must be there
  // before the scan that asks for the metadata of new titles.
  test('it starts before the first scan', () {
    final source = File('lib/start/join_services.dart').readAsStringSync();
    final start = source.indexOf('startProviderProxy(services)');
    expect(start, isNonNegative);
    expect(source.indexOf('services.initRest)'), greaterThan(start));
  });

  // The app's own wiring, with nothing bought in a store of this device: a
  // gift, a purchase on the web or on another device comes with the account.
  group('with the account of the app', () {
    late FakeAccountServer server;
    late MemorySecureStore store;

    setUp(() async {
      // The widget tests below forbid HTTP, loopback too.
      HttpOverrides.global = null;
      server = await FakeAccountServer.start();
      server.pendingPolls = 0;
      store = MemorySecureStore();
    });
    tearDown(() => server.close());

    AccountController accountController() => AccountController(
      backend: HttpAccountBackend(server.baseUrl),
      store: store,
      entitlements: MemoryEntitlements(),
      deviceKeys: FakeDeviceKeys(),
      platform: 'windows',
    );

    test('a subscription of the account turns it on', () async {
      final a = accountController();
      final c = ProviderProxyController.forAccount(core, preferences, a);
      await c.start();
      await c.setEnabled(true);
      expect(c.offered, isFalse);

      server.entitlement = {'plan': 'plus'};
      expect(await a.signIn(AccountProvider.google, (_) async => true), isTrue);
      expect(c.offered, isTrue);
      expect(core.sets.last, isTrue);
      final access = await core.access!(false);
      expect(access?.accountId, 'acc-1');
      expect(server.serviceTokens[access?.token], 'proxy');

      // The next start knows it before the backend is asked.
      final url = server.baseUrl;
      await server.close();
      final offline = AccountController(
        backend: HttpAccountBackend(url),
        store: store,
        entitlements: MemoryEntitlements(),
      );
      await offline.restore();
      expect(offline.offline, isTrue);
      expect(offline.allowedFeatures, contains('provider_quota'));
    });

    test('ended Kinolune+ turns it off', () async {
      final a = accountController();
      server.entitlement = {'plan': 'plus'};
      await a.signIn(AccountProvider.google, (_) async => true);
      final c = ProviderProxyController.forAccount(core, preferences, a);
      await c.start();
      await c.setEnabled(true);
      expect(core.sets.last, isTrue);
      server.entitlement = {'plan': 'free'};
      await a.refresh();
      expect(c.offered, isFalse);
      expect(core.sets.last, isFalse);
      expect(await core.access!(false), isNull);
    });

    test('a backend without a provider is not offered', () async {
      final a = accountController();
      final c = ProviderProxyController.forAccount(core, preferences, a);
      await c.start();
      await c.setEnabled(true);
      server.entitlement = {'plan': 'plus'};
      server.services = const ['remote_relay', 'cloud_sync', 'push', 'ai'];
      await a.signIn(AccountProvider.google, (_) async => true);
      expect(c.offered, isFalse);
      expect(core.sets, everyElement(isFalse));
      expect(await core.access!(false), isNull);
      expect(server.serviceTokens, isEmpty);
      // The rest of Kinolune+ is there.
      expect(a.allowedFeatures, containsAll(['cloud_sync', 'beta_channel']));

      // A backend that does not say (an earlier one) has none either.
      server.entitlement = {'plan': 'plus', 'services': null};
      await a.refresh();
      expect(c.offered, isFalse);
      expect(c.withdrawn, isTrue);
      expect(a.allowedFeatures, contains('cloud_sync'));

      // The owner turns a provider on: the app learns with the account.
      server.entitlement = {'plan': 'plus'};
      server.services = const ['cloud_sync', 'provider_quota'];
      await a.refresh();
      expect(c.offered, isTrue);
      expect(core.sets.last, isTrue);
    });
  });

  Future<void> show(
    WidgetTester t,
    ProviderProxyController c, [
    Locale locale = const Locale('en'),
  ]) => t.pumpWidget(
    MaterialApp(
      key: ValueKey(locale),
      locale: locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: kLocalizationsDelegates,
      home: Scaffold(body: ProviderProxyTile(controller: c)),
    ),
  );

  testWidgets('the tile says in one sentence how it does', (t) async {
    final c = controller();
    await c.start();
    await show(t, c);
    expect(find.textContaining('without your own keys'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('settings-provider-proxy')));
    await t.pump();
    expect(c.enabled, isTrue);
    expect(find.textContaining('always comes first'), findsOneWidget);

    // The core met trouble: the open page follows.
    core.now = ProviderProxyStatus(
      trouble: ProviderProxyTrouble.quota,
      until: DateTime(2026, 12, 25, 3),
    );
    await t.pump(const Duration(seconds: 5));
    expect(
      find.textContaining('limit is used up until 3:00 AM'),
      findsOneWidget,
    );
    core.now = const ProviderProxyStatus(trouble: ProviderProxyTrouble.down);
    await t.pump(const Duration(seconds: 5));
    expect(find.textContaining('is not answering now'), findsOneWidget);
    await show(t, c, const Locale('ru'));
    await t.pump();
    expect(find.textContaining('сейчас не отвечает'), findsOneWidget);
    await show(t, c, const Locale('uk'));
    await t.pump();
    expect(find.textContaining('зараз не відповідає'), findsOneWidget);
    // Part of it works: it does not say that nothing does.
    for (final (trouble, said) in [
      (
        ProviderProxyTrouble.downloads,
        {
          'en': 'subtitle downloads are used up until 3:00 AM',
          'ru': 'Скачивания субтитров через Kinolune+ на сегодня кончились',
          'uk': 'Завантаження субтитрів через Kinolune+ на сьогодні',
        },
      ),
      (
        ProviderProxyTrouble.partly,
        {
          'en': 'does not give some of the data now',
          'ru': 'Часть данных Kinolune+ сейчас не отдаёт',
          'uk': 'Частину даних Kinolune+ зараз не віддає',
        },
      ),
    ]) {
      core.now = ProviderProxyStatus(
        trouble: trouble,
        until: DateTime(2026, 12, 25, 3),
      );
      for (final MapEntry(key: locale, value: text) in said.entries) {
        await show(t, c, Locale(locale));
        await t.pump();
        expect(find.textContaining(text), findsOneWidget);
      }
    }
  });

  testWidgets('a service that stopped giving it says so', (t) async {
    given = false;
    final c = controller();
    await c.start();
    await show(t, c);
    final tile = find.byKey(const ValueKey('settings-provider-proxy'));
    expect(tile, findsNothing, reason: 'nothing to turn on');

    given = true;
    account.changed();
    await c.setEnabled(true);
    given = false;
    account.changed();
    expect(core.sets.last, isFalse);
    for (final (locale, text) in [
      ('en', 'does not give metadata now'),
      ('ru', 'сейчас не даёт метаданные'),
      ('uk', 'зараз не дає метадані'),
    ]) {
      await show(t, c, Locale(locale));
      await t.pump();
      expect(find.textContaining(text), findsOneWidget);
    }
    // Turned off there, it is gone.
    await t.tap(tile);
    await t.pump();
    expect(c.enabled, isFalse);
    expect(tile, findsNothing);
  });

  // A build without the OpenSubtitles key must not send a subscriber for one.
  testWidgets('no key of OpenSubtitles is asked for while it is on', (t) async {
    setSurface(t, const Size(900, 1400));
    final services = AppServices(
      library: _NoKeys(),
      secureStore: MemorySecureStore(),
    );
    final c = controller();
    await c.start();
    providerProxy = c;
    addTearDown(() => providerProxy = null);
    await t.pumpWidget(
      Services(
        services: services,
        child: MaterialApp(
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: kLocalizationsDelegates,
          home: const Scaffold(
            body: SingleChildScrollView(child: OpenSubtitlesSection()),
          ),
        ),
      ),
    );
    await t.pump();
    final wanted = find.textContaining('This build has no OpenSubtitles key');
    final optional = find.textContaining('Subtitles come through Kinolune+');
    // PKG-013: a store build does not ask even then, SubDL is enough.
    final asks = AppFlavor.isFull ? 1 : 0;
    expect((wanted.evaluate().length, optional.evaluate().length), (asks, 0));
    await c.setEnabled(true);
    await t.pump();
    expect((wanted.evaluate().length, optional.evaluate().length), (0, 1));
    given = false;
    account.changed();
    await t.pump();
    expect((wanted.evaluate().length, optional.evaluate().length), (asks, 0));
  });

  testWidgets('nothing is shown without Kinolune+', (t) async {
    plus = false;
    final c = controller();
    await c.start();
    await show(t, c);
    expect(find.byKey(const ValueKey('settings-provider-proxy')), findsNothing);
    expect(find.textContaining('Kinolune+'), findsNothing);
  });
}
