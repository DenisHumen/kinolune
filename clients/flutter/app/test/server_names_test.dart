// SPDX-License-Identifier: MPL-2.0
//
// BUG-761: the name the owner gave a server reaches the source of every
// device; a name written by hand there stays.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/sources/server_family.dart';
import 'package:kinolune/sources/server_names.dart';
import 'package:kinolune/sources/source_manager.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<(AppServices, String)> open(String name) async {
    final lib = FakeLibrary();
    final manager = FakeSourceManager(lib);
    final id = (await manager.create(
      SourceDraft(
        type: SourceType.kinolune,
        name: name,
        address: 'https://nas:8487',
      ),
    )).id;
    final s = AppServices(
      library: lib,
      secureStore: MemorySecureStore(),
      sourceManager: manager,
    );
    await s.init();
    return (s, id);
  }

  FamilyServer server(String id, String? said) => FamilyServer(
    sourceId: id,
    name: '',
    address: 'https://nas:8487',
    state: FamilyServerState.online,
    ownName: said,
  );

  test('the name nobody chose gives way, and follows from then on', () async {
    final (s, id) = await open('Kinolune');
    String name() => s.managedSource(id)!.name;
    for (final said in [null, '', '84c11fbfd11f']) {
      await takeServerNames(s, [server(id, said)]);
      expect(name(), 'Kinolune', reason: '$said');
    }
    await takeServerNames(s, [server(id, 'Living room')]);
    expect(name(), 'Living room');
    await takeServerNames(s, [server(id, 'Cinema')]);
    expect(name(), 'Cinema');
  });

  test('a name written by hand stays', () async {
    final (s, id) = await open('Upstairs');
    await takeServerNames(s, [server(id, 'Cinema')]);
    await takeServerNames(s, [server(id, 'Living room')]);
    expect(s.managedSource(id)!.name, 'Upstairs');
  });
}
