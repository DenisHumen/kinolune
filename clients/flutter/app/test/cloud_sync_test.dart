// SPDX-License-Identifier: MPL-2.0
//
// SUB-012: cloud sync rounds get a fresh `sync` service token of the
// signed-in account and run only while turned on; the account screen
// shows the switch and the status.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/sync/cloud_sync_controller.dart';

void main() {
  test('rounds run only when on, with the account and a sync token', () async {
    final sync = FakeDeviceSync.demo();
    final c = CloudSyncController(
      sync: sync,
      accountId: () => 'acc-1',
      syncToken: () async => 'svc-sync',
      baseUrl: () => Uri.parse('https://api.example.org'),
    );
    await c.load();
    await c.runNow();
    expect(sync.cloudRounds, isEmpty, reason: 'off: no round');
    await c.setEnabled(true);
    expect(sync.cloudRounds.single, (
      Uri.parse('https://api.example.org'),
      'acc-1',
      'svc-sync',
    ));
    expect(c.state.enabled, isTrue);
    expect(c.state.lastSync, isNotNull);
    await c.setEnabled(false);
    await c.runNow();
    expect(sync.cloudRounds, hasLength(1));
    c.dispose();
  });
}
