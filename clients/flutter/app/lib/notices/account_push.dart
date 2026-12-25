// SPDX-License-Identifier: MPL-2.0
//
// SUB-040: when this device's push address lies on our backend. Only while
// the account has Kinolune+ with pushes: it is given then, and taken back
// when Kinolune+ ends or the person signs out. The privacy policy (5.2)
// promises exactly this.
import 'dart:async';

import '../account/account_controller.dart';
import 'push_relay.dart';

/// Gives the addresses of [tokens] to the backend of [account] and takes
/// them back; [start] opens the platform's channels, which hand them out.
void followAccountPushes(
  AccountController account,
  PushTokens tokens, {
  required PushInbox inbox,
  required Future<void> Function() start,
}) {
  final registrar = PushRegistrar(
    tokens,
    inbox: inbox,
    register: (a) async {
      await account.restored();
      if (!account.allows('push')) return;
      await account.pushTarget(a.platform, a.token);
    },
  )..start();
  Future<void> takeBack() => registrar.takeBack(
    (a) => account.pushTarget(a.platform, a.token, remove: true),
  );
  final watch = PushAccountWatch(
    account,
    accountId: () => account.allows('push') ? account.account?.id : null,
    deviceId: () => account.deviceId,
    start: () => unawaited(start()),
    // Signing out takes them back before the session ends; without one
    // nothing is known to the backend any more.
    stop: () {
      if (account.phase == AccountPhase.signedIn) unawaited(takeBack());
    },
  );
  unawaited(account.restored().then((_) => watch.check()));
  account.beforeSignOut = takeBack;
}
