// SPDX-License-Identifier: MPL-2.0
//
// UI-076: a service that opens after the first screen.

import 'dart:async';

/// The place of a service that is still being opened. What asks for it by
/// then waits ([future]) instead of being told that there is none.
class Late<T extends Object> {
  final _joined = Completer<T>();
  T? _value;
  bool _standIn = false;

  /// Null until [attach] or [giveUp].
  T? get value => _value;

  /// Nobody waits any more, but the service itself is not there: it failed
  /// or has not answered yet.
  bool get standIn => _standIn;

  /// The service, or what stands in for it.
  Future<T> get future => switch (_value) {
    final v? => Future.value(v),
    null => _joined.future,
  };

  /// Puts the service in its place, once; also after [giveUp]. False when
  /// there is one already.
  bool attach(T service) {
    if (_value != null && !_standIn) return false;
    _standIn = false;
    _put(service);
    return true;
  }

  /// [none] answers from now on, until the service comes after all.
  void giveUp(T none) {
    if (_value != null) return;
    _standIn = true;
    _put(none);
  }

  void _put(T service) {
    _value = service;
    if (!_joined.isCompleted) _joined.complete(service);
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
