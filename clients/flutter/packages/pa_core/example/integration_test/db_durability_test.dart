// SPDX-License-Identifier: MPL-2.0
// LIB-030 (1): the library database keeps writes the way the core expects
// on this OS — WAL journal, `synchronous = NORMAL` outside durable writes,
// automatic checkpoints, and a checkpoint that empties the log. Runs as a
// real app (bundled libpa_frb):
//   flutter test integration_test/db_durability_test.dart -d linux
//   (or an Android device/emulator, an iOS simulator/device)
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:pa_core/pa_core.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async => RustLib.init());

  testWidgets('the library database keeps writes through a WAL log', (
    tester,
  ) async {
    final dir = await Directory.systemTemp.createTemp('kinolune-db-');
    addTearDown(() => dir.delete(recursive: true));
    final db = '${dir.path}${Platform.pathSeparator}library.db';
    final library = await CoreLibrary.open(path: db);

    final s = await library.dbSettings();
    expect(s.journalMode, 'wal');
    expect(s.synchronous, 1, reason: 'NORMAL outside durable writes');
    expect(s.walAutocheckpoint, greaterThan(0));
    expect(
      s.checkpointFullfsync,
      isTrue,
      reason: 'checkpoints use F_FULLFSYNC',
    );
    expect(s.sqliteVersion, matches(RegExp(r'^\d+\.\d+\.\d+')));
    // ignore: avoid_print
    print(
      'LIB-030 ${Platform.operatingSystem}: sqlite ${s.sqliteVersion}, '
      'fullfsync ${s.fullfsync}, checkpoint_fullfsync ${s.checkpointFullfsync}',
    );

    await library.createCollection(name: 'Durability check');
    expect(await library.checkpoint(), isTrue);
    final wal = File('$db-wal');
    expect(
      !wal.existsSync() || wal.lengthSync() == 0,
      isTrue,
      reason: 'the checkpoint empties the log',
    );
    // The write left the connection as it was.
    expect((await library.dbSettings()).synchronous, 1);
  });
}
