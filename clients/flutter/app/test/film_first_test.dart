// SPDX-License-Identifier: MPL-2.0
//
// BUG-750: the core is told that a film is open and that the network is
// mobile data; what was put off is read once mobile data is over.

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/start/film_first.dart';

void main() {
  test('a film and mobile data are told, each change once', () {
    final told = <(bool, bool)>[];
    var free = 0;
    final open = ValueNotifier(false);
    final first = FilmFirst(
      watching: open,
      tell: ({required watching, required metered}) =>
          told.add((watching, metered)),
      free: () => free++,
    );
    first
      ..network([ConnectivityResult.wifi])
      ..network([ConnectivityResult.mobile])
      ..network([ConnectivityResult.mobile]);
    open.value = true;
    expect(free, 0);
    first.network([ConnectivityResult.wifi, ConnectivityResult.mobile]);
    open.value = false;
    expect(told, [
      (false, false),
      (false, true),
      (true, true),
      (true, false),
      (false, false),
    ]);
    expect(free, 1);

    first.dispose();
    open.value = true;
    expect(told, hasLength(5));
  });
}
