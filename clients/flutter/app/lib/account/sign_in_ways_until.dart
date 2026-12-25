// SPDX-License-Identifier: MPL-2.0
//
// Until SUB-040 is merged: what its `AccountController` tells about the ways
// to sign in, so that the pages of DSN-054 compile and are drawn in every
// state. Its members win over this extension by themselves; delete this file
// and its three imports then.

import 'package:flutter/foundation.dart';

import 'account_backend.dart';
import 'account_controller.dart';
import 'sign_in_ways.dart';

@visibleForTesting
Set<AccountProvider>? debugSignInProviders;

@visibleForTesting
bool debugSignInReconnecting = false;

extension SignInWaysUntil on AccountController {
  List<SignInWay> get signInWays => signInWaysHere(debugSignInProviders);

  Future<void> loadSignInWays() async {}

  bool get reconnecting => debugSignInReconnecting;
}
