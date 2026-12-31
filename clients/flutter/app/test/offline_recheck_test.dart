// SPDX-License-Identifier: MPL-2.0
//
// BUG-480: a network that came back without a word from the system.

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/offline/network_watch.dart';

void main() {
  test('offline is asked again until the network is back', () {
    fakeAsync((async) {
      final said = <List<ConnectivityResult>>[];
      var now = [ConnectivityResult.none];
      var asked = 0;
      final watch = OfflineRecheck(
        said.add,
        ask: () async {
          asked++;
          return now;
        },
      );
      watch.plugin([ConnectivityResult.wifi]);
      async.elapse(const Duration(minutes: 5));
      expect(asked, 0);

      watch.plugin([ConnectivityResult.none]);
      async.elapse(const Duration(seconds: 31));
      expect(asked, 2);
      // «Offline» is said once.
      expect(said, hasLength(2));

      now = [ConnectivityResult.wifi];
      async.elapse(const Duration(seconds: 15));
      expect(said.last, [ConnectivityResult.wifi]);
      final before = asked;
      async.elapse(const Duration(minutes: 5));
      expect(asked, before);
      expect(said, hasLength(3));
    });
  });
}
