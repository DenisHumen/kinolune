// SPDX-License-Identifier: MPL-2.0
//
// SUB-040: the ways into the cloud account as a screen draws them. Apple and
// Google stand side by side from the first release with accounts (the owner's
// wish, 2026-12-25): what our backend takes already is pressed, the other
// one says "Soon" and becomes a real button by itself on the day the backend
// offers it. No look here: a screen draws [SignInWay]s in the given order
// with the words of the functions below.

import 'package:flutter/foundation.dart';

import '../flavor.dart';
import '../l10n/l10n.dart';
import 'account_backend.dart';

enum SignInWayState {
  /// The backend takes it: a button.
  ready,

  /// Shown, not pressed, told to screen readers as not available yet.
  soon,
}

/// One way to sign in.
@immutable
class SignInWay {
  const SignInWay(this.provider, this.state);

  final AccountProvider provider;
  final SignInWayState state;

  bool get ready => state == SignInWayState.ready;

  @override
  bool operator ==(Object other) =>
      other is SignInWay && other.provider == provider && other.state == state;

  @override
  int get hashCode => Object.hash(provider, state);

  @override
  String toString() => 'SignInWay(${provider.wire}, ${state.name})';
}

/// The ways to show, in order. [offered] is the backend's answer; null: it
/// was not asked yet, did not answer or is too old to know the question —
/// then Google, which every backend of ours has, and Apple soon.
///
/// [store]: a build for a store. App Review refuses buttons that do nothing
/// yet (Guideline 2.1), so "Soon" is not shown in any of them. The same
/// review wants Sign in with Apple beside Google (4.8): such a build goes to
/// review only when the backend offers Apple (docs/dev/account-release.md).
List<SignInWay> signInWaysFor(
  Set<AccountProvider>? offered, {
  required bool appleDevice,
  required bool store,
}) {
  const ready = SignInWayState.ready;
  final apple = offered?.contains(AccountProvider.apple) ?? false;
  // Turned off on the backend with nothing else to offer: the button stays
  // and says so when it is pressed, instead of an empty screen.
  final google = !apple || (offered?.contains(AccountProvider.google) ?? true);
  return [
    if (apple && appleDevice) const SignInWay(AccountProvider.apple, ready),
    if (google) const SignInWay(AccountProvider.google, ready),
    if (apple && !appleDevice) const SignInWay(AccountProvider.apple, ready),
    if (!apple && !store)
      const SignInWay(AccountProvider.apple, SignInWayState.soon),
  ];
}

/// [signInWaysFor] of this build and device. [lost]: the backend was asked
/// and no answer came. An Apple device then keeps both ways, as on the first
/// page (BUG-794); one that is off says so when it is pressed.
List<SignInWay> signInWaysHere(
  Set<AccountProvider>? offered, {
  bool lost = false,
}) {
  final appleDevice =
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.macOS);
  return signInWaysFor(
    lost && appleDevice ? AccountProvider.values.toSet() : offered,
    appleDevice: appleDevice,
    store: !AppFlavor.isFull,
  );
}

/// The words on the button.
String signInWayTitle(AppLocalizations l, SignInWay way) =>
    switch (way.provider) {
      AccountProvider.apple => l.accountSignInApple,
      AccountProvider.google => l.accountSignInGoogle,
    };

/// The small label of a way that does not work yet; null on a real button.
String? signInWayNote(AppLocalizations l, SignInWay way) =>
    way.ready ? null : l.accountSignInSoon;

/// What a screen reader says for the whole button.
String signInWaySemantics(AppLocalizations l, SignInWay way) {
  final title = signInWayTitle(l, way);
  return way.ready ? title : l.accountSignInSoonSpoken(title);
}

/// An [AccountException.code] in words.
String signInErrorText(AppLocalizations l, String code) => switch (code) {
  'network' => l.accountErrorNetwork,
  'denied' => l.accountErrorDenied,
  // A native sheet handed an identity token that was already used: ask
  // again, like an expired sign-in page.
  'expired' || 'id_token_reused' => l.accountErrorExpired,
  'unauthorized' => l.accountErrorUnauthorized,
  'provider_disabled' => l.accountErrorProviderOff,
  'rate_limited' => l.accountErrorTooMany,
  // BUG-259: the keychain did not take the session.
  'not_saved' => l.secretsNotSaved,
  _ => l.accountErrorServer,
};
