// SPDX-License-Identifier: MPL-2.0
//
// SUB-048 (ADR-NNNN ios-push-text): the key that opens pushes, for the
// notification extension of iPhone and iPad. With it a push shows its real
// text while the app is closed. The extension gets no key, and the push keeps
// a neutral line, when the app does not show its library to everyone who
// holds the phone: App Lock, a profile with a PIN.
import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;

import '../account/account_controller.dart';
import '../services/app_services.dart';

/// Gives the key to the extension and takes it back.
class PushTextKey {
  PushTextKey({
    required this.known,
    required this.allowed,
    required this.key,
    required this.give,
  });

  /// Whether the family and the profile are read: before that nothing is
  /// changed, or every start would take the key away for a moment.
  final bool Function() known;

  /// The account gets pushes, and their text may be on the Lock Screen.
  final bool Function() allowed;

  /// `<epoch>.<hex>` of the core, null without a family.
  final String? Function() key;

  /// Stores the key where the extension reads it, null takes it away.
  final Future<void> Function(String? key) give;

  bool _told = false;
  String? _last;

  /// Something it depends on may have changed.
  void update() {
    if (!known()) return;
    final now = allowed() ? key() : null;
    if (_told && now == _last) return;
    _told = true;
    _last = now;
    unawaited(
      give(now).catchError((Object e) {
        // Told again the next time.
        _told = false;
        debugPrint('Push text key: $e');
      }),
    );
  }
}

/// Follows the account, the profile and the family of [services].
void followPushText(AppServices services, AccountController account) {
  const channel = MethodChannel('app.kinolune/push');
  final profiles = services.profileControl;
  var restored = false;
  final text = PushTextKey(
    known: () =>
        restored &&
        services.loaded &&
        // Signed out: the key goes, whatever the sync says.
        (!account.allows('push') || services.sync.available),
    allowed: () =>
        account.allows('push') &&
        !profiles.appLock &&
        !profiles.locked &&
        !(profiles.available && profiles.active == null) &&
        !(profiles.active?.hasPin ?? false),
    key: services.sync.pushKey,
    give: (key) => channel.invokeMethod<void>('textKey', {'key': key}),
  );
  account.addListener(text.update);
  profiles.addListener(text.update);
  services.addListener(text.update);
  services.sync.events.listen((_) => text.update());
  // A key of a new epoch comes without an event of its own.
  AppLifecycleListener(onHide: text.update);
  unawaited(
    account.restored().then((_) {
      restored = true;
      text.update();
    }),
  );
}
