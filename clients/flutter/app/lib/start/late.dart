// SPDX-License-Identifier: MPL-2.0
//
// UI-076: a service that opens after the first screen.

import 'dart:async';

/// The place of a service that is still being opened. What asks for it by
/// then waits ([future]) instead of being told that there is none.
class Late<T extends Object> {
  final _joined = Completer<T>();
  T? _value;

  /// Null until [attach].
  T? get value => _value;

  Future<T> get future => _joined.future;

  /// Puts the service in its place, once.
  void attach(T service) {
    if (_value != null) return;
    _value = service;
    _joined.complete(service);
  }

  /// A stream of the service; listened to before [attach], it begins then.
  Stream<R> follow<R>(Stream<R> Function(T service) of) {
    if (_value case final service?) return of(service);
    return Stream.multi((c) {
      StreamSubscription<R>? sub;
      var cancelled = false;
      unawaited(
        future.then((service) {
          if (cancelled) return;
          sub = of(service).listen(c.add, onError: c.addError, onDone: c.close);
        }),
      );
      c.onCancel = () {
        cancelled = true;
        return sub?.cancel();
      };
    });
  }
}
