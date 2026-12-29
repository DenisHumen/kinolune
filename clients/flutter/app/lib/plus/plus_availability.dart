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
// live mode outside a release build, a sandbox build on the live backend, a
// release build with a backend but no explicit mode) sells nothing and never
// asks a store's billing (see [plusConfigProblems]). The account does not
// depend on the mode (SUB-040): people sign in for free, and what an account
// was given works, before anything is on sale.
//
// Visibility — two independent switches, both needed:
//   1. the build has an account backend (`KINOLUNE_ACCOUNT_URL`,
//      [AppConfig.accountBackendUrl]) and it fits the mode;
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
import 'plus_token.dart';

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

/// The remote-config flag that says that our relay runs (SRV-029). No flag:
/// it does not, and the app says «Скоро» instead of promising.
const kPlusRelayFlag = 'plus.relay';

/// [define] as a mode: only the exact word `live` means live money.
PlusMode plusModeOf(String define) =>
    define.trim() == 'live' ? PlusMode.live : PlusMode.sandbox;

/// Whether [url] is exactly the live backend, [KinoluneEndpoints.api]
/// (HTTPS, same host, no port or credentials; any path).
bool isLivePlusBackend(Uri? url) {
  if (url == null) return false;
  final live = Uri.parse(KinoluneEndpoints.api);
  var host = url.host.toLowerCase();
  if (host.endsWith('.')) host = host.substring(0, host.length - 1);
  return url.scheme == 'https' &&
      url.userInfo.isEmpty &&
      !url.hasPort &&
      host == live.host;
}

/// What contradicts [mode] in this build's settings; empty = consistent.
/// Messages are for logs and tests, not for users.
///
/// Both directions are closed (SUB-035 review):
/// - live needs a release build, exactly the live backend
///   ([KinoluneEndpoints.api] — not a test backend on another subdomain),
///   the backend's token keys (without them entitlements bought on the site
///   or on another device never arrive) and no RevenueCat Test Store key;
/// - sandbox never sells through the live backend, and a release build with a
///   backend must name its mode explicitly — a forgotten
///   `KINOLUNE_PLUS_MODE=live` stops the sale instead of selling for
///   real money under a "no money is charged" note.
List<String> plusConfigProblems({
  required PlusMode mode,
  required String accountUrl,
  StoreBillingConfig billing = const StoreBillingConfig(),
  bool releaseBuild = kReleaseMode,
  String modeDefine = kPlusModeDefine,
  String tokenKeysDefine = kPlusTokenKeysDefine,
}) {
  final problems = <String>[];
  final d = modeDefine.trim();
  if (d.isNotEmpty && d != 'sandbox' && d != 'live') {
    problems.add('KINOLUNE_PLUS_MODE must be sandbox or live, not "$d"');
  }
  final hasUrl = accountUrl.trim().isNotEmpty;
  final url = Uri.tryParse(accountUrl.trim());
  if (hasUrl && (url == null || !HttpAccountBackend.isAllowedBase(url))) {
    problems.add('KINOLUNE_ACCOUNT_URL must be HTTPS (HTTP only on loopback)');
  }
  if (hasUrl && releaseBuild && d.isEmpty) {
    problems.add('a release build with a backend must set KINOLUNE_PLUS_MODE');
  }
  if (mode == PlusMode.live) {
    if (!releaseBuild) problems.add('live payments need a release build');
    if (!hasUrl || !isLivePlusBackend(url)) {
      problems.add('live payments need exactly the live backend (api host)');
    }
    if (plusTokenKeys(tokenKeysDefine).isEmpty) {
      problems.add('live payments need KINOLUNE_PLUS_TOKEN_KEYS');
    }
    for (final key in [billing.appleApiKey, billing.googleApiKey]) {
      // RevenueCat's Test Store keys never take real money.
      if (key.startsWith('test_')) {
        problems.add('live payments cannot use a RevenueCat Test Store key');
      }
    }
  } else if (isLivePlusBackend(url)) {
    problems.add('a sandbox build cannot sell through the live backend');
  }
  return problems;
}

/// Whether [url] can be the account backend of a build: HTTPS, or HTTP on
/// loopback (the same rule as the account client).
bool isAccountBackend(String url) {
  final uri = Uri.tryParse(url.trim());
  return uri != null && HttpAccountBackend.isAllowedBase(uri);
}

/// Whether Kinolune+ may be shown and sold in this run.
class PlusAvailability extends ChangeNotifier {
  PlusAvailability({
    required this.mode,
    required String accountUrl,
    List<String> problems = const [],
    this._remoteEnabled = false,
  }) : backendConfigured = isAccountBackend(accountUrl),
       problems = List.unmodifiable(problems);

  /// From this build's defines.
  factory PlusAvailability.fromBuild() {
    final mode = plusModeOf(kPlusModeDefine);
    final problems = plusConfigProblems(
      mode: mode,
      accountUrl: AppConfig.accountBackendUrl,
      billing: const StoreBillingConfig.fromEnvironment(),
    );
    if (problems.isNotEmpty && AppConfig.accountBackendUrl.isNotEmpty) {
      debugPrint('Plus not on sale: ${problems.join('; ')}');
    }
    return PlusAvailability(
      mode: mode,
      accountUrl: AppConfig.accountBackendUrl,
      problems: problems,
    );
  }

  /// Payment mode of this build.
  final PlusMode mode;

  /// Why nothing can be sold despite a backend URL (contradicting settings).
  final List<String> problems;

  /// The build has a usable account backend.
  final bool backendConfigured;

  /// A store's billing may be asked (its status, "Restore purchases"): the
  /// backend and the payment mode of this build fit together.
  bool get paymentsConfigured => backendConfigured && problems.isEmpty;

  bool _remoteEnabled;

  /// `plus.enabled` of the signed remote config (and not killed).
  bool get remoteEnabled => _remoteEnabled;
  set remoteEnabled(bool on) {
    if (on == _remoteEnabled) return;
    _remoteEnabled = on;
    notifyListeners();
  }

  bool _relayOn = false;

  /// [kPlusRelayFlag] of the signed remote config.
  bool get relayOn => _relayOn;
  set relayOn(bool on) {
    if (on == _relayOn) return;
    _relayOn = on;
    notifyListeners();
  }

  /// Accounts and their entitlements work: signing in, what the account was
  /// given or bought. Not tied to the payment mode, nor to the remote flag —
  /// the kill-switch never revokes a purchase.
  bool get active => backendConfigured;

  /// Purchase buttons, the paywall entry and the upsell badge.
  bool get selling => paymentsConfigured && _remoteEnabled;

  /// Test payments only (shown as a note next to the purchase buttons).
  bool get sandbox => mode == PlusMode.sandbox;
}

/// The app's [PlusAvailability]; tests replace it.
PlusAvailability plusAvailability = PlusAvailability.fromBuild();
