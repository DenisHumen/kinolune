// SPDX-License-Identifier: MPL-2.0
//
// SUB-035 (ADR-0233): when the app shows Kinolune+ and in which payment
// mode it runs.
//
// Mode — `--dart-define=KINOLUNE_PLUS_MODE=sandbox|live`, `sandbox` by
// default (developer, contributor and CI builds). Only release builds made
// by the release workflow pass `live`, together with the live backend and
// the live RevenueCat keys. A build whose settings contradict its mode
// (a live build on a test backend or with a RevenueCat Test Store key, a
// live mode outside a release build) shows no Kinolune+ at all: a wrong
// combination never sells anything (see [plusConfigProblems]).
//
// Visibility — two independent switches, both needed:
//   1. the build has an account backend (`KINOLUNE_ACCOUNT_URL`,
//      [AppConfig.accountBackendUrl]) that fits the mode;
//   2. the signed remote config has the flag `plus.enabled` on (and no
//      kill-switch for it) — the owner's emergency stop, no release needed.
// The remote flag hides only *selling*: purchase buttons, the paywall entry,
// the "Kinolune+" upsell badge. It never takes away what was paid for:
// entitlements keep syncing with the store and our backend whenever the
// build has a backend ([PlusAvailability.active]), and the account entry
// stays for a user who has a subscription (to manage or cancel it).

import 'package:flutter/foundation.dart';
import 'package:pa_purchases/pa_purchases.dart';

import '../account/account_backend.dart';
import '../config.dart';
import '../endpoints.dart';

/// Payment mode of this build.
enum PlusMode {
  /// Test payments: Paddle sandbox, StoreKit sandbox/TestFlight, Google
  /// Play licence testers, RevenueCat Test Store. Default everywhere.
  sandbox,

  /// Real money. Release builds of the release workflow only.
  live,
}

/// `KINOLUNE_PLUS_MODE` of this build; empty = sandbox.
const kPlusModeDefine = String.fromEnvironment('KINOLUNE_PLUS_MODE');

/// The remote-config flag that lets the app sell Kinolune+.
const kPlusEnabledFlag = 'plus.enabled';

/// [define] as a mode: only the exact word `live` means live money.
PlusMode plusModeOf(String define) =>
    define.trim() == 'live' ? PlusMode.live : PlusMode.sandbox;

/// What contradicts [mode] in this build's settings; empty = consistent.
/// Messages are for logs and tests, not for users.
List<String> plusConfigProblems({
  required PlusMode mode,
  required String accountUrl,
  StoreBillingConfig billing = const StoreBillingConfig(),
  bool releaseBuild = kReleaseMode,
  String modeDefine = kPlusModeDefine,
}) {
  final problems = <String>[];
  final d = modeDefine.trim();
  if (d.isNotEmpty && d != 'sandbox' && d != 'live') {
    problems.add('KINOLUNE_PLUS_MODE must be sandbox or live, not "$d"');
  }
  final url = Uri.tryParse(accountUrl.trim());
  if (accountUrl.trim().isNotEmpty &&
      (url == null || !HttpAccountBackend.isAllowedBase(url))) {
    problems.add('KINOLUNE_ACCOUNT_URL must be HTTPS (HTTP only on loopback)');
  }
  if (mode == PlusMode.live) {
    if (!releaseBuild) problems.add('live payments need a release build');
    if (url == null || !KinoluneEndpoints.isOurs(url)) {
      problems.add('live payments need our HTTPS backend on the domain');
    }
    for (final key in [billing.appleApiKey, billing.googleApiKey]) {
      // RevenueCat's Test Store keys never take real money.
      if (key.startsWith('test_')) {
        problems.add('live payments cannot use a RevenueCat Test Store key');
      }
    }
  }
  return problems;
}

/// Whether Kinolune+ may be shown and sold in this run.
class PlusAvailability extends ChangeNotifier {
  PlusAvailability({
    required this.mode,
    required String accountUrl,
    List<String> problems = const [],
    bool remoteEnabled = false,
  }) : backendConfigured = accountUrl.trim().isNotEmpty && problems.isEmpty,
       problems = List.unmodifiable(problems),
       _remoteEnabled = remoteEnabled;

  /// From this build's defines.
  factory PlusAvailability.fromBuild() {
    final mode = plusModeOf(kPlusModeDefine);
    final problems = plusConfigProblems(
      mode: mode,
      accountUrl: AppConfig.accountBackendUrl,
      billing: const StoreBillingConfig.fromEnvironment(),
    );
    if (problems.isNotEmpty && AppConfig.accountBackendUrl.isNotEmpty) {
      debugPrint('Kinolune+ off: ${problems.join('; ')}');
    }
    return PlusAvailability(
      mode: mode,
      accountUrl: AppConfig.accountBackendUrl,
      problems: problems,
    );
  }

  /// Payment mode of this build.
  final PlusMode mode;

  /// Why Kinolune+ is off despite a backend URL (contradicting settings).
  final List<String> problems;

  /// The build has a usable account backend for its mode.
  final bool backendConfigured;

  bool _remoteEnabled;

  /// `plus.enabled` of the signed remote config (and not killed).
  bool get remoteEnabled => _remoteEnabled;
  set remoteEnabled(bool on) {
    if (on == _remoteEnabled) return;
    _remoteEnabled = on;
    notifyListeners();
  }

  /// Entitlements work: store status and backend tokens are applied. Not
  /// tied to the remote flag — the kill-switch never revokes a purchase.
  bool get active => backendConfigured;

  /// Purchase buttons, the paywall entry and the upsell badge.
  bool get selling => backendConfigured && _remoteEnabled;

  /// Test payments only (shown as a note next to the purchase buttons).
  bool get sandbox => mode == PlusMode.sandbox;
}

/// The app's [PlusAvailability]; tests replace it.
PlusAvailability plusAvailability = PlusAvailability.fromBuild();
