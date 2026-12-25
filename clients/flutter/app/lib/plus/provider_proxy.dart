// SPDX-License-Identifier: MPL-2.0
//
// SUB-014 (ADR-0136, Kinolune+): posters, descriptions and subtitles
// through our service, for a subscriber without keys of their own. Off
// until the user turns it on in Settings. The core sends the requests,
// signs them and decides the way (the user's own key always wins); this
// controller gives it the account's `proxy` service token and the switch.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:pa_core/pa_core.dart' as core;
import 'package:pa_library/pa_library.dart' show RustLibrary;

import '../account/account_backend.dart';
import '../account/account_controller.dart';
import '../services/app_services.dart';
import '../services/preferences.dart';

/// Why our service does not help now.
enum ProviderProxyTrouble {
  /// The share of the day is used up.
  quota,

  /// Only the one of subtitle downloads.
  downloads,

  /// It does not answer.
  down,

  /// It answers, but does not help with one of the providers.
  partly,
}

/// How our service does now.
@immutable
class ProviderProxyStatus {
  const ProviderProxyStatus({this.trouble, this.until});

  final ProviderProxyTrouble? trouble;

  /// When the share is renewed ([ProviderProxyTrouble.quota],
  /// [ProviderProxyTrouble.downloads]).
  final DateTime? until;

  @override
  bool operator ==(Object other) =>
      other is ProviderProxyStatus &&
      other.trouble == trouble &&
      other.until == until;

  @override
  int get hashCode => Object.hash(trouble, until);
}

/// Who asks and with which token; null: nobody can now.
typedef ProviderProxyAccess = ({Uri baseUrl, String accountId, String token});

/// The core's side of it.
abstract interface class ProviderProxyLink {
  /// [access] is asked for a token before a request; its argument is true
  /// when the service refused the last one.
  Future<void> connect(Future<ProviderProxyAccess?> Function(bool) access);
  void set({required bool enabled});
  ProviderProxyStatus status();
}

class CoreProviderProxyLink implements ProviderProxyLink {
  const CoreProviderProxyLink();

  @override
  Future<void> connect(Future<ProviderProxyAccess?> Function(bool) access) =>
      core.providerProxyConnect(
        access: (renew) async {
          final a = await access(renew);
          if (a == null) return null;
          return core.CoreProxyAccess(
            baseUrl: a.baseUrl.toString().replaceFirst(RegExp(r'/+$'), ''),
            accountId: a.accountId,
            serviceToken: a.token,
          );
        },
      );

  @override
  void set({required bool enabled}) => core.providerProxySet(enabled: enabled);

  @override
  ProviderProxyStatus status() {
    final s = core.providerProxyStatus();
    final until = s.untilMs?.toInt();
    return ProviderProxyStatus(
      trouble: switch (s.trouble) {
        'quota' => ProviderProxyTrouble.quota,
        'downloads' => ProviderProxyTrouble.downloads,
        'down' => ProviderProxyTrouble.down,
        'partly' => ProviderProxyTrouble.partly,
        _ => null,
      },
      until: until == null ? null : DateTime.fromMillisecondsSinceEpoch(until),
    );
  }
}

class ProviderProxyController extends ChangeNotifier {
  ProviderProxyController({
    required this.link,
    required this.preferences,
    required this.accountId,
    required this.token,
    required this.dropToken,
    required this.baseUrl,
    required this.allowed,
    required this.plus,
    this.account,
    this.onTurnedOn,
  });

  /// With the app's account.
  factory ProviderProxyController.forAccount(
    ProviderProxyLink link,
    Preferences preferences,
    AccountController account, {
    VoidCallback? onTurnedOn,
  }) => ProviderProxyController(
    link: link,
    preferences: preferences,
    accountId: () => account.account?.id,
    token: () async => (await account.serviceToken('proxy')).token,
    dropToken: () => account.dropServiceToken('proxy'),
    baseUrl: () => account.backendUrl,
    // The account's grant, not the store's ([plusEntitlements]): it also
    // knows gifts, purchases on the web and on other devices, and whether
    // the backend has a provider to ask at all.
    allowed: () => account.allowedFeatures.contains('provider_quota'),
    plus: () => account.allowedFeatures.isNotEmpty,
    account: account,
    onTurnedOn: onTurnedOn,
  );

  final ProviderProxyLink link;
  final Preferences preferences;

  /// The signed-in account, null when signed out.
  final String? Function() accountId;

  /// A fresh `proxy` service token; throws [AccountException], or what the
  /// device key says.
  final Future<String> Function() token;

  /// The service refused the token.
  final VoidCallback dropToken;

  /// The backend, null when this build has none.
  final Uri? Function() baseUrl;

  /// Kinolune+ gives it to this account now (what to show only: the
  /// service itself checks every request).
  final bool Function() allowed;

  /// The account has Kinolune+, whatever its services give now.
  final bool Function() plus;

  /// Tells that the account changed.
  final Listenable? account;

  /// The core may ask our service from now on: the user turned it on, or the
  /// account came. Not called by [start], the app asks for metadata itself
  /// then.
  final VoidCallback? onTurnedOn;

  bool _enabled = false;

  /// The user's switch.
  bool get enabled => _enabled;

  /// Signed in, and Kinolune+ gives it.
  bool get offered => _signedIn && allowed();

  /// The user turned it on, and our service stopped giving it: Settings say
  /// so instead of losing the switch without a word.
  bool get withdrawn => _enabled && _signedIn && plus() && !allowed();

  bool get _signedIn => accountId() != null && baseUrl() != null;

  ProviderProxyStatus get status => link.status();

  (String?, bool)? _applied;
  bool _on = false;

  Future<void> start() async {
    _enabled = await preferences.read(Preferences.providerProxy) == 'true';
    await link.connect(_access);
    account?.addListener(_apply);
    _apply(starting: true);
  }

  Future<void> setEnabled(bool value) async {
    _enabled = value;
    _applied = null;
    _apply();
    await preferences.write(Preferences.providerProxy, value ? 'true' : null);
  }

  void _apply({bool starting = false}) {
    final now = (accountId(), _enabled && offered);
    if (now != _applied) {
      _applied = now;
      link.set(enabled: now.$2);
    }
    final turnedOn = now.$2 && !_on;
    _on = now.$2;
    notifyListeners();
    if (turnedOn && !starting) onTurnedOn?.call();
  }

  /// Never throws: the core cannot take an error from here, and its run
  /// would end with it.
  Future<ProviderProxyAccess?> _access(bool renew) async {
    try {
      final id = accountId();
      final url = baseUrl();
      if (!_enabled || !offered || id == null || url == null) return null;
      if (renew) dropToken();
      final t = await token();
      // Another account meanwhile: the token is not of `id`.
      return accountId() == id ? (baseUrl: url, accountId: id, token: t) : null;
    } on AccountException {
      return null;
    } catch (e) {
      // The device key or the secret store: locked, silent, unavailable.
      debugPrint('No token for the metadata service: ${e.runtimeType}');
      return null;
    }
  }

  @override
  void dispose() {
    account?.removeListener(_apply);
    super.dispose();
  }
}

/// The app's one controller; null without an account backend.
ProviderProxyController? providerProxy;

/// Starts [providerProxy] for the app's account. It does not wait for the
/// account: the switch follows it when it is there.
Future<ProviderProxyController> startProviderProxy(AppServices services) async {
  final c = providerProxy ??= ProviderProxyController.forAccount(
    const CoreProviderProxyLink(),
    services.preferences,
    sharedAccountController(services.secureStore),
    // As with a new key of the user's own: what it can find is fetched
    // without a rescan.
    onTurnedOn: () {
      final library = services.library;
      if (library is RustLibrary) library.fetchPendingMetadata();
    },
  );
  await c.start();
  return c;
}
