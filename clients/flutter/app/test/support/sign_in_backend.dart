// SPDX-License-Identifier: MPL-2.0
//
// DSN-054: an account backend in memory that stands still in any state of
// the sign-in.

import 'dart:async';

import 'package:kinolune/account/account_backend.dart';
import 'package:kinolune/account/account_controller.dart';
import 'package:kinolune/services/secure_store.dart';

class SignInBackend implements AccountBackend, SignInProvidersSource {
  SignInBackend({
    this.code = 'BCDF-GHJK',
    this.startError,
    this.offered = const {AccountProvider.google},
  });

  /// The ways the backend takes.
  Set<AccountProvider> offered;

  @override
  Future<Set<AccountProvider>?> signInProviders() async => offered;

  final String? code;

  /// Why the page cannot be opened.
  String? startError;

  /// What the next poll says; null: the person is still in the browser.
  String? pollError;
  bool done = false;

  /// The sign-in makes the account.
  bool created = false;

  /// Holds the start back: «the page is being opened».
  Completer<void>? gate;

  final calls = <String>[];

  static const me = CloudAccount(
    id: 'acc-1',
    provider: AccountProvider.google,
    email: 'mia.lindholm@example.org',
  );

  @override
  Future<BrowserSignIn> startBrowserSignIn(AccountProvider p) async {
    calls.add('start ${p.wire}');
    await gate?.future;
    if (startError case final e?) throw AccountException(e);
    return BrowserSignIn(
      requestId: 'r',
      url: Uri.parse('https://accounts.example.org/v1/auth/browser/3fa94c'),
      interval: const Duration(seconds: 1),
      userCode: code,
    );
  }

  @override
  Future<AccountSession?> pollBrowserSignIn(BrowserSignIn r) async {
    if (pollError case final e?) throw AccountException(e);
    return done
        ? AccountSession(token: 't', account: me, created: created)
        : null;
  }

  @override
  Future<CloudAccount> account(String token) async => me;

  @override
  Future<AccountSubscription> subscription(
    String token, {
    RequestProver? prove,
  }) async => const AccountSubscription();

  @override
  Future<void> signOut(String token) async => calls.add('signOut');

  @override
  Future<bool> deleteAccount(String token) async {
    calls.add('delete');
    return false;
  }

  @override
  dynamic noSuchMethod(Invocation i) =>
      throw const AccountException('not_configured');
}

AccountController signInController(SignInBackend backend) => AccountController(
  backend: backend,
  store: MemorySecureStore(),
  entitlements: MemoryEntitlements(),
);
