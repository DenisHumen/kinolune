// SPDX-License-Identifier: MPL-2.0
//
// SUB-010: the account screen with an in-memory fake backend — sign in,
// "signed in as", the subscription status from Entitlements, export, sign
// out, delete with confirmation; the slot in Settings opens it only after
// the launch.
//   flutter test test/account_screen_test.dart

import 'dart:convert';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/account_backend.dart';
import 'package:kinolune/account/account_controller.dart';
import 'package:kinolune/account/account_entry.dart' show openAccount;
import 'package:kinolune/account/account_screen.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/flavor.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/plus/plus_paywall.dart';
import 'package:kinolune/plus/plus_store.dart' show debugPlusBillingFactory;
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/store_payments.dart';
import 'package:kinolune/sync/cloud_sync_controller.dart';
import 'package:kinolune/sync/device_sync.dart';
import 'package:kinolune/widgets/kinolune_plus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_purchases/pa_purchases.dart'
    show FakePurchaseBackend, StoreReceipt;

import 'support/reader_scroll.dart';
import 'support/test_app.dart'
    show demoServices, loadAppFonts, setSurface, settle, testApp;

/// In-memory backend: the browser sign-in completes on the first poll
/// (unless [pending]).
class _Backend implements AccountBackend, SignInProvidersSource {
  @override
  Future<Set<AccountProvider>?> signInProviders() async => {
    AccountProvider.apple,
    AccountProvider.google,
  };

  AccountSubscription sub = AccountSubscription.none;
  final calls = <String>[];
  bool deny = false;

  /// The user has not finished in the browser yet: polls wait.
  bool pending = false;

  /// The confirmation code the start answers with.
  String? userCode;

  static const _plain = CloudAccount(
    id: 'acc-1',
    provider: AccountProvider.apple,
    email: 'hidden@privaterelay.example',
  );
  CloudAccount _account = _plain;

  /// SUB-028: codes the backend knows, and what redeeming gave.
  final gifts = <String, Object>{};

  @override
  Future<BrowserSignIn> startBrowserSignIn(AccountProvider p) async {
    calls.add('start ${p.wire}');
    return BrowserSignIn(
      requestId: 'r',
      url: Uri.parse('https://accounts.example.org/r'),
      interval: pending ? const Duration(seconds: 1) : Duration.zero,
      userCode: userCode,
    );
  }

  @override
  Future<AccountSession?> pollBrowserSignIn(BrowserSignIn r) async {
    if (deny) throw const AccountException('denied');
    if (pending) return null;
    return AccountSession(token: 't', account: _account);
  }

  @override
  Future<AccountSession> signInWithIdToken(
    AccountProvider p,
    String idToken, {
    String? nonce,
  }) async => AccountSession(token: 't', account: _account);

  /// The session is over.
  bool over = false;

  @override
  Future<CloudAccount> account(String token) async =>
      over ? throw const AccountException('unauthorized') : _account;

  @override
  Stream<CloudEvent> syncEvents(
    String serviceToken, {
    String? peer,
    required RequestProver prove,
  }) => const Stream.empty();

  @override
  Future<void> pushTarget(
    String token, {
    required String platform,
    required String pushToken,
    required RequestProver prove,
    bool remove = false,
  }) async {}

  @override
  Future<int> redeemGift(String token, String code) async {
    calls.add('gift $code');
    return switch (gifts[code]) {
      final int until => until,
      final String error => throw AccountException(error),
      _ => throw const AccountException('gift_code_unknown'),
    };
  }

  @override
  Future<AccountSubscription> subscription(
    String token, {
    RequestProver? prove,
  }) async => sub;

  @override
  Future<RegisteredDevice> registerDevice(
    String token, {
    required String publicKey,
    String? platform,
    required RequestProver prove,
  }) async => const RegisteredDevice(id: 'dev-1', thumbprint: 't');

  @override
  Future<PurchaseClaim> claimPurchase(
    String token, {
    required String source,
    required String id,
  }) async => PurchaseClaim(status: claimStatus);

  String claimStatus = 'applied';

  @override
  Future<ServiceToken> serviceToken(
    String token, {
    required String audience,
    required RequestProver prove,
  }) async => throw const AccountException('plus_required');

  @override
  Future<PaidResponse> paidRequest(
    String serviceToken, {
    required String method,
    required String path,
    List<int> body = const [],
    required RequestProver prove,
  }) async => throw const AccountException('not_configured');

  @override
  Future<void> signOut(String token) async => calls.add('signOut');

  bool storeContinues = false;
  bool ended = false;

  @override
  Future<bool> deleteAccount(String token) async {
    calls.add('delete');
    if (ended) throw const AccountException('unauthorized');
    return storeContinues;
  }

  @override
  Future<Uint8List> exportData(String token) async =>
      Uint8List.fromList(utf8.encode('{"account":"acc-1"}'));
}

Widget _app(Widget child, {String locale = 'en'}) => MaterialApp(
  locale: Locale(locale),
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: kLocalizationsDelegates,
  home: child,
);

/// A press on [key], scrolled to like a finger would.
Future<void> _press(WidgetTester t, String key) async {
  final f = find.byKey(ValueKey(key));
  await t.ensureVisible(f);
  await t.pump(const Duration(milliseconds: 100));
  await t.tap(f);
}

void main() {
  late _Backend backend;
  late MemoryEntitlements entitlements;
  late AccountController controller;
  late List<Uri> opened;
  late List<List<int>> exported;

  Future<bool> open(Uri url) async {
    opened.add(url);
    return true;
  }

  Widget screen({
    VoidCallback? subscribe,
    VoidCallback? manage,
    String locale = 'en',
    bool giftCodes = true,
  }) => _app(
    locale: locale,
    AccountScreen(
      controller: controller,
      openUrl: open,
      subscribe: subscribe,
      manage: manage,
      giftCodes: giftCodes,
      saveExport: (_, bytes) async {
        exported.add(bytes);
        return true;
      },
    ),
  );

  setUp(() async {
    backend = _Backend();
    entitlements = MemoryEntitlements();
    controller = AccountController(
      backend: backend,
      store: MemorySecureStore(),
      entitlements: entitlements,
    );
    await controller.loadSignInWays();
    opened = [];
    exported = [];
  });

  tearDown(() => debugKinolunePlusLaunched = null);

  testWidgets('signed out: Apple and Google, free things need no account', (
    t,
  ) async {
    await t.pumpWidget(screen());
    expect(find.byKey(const ValueKey('account-sign-in-apple')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('account-sign-in-google')),
      findsOneWidget,
    );
    expect(find.textContaining('works without it'), findsWidgets);
  });

  testWidgets('the rows scroll for a screen reader too (BUG-756)', (t) async {
    final handle = t.ensureSemantics();
    t.view.physicalSize = const Size(964, 420);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await controller.signIn(AccountProvider.google, open);
    await t.pumpWidget(screen());
    await t.pumpAndSettle();
    await expectReaderScrolls(
      t,
      page: find.byType(AccountScreen),
      row: find.byKey(const ValueKey('account-sign-out')),
    );
    handle.dispose();
  });

  group('the switch of cloud sync that does not turn (BUG-416)', () {
    late FakeDeviceSync sync;
    late CloudSyncController cloud;
    final retry = find.byKey(const ValueKey('account-cloud-sync-retry'));
    final l = lookupAppLocalizations(const Locale('ru'));

    Future<void> show(WidgetTester t) async {
      debugKinolunePlusLaunched = true;
      sync = FakeDeviceSync(id: 'mac', name: 'Mac')
        ..cloudSwitchError = SyncErrorCode.other;
      cloud = CloudSyncController(
        sync: sync,
        accountId: () => 'acc-1',
        syncToken: () async => 'svc',
        baseUrl: () => Uri.parse('https://api.example.org'),
        allowed: () => true,
      );
      addTearDown(cloud.dispose);
      await controller.signIn(AccountProvider.google, open);
      await t.pumpWidget(
        _app(
          locale: 'ru',
          AccountScreen(
            controller: controller,
            openUrl: open,
            cloudSync: cloud,
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(retry, findsNothing);
      await _press(t, 'account-cloud-sync');
      await t.pumpAndSettle();
    }

    testWidgets('says why, and «Повторить» turns it', (t) async {
      await show(t);
      expect(find.text(l.serverSyncErrorOther), findsOneWidget);
      expect(retry, findsOneWidget);
      sync.cloudSwitchError = null;
      await _press(t, 'account-cloud-sync-retry');
      await t.pump(const Duration(milliseconds: 100));
      expect(cloud.state.enabled, isTrue);
      expect(find.text(l.serverSyncErrorOther), findsNothing);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('a session that is over asks to sign in again', (t) async {
      await show(t);
      backend.over = true;
      await _press(t, 'account-cloud-sync-retry');
      await t.pumpAndSettle();
      expect(find.text(l.accountErrorUnauthorized), findsOneWidget);
      expect(
        find.byKey(const ValueKey('account-sign-in-google')),
        findsOneWidget,
      );
      expect(cloud.state.enabled, isFalse);
      await t.pumpWidget(const SizedBox());
    });
  });

  testWidgets('while waiting, the screen shows the code for the sign-in page', (
    t,
  ) async {
    backend
      ..pending = true
      ..userCode = 'BCDF-GHJK';
    await t.pumpWidget(screen());
    await _press(t, 'account-sign-in-google');
    await t.pump();
    await t.pump();
    expect(find.byKey(const ValueKey('account-waiting')), findsOneWidget);
    expect(controller.pendingCode, 'BCDF-GHJK');
    final code = find.byKey(const ValueKey('account-sign-in-code'));
    expect(code, findsOneWidget);
    expect(
      find.descendant(of: code, matching: find.text('BCDF-GHJK')),
      findsOneWidget,
    );
    expect(
      find.text('Enter the code in\u00a0the\u00a0browser'),
      findsOneWidget,
    );
    expect(find.text('Never enter a code somebody sent you.'), findsOneWidget);
    // Screen readers spell it out.
    final semantics = t.ensureSemantics();
    expect(find.bySemanticsLabel(RegExp('B C D F - G H J K')), findsWidgets);
    semantics.dispose();
    // The page link and its QR code are there too.
    expect(opened.single.host, 'accounts.example.org');
    expect(find.byKey(const ValueKey('account-open-browser')), findsOneWidget);

    await _press(t, 'account-cancel-sign-in');
    await t.pump(const Duration(seconds: 1));
    expect(find.byKey(const ValueKey('account-sign-in-code')), findsNothing);
    expect(controller.pendingCode, isNull);
    expect(find.byKey(const ValueKey('account-signed-out')), findsOneWidget);
  });

  testWidgets('on a phone the code comes first, the page after a tap', (
    t,
  ) async {
    backend
      ..pending = true
      ..userCode = 'BCDF-GHJK';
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
    await t.pumpWidget(
      FormFactorScope(formFactor: FormFactor.phone, child: screen()),
    );
    await _press(t, 'account-sign-in-google');
    await t.pump();
    await t.pump();
    expect(find.byKey(const ValueKey('account-sign-in-code')), findsOneWidget);
    expect(opened, isEmpty);
    await _press(t, 'account-open-browser');
    await t.pump();
    expect(copied, 'BCDF-GHJK');
    expect(opened.single.host, 'accounts.example.org');
    await _press(t, 'account-cancel-sign-in');
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('signed in on the page: the app comes back by itself (BUG-676)', (
    t,
  ) async {
    backend
      ..pending = true
      ..userCode = 'BCDF-GHJK';
    final calls = <String>[];
    const device = MethodChannel('app.kinolune/device');
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(device, (
      call,
    ) async {
      calls.add(call.method);
      return null;
    });
    addTearDown(
      () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        device,
        null,
      ),
    );
    await t.pumpWidget(
      FormFactorScope(formFactor: FormFactor.phone, child: screen()),
    );
    await _press(t, 'account-sign-in-google');
    await t.pump();
    await t.pump();
    await _press(t, 'account-open-browser');
    await t.pump(const Duration(seconds: 1));
    expect(calls, isNot(contains('returnToApp')));
    backend.pending = false;
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(seconds: 1));
    }
    expect(controller.phase, AccountPhase.signedIn);
    expect(calls.where((m) => m == 'returnToApp'), hasLength(1));
  });

  testWidgets('a backend without a code: no code block, sign-in still works', (
    t,
  ) async {
    backend.pending = true;
    await t.pumpWidget(screen());
    await _press(t, 'account-sign-in-google');
    await t.pump();
    await t.pump();
    expect(find.byKey(const ValueKey('account-waiting')), findsOneWidget);
    expect(find.byKey(const ValueKey('account-sign-in-code')), findsNothing);
    await _press(t, 'account-cancel-sign-in');
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('without a backend the screen says so', (t) async {
    controller = AccountController(
      backend: null,
      store: MemorySecureStore(),
      entitlements: entitlements,
    );
    await t.pumpWidget(screen());
    expect(find.byKey(const ValueKey('account-unavailable')), findsOneWidget);
    expect(find.byKey(const ValueKey('account-sign-in-apple')), findsNothing);
  });

  testWidgets('sign in shows the account and the subscription status', (
    t,
  ) async {
    backend.sub = AccountSubscription(
      status: SubscriptionStatus.active,
      plan: 'monthly',
      // What is not there yet is not named to who pays (PKG-013).
      features: const ['push', 'ai', 'cloud_sync'],
      expiresAtMs: DateTime(2099, 1, 15).millisecondsSinceEpoch,
      willRenew: true,
    );
    await t.pumpWidget(screen(subscribe: () {}));
    await _press(t, 'account-sign-in-google');
    await t.pumpAndSettle();
    expect(opened.single.host, 'accounts.example.org');
    expect(
      find.text('Signed in as hidden@privaterelay.example'),
      findsOneWidget,
    );
    expect(
      find.text('Kinolune+ is active, renews on Jan\u00a015,\u00a02099'),
      findsOneWidget,
    );
    expect(
      find.text('Included: push notifications, cloud sync'),
      findsOneWidget,
    );
    // Entitled: no buy button.
    expect(find.byKey(const ValueKey('account-subscribe')), findsNothing);
    expect(entitlements.allowed(), ['push', 'ai', 'cloud_sync']);
  });

  testWidgets('no subscription: the purchase hook shows when given', (t) async {
    var asked = 0;
    await t.pumpWidget(screen(subscribe: () => asked++));
    await _press(t, 'account-sign-in-google');
    await t.pumpAndSettle();
    expect(find.text('No Kinolune+ subscription'), findsOneWidget);
    await _press(t, 'account-subscribe');
    expect(asked, 1);
  });

  testWidgets('a screen reader reads the name and the last line apart', (
    t,
  ) async {
    final semantics = t.ensureSemantics();
    await t.pumpWidget(screen(subscribe: () {}));
    await _press(t, 'account-sign-in-google');
    await t.pumpAndSettle();
    // BUG-496: they were one node as tall as the page.
    final name = t.getSemantics(
      find.text('Signed in as hidden@privaterelay.example'),
    );
    expect(name.label, 'Signed in as hidden@privaterelay.example');
    semantics.dispose();
  });

  testWidgets('a cancelled sign-in says so', (t) async {
    backend.deny = true;
    await t.pumpWidget(screen());
    await _press(t, 'account-sign-in-google');
    await t.pumpAndSettle();
    expect(find.text('Sign-in was cancelled'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('account-sign-in-google')),
      findsOneWidget,
    );
  });

  testWidgets('export, sign out', (t) async {
    backend.sub = const AccountSubscription(
      status: SubscriptionStatus.trial,
      features: ['ai'],
    );
    await t.pumpWidget(screen());
    await _press(t, 'account-sign-in-google');
    await t.pumpAndSettle();
    expect(find.text('Kinolune+ trial'), findsOneWidget);

    await _press(t, 'account-export');
    await t.pumpAndSettle();
    expect(utf8.decode(exported.single), '{"account":"acc-1"}');
    expect(find.text('Data saved'), findsOneWidget);

    await _press(t, 'account-sign-out');
    await t.pumpAndSettle();
    expect(backend.calls, contains('signOut'));
    expect(find.byKey(const ValueKey('account-signed-out')), findsOneWidget);
    expect(entitlements.allowed(), isEmpty);
  });

  testWidgets('delete asks first, then deletes', (t) async {
    await t.pumpWidget(screen());
    await _press(t, 'account-sign-in-google');
    await t.pumpAndSettle();

    await _press(t, 'account-delete');
    await t.pumpAndSettle();
    await _press(t, 'account-delete-cancel');
    await t.pumpAndSettle();
    expect(backend.calls, isNot(contains('delete')));
    expect(find.byKey(const ValueKey('account-signed-in')), findsOneWidget);

    await _press(t, 'account-delete');
    await t.pumpAndSettle();
    await _press(t, 'account-delete-confirm');
    await t.pumpAndSettle();
    expect(backend.calls, contains('delete'));
    expect(find.text('Account deleted'), findsOneWidget);
    expect(find.byKey(const ValueKey('account-signed-out')), findsOneWidget);
  });

  testWidgets('delete in an ended session does not say it is deleted', (
    t,
  ) async {
    backend.ended = true;
    await t.pumpWidget(screen());
    await _press(t, 'account-sign-in-google');
    await t.pumpAndSettle();
    await _press(t, 'account-delete');
    await t.pumpAndSettle();
    await _press(t, 'account-delete-confirm');
    await t.pumpAndSettle();
    expect(find.text('Account deleted'), findsNothing);
    expect(find.textContaining('Nothing was deleted'), findsOneWidget);
    expect(find.byKey(const ValueKey('account-signed-out')), findsOneWidget);
  });

  testWidgets('delete with a store subscription says to cancel it there', (
    t,
  ) async {
    backend.storeContinues = true;
    var managed = 0;
    await t.pumpWidget(screen(manage: () => managed++));
    await _press(t, 'account-sign-in-google');
    await t.pumpAndSettle();
    await _press(t, 'account-delete');
    await t.pumpAndSettle();
    await _press(t, 'account-delete-confirm');
    await t.pumpAndSettle();
    final note = find.textContaining('until you cancel it in the store');
    expect(note, findsOneWidget);
    // BUG-732: money goes on, so it stays until it is closed.
    await t.pump(const Duration(seconds: 30));
    expect(note, findsOneWidget);
    await t.tap(find.byKey(const ValueKey('account-deleted-manage')));
    expect(managed, 1);
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('account-deleted-close')));
    await t.pumpAndSettle();
    expect(note, findsNothing);
  });

  testWidgets('a purchase of another account is explained (BUG-732)', (
    t,
  ) async {
    backend.claimStatus = 'refused';
    await t.pumpWidget(screen(subscribe: () {}));
    await _press(t, 'account-sign-in-google');
    await t.pumpAndSettle();
    final line = find.text(
      'This subscription could not be linked to your account.',
    );
    expect(line, findsNothing);
    await controller.claimPurchase(const StoreReceipt.appStoreSigned('a.b.c'));
    await t.pumpAndSettle();
    expect(line, findsOneWidget);
  });

  testWidgets('the slot is empty before the launch', (t) async {
    await t.pumpWidget(_app(const Scaffold(body: KinolunePlusAccountSlot())));
    expect(find.byKey(const ValueKey('kinolune-plus-account')), findsNothing);
    debugKinolunePlusLaunched = true;
    await t.pumpWidget(_app(const Scaffold(body: KinolunePlusAccountSlot())));
    await t.pump();
    expect(find.byKey(const ValueKey('kinolune-plus-account')), findsOneWidget);
    expect(find.text('Kinolune account'), findsOneWidget);
  });

  testWidgets('a gift code turns Kinolune+ on; wrong codes say why', (t) async {
    backend.gifts['ABCD-EFGH-JKLM-NPQR'] = DateTime(
      2099,
      3,
      1,
    ).millisecondsSinceEpoch;
    backend.gifts['USED-USED-USED-USED'] = 'gift_code_used';
    await t.pumpWidget(screen());
    await _press(t, 'account-sign-in-google');
    await t.pumpAndSettle();
    Future<void> redeem(String code) async {
      await _press(t, 'account-gift');
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const ValueKey('account-gift-field')), code);
      await _press(t, 'account-gift-activate');
      await t.pumpAndSettle();
    }

    await redeem('USED-USED-USED-USED');
    expect(find.text('This code has already been redeemed'), findsOneWidget);
    ScaffoldMessenger.of(t.element(find.byKey(const ValueKey('account-gift'))))
        .clearSnackBars();
    await t.pumpAndSettle();
    await redeem('ABCD-EFGH-JKLM-NPQR');
    expect(find.textContaining('Kinolune+ is on until'), findsOneWidget);
    expect(backend.calls, contains('gift ABCD-EFGH-JKLM-NPQR'));
  });

  // App Review 3.1.1: what is paid for is opened by the store alone.
  testWidgets('a store build takes no gift codes, it sells', (t) async {
    var asked = 0;
    await t.pumpWidget(screen(giftCodes: false, subscribe: () => asked++));
    await _press(t, 'account-sign-in-google');
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('account-gift')), findsNothing);
    await _press(t, 'account-subscribe');
    expect(asked, 1);
    expect(StorePayments.giftCodes, AppFlavor.isFull);
  });

  testWidgets('the page of the account opened in the app sells where the '
      'store does', (t) async {
    debugKinolunePlusLaunched = true;
    debugPlusBillingFactory = FakePurchaseBackend.new;
    addTearDown(() => debugPlusBillingFactory = null);
    final s = await demoServices();
    await t.pumpWidget(testApp(s));
    await settle(t);
    openAccount(t.element(find.byType(Scaffold).first));
    await settle(t);
    final page = t.widget<AccountScreen>(find.byType(AccountScreen));
    expect(page.subscribe != null, !AppFlavor.isFull);
    if (AppFlavor.isFull) return;
    page.subscribe!();
    await settle(t);
    expect(find.byType(PlusPaywall), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await settle(t, 3);
  });

  testWidgets('a banned account shows the reason and no gift code', (t) async {
    backend._account = const CloudAccount(
      id: 'acc-1',
      provider: AccountProvider.apple,
      ban: AccountBan(reason: 'chargeback fraud', cancelInStore: ['app_store']),
    );
    await t.pumpWidget(screen());
    await _press(t, 'account-sign-in-google');
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('account-ban')), findsOneWidget);
    expect(find.text('Account blocked'), findsOneWidget);
    expect(find.text('Reason: chargeback fraud'), findsOneWidget);
    expect(find.byKey(const ValueKey('account-gift')), findsNothing);
    expect(find.text('Cancel the App Store subscription'), findsOneWidget);
  });

  // BUG-498: «Subscribe» stood under «Account blocked», and the cloud switch
  // said everything was up to date.
  testWidgets('a banned account is sold nothing', (t) async {
    backend._account = const CloudAccount(
      id: 'acc-1',
      provider: AccountProvider.apple,
      ban: AccountBan(reason: 'spam', untilMs: 1799015891560),
    );
    await t.pumpWidget(screen(subscribe: () {}));
    await _press(t, 'account-sign-in-google');
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('account-subscribe')), findsNothing);
    expect(find.byKey(const ValueKey('account-cloud-sync')), findsNothing);
    expect(find.textContaining('..'), findsNothing);
    expect(find.byKey(const ValueKey('account-refresh')), findsOneWidget);
  });

  // BUG-406: how to stop paying was the part behind «…».
  group('phone, the whole text', () {
    setUpAll(loadAppFonts);

    for (final code in const ['ru', 'en', 'uk']) {
      for (final scale in const [1.0, 2.0, 3.0]) {
        testWidgets('$code, text ×$scale: a blocked account is told all', (
          t,
        ) async {
          final l = lookupAppLocalizations(Locale(code));
          setSurface(t, const Size(390, 844), dpr: 2);
          t.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
          backend._account = const CloudAccount(
            id: 'acc-1',
            provider: AccountProvider.apple,
            ban: AccountBan(reason: 'spam', cancelInStore: ['app_store']),
          );
          await t.pumpWidget(
            FormFactorScope(
              formFactor: FormFactor.phone,
              child: screen(locale: code),
            ),
          );
          await _press(t, 'account-sign-in-google');
          await t.pumpAndSettle();
          final cut = <String>[];
          for (final (key, words) in [
            ('account-ban', l.accountBannedForever),
            ('account-ban-store', l.accountBannedStoreHow),
          ]) {
            final text = t.renderObject<RenderParagraph>(
              find.descendant(
                of: find.byKey(ValueKey(key)),
                matching: find.text(words),
              ),
            );
            if (text.didExceedMaxLines) cut.add(key);
          }
          expect(cut, isEmpty, reason: 'cut with «…»');
        });
      }
    }
  });

  test('the ban survives a restart (saved form)', () {
    const a = CloudAccount(
      id: 'x',
      provider: AccountProvider.google,
      ban: AccountBan(reason: 'spam', untilMs: 42),
    );
    final b = CloudAccount.fromJson(a.toJson());
    expect((b.ban?.reason, b.ban?.untilMs), ('spam', 42));
    final w = CloudAccount.fromWire({
      'account_id': 'x',
      'identities': <Object>[],
      'ban': {'reason': 'r', 'since_ms': 1, 'until_ms': null},
      'cancel_in_store': ['app_store'],
    });
    expect((w.ban?.reason, w.ban?.untilMs), ('r', null));
    expect(w.ban?.cancelInStore, ['app_store']);
    expect(CloudAccount.fromJson(w.toJson()).ban?.cancelInStore, ['app_store']);
  });
}
