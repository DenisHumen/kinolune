// SPDX-License-Identifier: MPL-2.0
//
// BUG-345: a person has Kinolune+ when this device's store says so or when
// the signed-in account has it (a gift, the web, another device). Checked on
// everything that asks the app: our relay, its choice in the settings of a
// server, achievements.
//   flutter test test/plus_of_account_test.dart

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/account_backend.dart';
import 'package:kinolune/account/account_controller.dart';
import 'package:kinolune/achievements/achievements_controller.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/plus/plus_availability.dart';
import 'package:kinolune/plus/plus_entitlements.dart';
import 'package:kinolune/plus/plus_store.dart';
import 'package:kinolune/screens/server_remote_section.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/sources/plus_relay.dart';
import 'package:kinolune/sources/remote_access.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/widgets/kinolune_plus.dart';
import 'package:kinolune/widgets/settings_tiles.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_purchases/pa_purchases.dart';

import 'support/fake_device_keys.dart';
import 'support/test_app.dart';

const _url = 'https://api.example.test/';

/// The account backend in memory: no request leaves the test.
class _Backend extends HttpAccountBackend {
  _Backend() : super(Uri.parse(_url));

  AccountSubscription sub = AccountSubscription.none;
  AccountBan? ban;
  bool offline = false;

  /// Audiences of the service tokens asked for.
  final asked = <String>[];

  void _reach() {
    if (offline) throw const AccountException('network');
  }

  @override
  Future<AccountSession> signInWithIdToken(
    AccountProvider p,
    String idToken, {
    String? nonce,
  }) async => AccountSession(token: 't', account: await account('t'));

  @override
  Future<CloudAccount> account(String token) async {
    _reach();
    return CloudAccount(id: 'acc-1', provider: AccountProvider.apple, ban: ban);
  }

  @override
  Future<AccountSubscription> subscription(
    String token, {
    RequestProver? prove,
  }) async {
    _reach();
    return sub;
  }

  @override
  Future<RegisteredDevice> registerDevice(
    String token, {
    required String publicKey,
    String? platform,
    required RequestProver prove,
  }) async => const RegisteredDevice(id: 'dev-1', thumbprint: 'thumb-pub-1');

  @override
  Future<ServiceToken> serviceToken(
    String token, {
    required String audience,
    required RequestProver prove,
  }) async {
    asked.add(audience);
    _reach();
    return ServiceToken(
      token: 'service',
      audience: audience,
      expiresAtMs: 4102444800000,
    );
  }

  @override
  Future<void> signOut(String token) async {}
}

class _RelayLink implements CoreRemoteAccessLink {
  int grants = 0;

  /// The node of the server when it is on our relay.
  String? plusNode;
  bool unreachable = false;

  @override
  void Function()? onPlusServer;

  @override
  Future<PlusRelayGrant> grantPlusRelay({
    required Uri baseUrl,
    required String accountId,
    required String serviceToken,
  }) async {
    grants++;
    if (unreachable) throw const PlusRelayException('unreachable');
    return const PlusRelayGrant(device: 'aa', servers: 1);
  }

  @override
  Future<RemoteAccessState> state(String sourceId) async => RemoteAccessState(
    enabled: true,
    nodeId: plusNode ?? 'n',
    serverRelayMode: plusNode == null ? null : 'kinolune-plus',
  );

  @override
  Future<RemoteAccessState> check(String sourceId) => state(sourceId);

  @override
  Future<int> endPlusRelay() async => 0;

  @override
  Future<ServerRemote?> server(String sourceId) async => null;

  @override
  Object? noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  setUpAll(loadAppFonts);

  final original = plusAvailability;
  late DateTime now;
  late _Backend backend;
  late MemorySecureStore store;
  late AccountController account;
  late _RelayLink link;
  late PlusRelayController relay;
  late AchievementsController achievements;

  AccountController controller() => AccountController(
    backend: backend,
    store: store,
    entitlements: MemoryEntitlements(nowMs: () => now.millisecondsSinceEpoch),
    deviceKeys: FakeDeviceKeys(),
    nowMs: () => now.millisecondsSinceEpoch,
  );

  void use(AccountController c) {
    account = c;
    plusEntitlements.followAccount(c, c.allows);
    relay = PlusRelayController.forAccount(link, c);
  }

  setUp(() {
    now = DateTime.utc(2026, 12, 25);
    backend = _Backend();
    store = MemorySecureStore();
    link = _RelayLink();
    // Sales are stopped: what shows is only what the person has.
    plusAvailability = PlusAvailability(
      mode: PlusMode.sandbox,
      accountUrl: _url,
    );
    use(controller());
    achievements = AchievementsController(
      library: FakeLibrary(),
      preferences: MemoryPreferences()
        ..values[Preferences.experimentalAchievements] = 'true',
      language: () => 'en',
      kid: () => false,
      gap: Duration.zero,
    );
  });

  tearDown(() async {
    achievements.dispose();
    plusAvailability = original;
    await debugResetPlusStore();
  });

  AccountSubscription gift({List<String> services = const []}) =>
      AccountSubscription(
        status: SubscriptionStatus.active,
        plan: 'plus',
        expiresAtMs: now.add(const Duration(days: 30)).millisecondsSinceEpoch,
        services: services,
      );

  Future<void> signIn(WidgetTester t) async {
    expect(
      await account.signInWithIdToken(AccountProvider.apple, 'id-token'),
      isTrue,
    );
    await settle(t);
  }

  /// Achievements run and the section of a server is open.
  Future<void> open(WidgetTester t) async {
    setSurface(t, const Size(1280, 900));
    await achievements.start();
    await t.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: kLocalizationsDelegates,
        home: Scaffold(
          body: ListView(
            children: [ServerRemoteSection(link: link, sourceId: '7')],
          ),
        ),
      ),
    );
    await settle(t);
  }

  bool relayOffered(WidgetTester t) => t
      .widget<SettingsChoiceTile<RemoteRelay>>(
        find.byKey(const ValueKey('server-remote-relay')),
      )
      .options
      .contains(RemoteRelay.plus);

  /// The open section and achievements, without anything reopened.
  void expectShown(WidgetTester t, {required bool plus}) {
    expect(relayOffered(t), plus);
    expect(
      achievements.view,
      plus ? AchievementsView.full : AchievementsView.none,
    );
  }

  /// Whether a grant for the relay goes out now.
  Future<bool> relayGranted() async {
    final before = link.grants;
    await relay.grantNow(force: true);
    return link.grants > before;
  }

  testWidgets('a gifted account without a store has everything', (t) async {
    await open(t);
    expectShown(t, plus: false);
    expect(await relayGranted(), isFalse);

    var told = 0;
    achievements.addListener(() => told++);
    backend.sub = gift();
    await signIn(t);
    expect(plusEntitlements.value.source, PlusGrantSource.none);
    expect(told, isPositive);
    expectShown(t, plus: true);
    expect(await relayGranted(), isTrue);
    // SUB-014: metadata only when the backend has a provider to ask.
    for (final f in kPlusFeatures) {
      expect(kinolunePlusAllows(f), f != 'provider_quota', reason: f);
    }
    backend.sub = gift(services: ['provider_quota']);
    await account.refresh();
    for (final f in kPlusFeatures) {
      expect(kinolunePlusAllows(f), isTrue, reason: f);
    }
  });

  testWidgets('a store without an account: shown, but the relay needs an '
      'account', (t) async {
    await open(t);
    plusEntitlements.applyStore(
      const PlusStatus(active: true, productId: 'plus_annual'),
    );
    await settle(t);
    expectShown(t, plus: true);
    expect(await relayGranted(), isFalse);
    expect(backend.asked, isEmpty);
    // The store's subscription is over.
    plusEntitlements.applyStore(PlusStatus.none);
    await settle(t);
    expectShown(t, plus: false);
  });

  testWidgets('a store purchase counts next to an account without one', (
    t,
  ) async {
    await open(t);
    plusEntitlements.applyStore(
      const PlusStatus(active: true, productId: 'plus_annual'),
    );
    await signIn(t);
    expectShown(t, plus: true);
    await account.signOut();
    await settle(t);
    expectShown(t, plus: true);
  });

  testWidgets('an ended subscription takes everything away', (t) async {
    backend.sub = gift();
    await open(t);
    await signIn(t);
    expectShown(t, plus: true);
    // The read-only month of the cloud is for the cloud only.
    backend.sub = const AccountSubscription(cloudReadOnly: true);
    await account.refresh();
    await settle(t);
    expect(account.cloudAllowed, isTrue);
    expectShown(t, plus: false);
    expect(await relayGranted(), isFalse);
  });

  testWidgets('a sign-out takes everything away', (t) async {
    backend.sub = gift();
    await open(t);
    await signIn(t);
    expectShown(t, plus: true);
    await account.signOut();
    await settle(t);
    expect(account.cloudAllowed, isFalse);
    expectShown(t, plus: false);
    expect(await relayGranted(), isFalse);
  });

  testWidgets('a ban takes everything away, and nothing is asked of the relay '
      'even with a store purchase', (t) async {
    backend.sub = gift();
    await open(t);
    await signIn(t);
    backend.ban = const AccountBan(reason: 'abuse');
    await account.refresh();
    await settle(t);
    expect(account.cloudAllowed, isFalse);
    expectShown(t, plus: false);
    expect(await relayGranted(), isFalse);
    plusEntitlements.applyStore(
      const PlusStatus(active: true, productId: 'plus_annual'),
    );
    expect(await relayGranted(), isFalse);
    expect(backend.asked, isEmpty);
  });

  testWidgets('offline after a restart it works until the known end', (
    t,
  ) async {
    backend.sub = gift();
    await signIn(t);
    backend.offline = true;
    use(controller());
    await account.restore();
    expect(account.offline, isTrue);
    await open(t);
    expect(account.cloudAllowed, isTrue);
    expectShown(t, plus: true);
    // It tries; only the network is missing.
    expect(await relayGranted(), isFalse);
    expect(relay.blocked, 'network');
    backend.offline = false;
    expect(await relayGranted(), isTrue);

    backend.offline = true;
    now = now.add(const Duration(days: 31));
    await account.refresh();
    await settle(t);
    expect(account.cloudAllowed, isFalse);
    expectShown(t, plus: false);
    expect(await relayGranted(), isFalse);
    // It asks again until it is answered (BUG-727), and a few times more
    // whether it was renewed (BUG-801).
    backend.offline = false;
    await account.refresh();
    await account.signOut();
  });

  testWidgets('BUG-790: a server that came later and a network that is back '
      'bring a grant', (t) async {
    backend.sub = gift();
    await signIn(t);
    final sources = ValueNotifier<List<ManagedSource>>(const []);
    late void Function(List<ConnectivityResult>) network;
    final c = watchPlusRelay(
      link,
      account,
      sources: () => sources.value,
      sourcesChanged: sources,
      connectivity: (report) => network = report,
    );
    await settle(t);
    expect(link.grants, 1);
    List<ManagedSource> server() => [
      const ManagedSource(
        id: '7',
        type: SourceType.kinolune,
        name: 'Home',
        address: 'https://nas.local:8487',
      ),
    ];
    // Not seen at home yet, then on our relay, then read once more.
    sources.value = server();
    await settle(t);
    expect(link.grants, 1);
    link.plusNode = 'n1';
    sources.value = server();
    await settle(t);
    expect(link.grants, 2);
    sources.value = server();
    await settle(t);
    expect(link.grants, 2);

    link
      ..plusNode = 'n2'
      ..unreachable = true;
    sources.value = server();
    await settle(t);
    expect(link.grants, 3);
    link.unreachable = false;
    network(const [ConnectivityResult.none]);
    await settle(t);
    expect(link.grants, 3);
    network(const [ConnectivityResult.mobile]);
    await settle(t);
    expect(link.grants, 4);
    c.dispose();
  });

  test('a build where Kinolune+ does not work gives nothing', () async {
    backend.sub = gift();
    await account.signInWithIdToken(AccountProvider.apple, 'id-token');
    expect(kinolunePlusAllows('achievements'), isTrue);
    plusAvailability = PlusAvailability(mode: PlusMode.sandbox, accountUrl: '');
    expect(kinolunePlusAllows('achievements'), isFalse);
  });

  test('only the account followed last counts', () async {
    backend.sub = gift();
    await account.signInWithIdToken(AccountProvider.apple, 'id-token');
    expect(plusEntitlements.allows('remote_relay'), isTrue);
    use(controller());
    expect(plusEntitlements.allows('remote_relay'), isFalse);
  });

  test("the app's own account is followed", () async {
    plusEntitlements.unfollowAccount();
    final shared = sharedAccountController(MemorySecureStore());
    var told = 0;
    void count() => told++;
    plusEntitlements.addListener(count);
    addTearDown(() => plusEntitlements.removeListener(count));
    // Any change of the account is heard.
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    shared.notifyListeners();
    expect(told, 1);
  });
}
