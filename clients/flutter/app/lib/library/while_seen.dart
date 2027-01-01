// SPDX-License-Identifier: MPL-2.0

import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';

import '../services/app_services.dart';

/// [read] for the page of [context], not read again while nobody sees it: a
/// film saves its place every couple of seconds, and each save would ask
/// every page under the player once more. A change that came meanwhile is
/// read once when the page is seen again; what it shows stays until then.
///
/// [read] makes a new stream each time, which gives the present state first.
/// While [kept] is true a page opened from this one shows the same data, and
/// it is followed as if it were seen.
Stream<T> whileSeen<T>(
  BuildContext context,
  Stream<T> Function() read, {
  ValueListenable<bool>? kept,
}) {
  final services = Services.read(context);
  // Off in a hidden section and under a page or a player that covers this one.
  final ticker = TickerMode.getValuesNotifier(context);
  bool wanted() => ticker.value.enabled || (kept?.value ?? false);
  return Stream.multi((c) {
    StreamSubscription<T>? sub;
    void listen() => sub = read().listen(c.add, onError: c.addError);

    void changed() {
      if (wanted()) return;
      unawaited(sub?.cancel());
      sub = null;
    }

    void seen() {
      if (wanted() && sub == null) listen();
    }

    listen();
    final changes = services.libraryChanges().listen(
      (_) => changed(),
      onError: (Object _) {},
    );
    ticker.addListener(seen);
    kept?.addListener(seen);
    // Not waited for: a widget test cannot wait for the root zone's future.
    c.onCancel = () {
      ticker.removeListener(seen);
      kept?.removeListener(seen);
      unawaited(changes.cancel());
      unawaited(sub?.cancel());
    };
  });
}
