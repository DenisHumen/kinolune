// SPDX-License-Identifier: MPL-2.0
//
// The published interface of SUB-040 (the ways to sign in), as far as the
// pages of DSN-054 draw it. SUB-040 brings the real file of the same name:
// take that one when the branches meet. The members of `AccountController`
// that it adds win over the extension below by themselves.

import '../l10n/l10n.dart';
import 'account_backend.dart';
import 'account_controller.dart';

enum SignInWayState { ready, soon }

class SignInWay {
  const SignInWay(this.provider, this.state);

  final AccountProvider provider;
  final SignInWayState state;

  bool get ready => state == SignInWayState.ready;
}

String signInWayTitle(AppLocalizations l, SignInWay w) => switch (w.provider) {
  AccountProvider.apple => l.accountSignInApple,
  AccountProvider.google => l.accountSignInGoogle,
};

String? signInWayNote(AppLocalizations l, SignInWay w) =>
    w.ready ? null : l.signInPageSoon;

String signInWaySemantics(AppLocalizations l, SignInWay w) => w.ready
    ? signInWayTitle(l, w)
    : l.signInPageSoonSpoken(signInWayTitle(l, w));

extension SignInWaysOfController on AccountController {
  List<SignInWay> get signInWays => const [
    SignInWay(AccountProvider.google, SignInWayState.ready),
    SignInWay(AccountProvider.apple, SignInWayState.soon),
  ];

  Future<void> loadSignInWays() async {}

  bool get reconnecting => false;
}
