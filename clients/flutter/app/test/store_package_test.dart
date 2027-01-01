// SPDX-License-Identifier: MPL-2.0
//
// PKG-007: the data of the Microsoft Store package.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:kinolune/platform/store_package.dart';

class _System extends PathProviderPlatform {
  _System(this.data);
  final String? data;
  var asked = 0;

  @override
  Future<String?> getApplicationSupportPath() async {
    asked++;
    return data;
  }

  @override
  Future<String?> getDownloadsPath() async => 'downloads';
}

void main() {
  late Directory tmp;
  late Directory old;
  late String home;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('kinolune-package-');
    old = await Directory(p.join(tmp.path, 'old')).create();
    home = p.join(tmp.path, 'Packages', 'Kinolune_x');
  });
  tearDown(() => tmp.delete(recursive: true));

  File at(String root, List<String> parts) => File(p.joinAll([root, ...parts]));

  Future<void> write(List<String> parts, String text) async {
    final file = at(old.path, parts);
    await file.create(recursive: true);
    await file.writeAsString(text);
  }

  test('a new user starts in the folder of the package', () async {
    final paths = StorePackagePaths(home: home, system: _System(null));
    final data = await paths.getApplicationSupportPath();
    expect(data, p.join(home, 'LocalState', 'Kinolune'));
    expect(Directory(data!).listSync(), isEmpty);
    final cache = await paths.getApplicationCachePath();
    expect(cache, p.join(home, 'LocalCache', 'Kinolune'));
    expect(Directory(cache!).existsSync(), isTrue);
    expect(await paths.getDownloadsPath(), 'downloads');
  });

  test('the library of the installed version comes over once', () async {
    await write(['kinolune-core.db'], 'library');
    await write(['kinolune-core.db-wal'], 'journal');
    await write(['sync', 'keys'], 'keys');
    await write(['downloads', 'offline', 'film.mkv'], 'gigabytes');
    final system = _System(old.path);
    final paths = StorePackagePaths(home: home, system: system);
    // Many ask at the same time at the start.
    final asked = await Future.wait([
      for (var i = 0; i < 3; i++) paths.getApplicationSupportPath(),
    ]);
    final data = asked.toSet().single!;
    expect(system.asked, 1);
    expect(at(data, ['kinolune-core.db']).readAsStringSync(), 'library');
    expect(at(data, ['kinolune-core.db-wal']).readAsStringSync(), 'journal');
    expect(at(data, ['sync', 'keys']).readAsStringSync(), 'keys');
    expect(Directory(p.join(data, 'downloads')).existsSync(), isFalse);
    expect(at(old.path, ['kinolune-core.db']).existsSync(), isTrue);

    await write(['kinolune-core.db'], 'newer');
    final next = StorePackagePaths(home: home, system: _System(old.path));
    expect(await next.getApplicationSupportPath(), data);
    expect(at(data, ['kinolune-core.db']).readAsStringSync(), 'library');
  });

  test('a copy that was cut short begins again', () async {
    await write(['kinolune-core.db'], 'library');
    final half = at(home, ['LocalState', 'Kinolune.coming', 'half']);
    await half.create(recursive: true);
    final data = await StorePackagePaths(
      home: home,
      system: _System(old.path),
    ).getApplicationSupportPath();
    expect(at(data!, ['half']).existsSync(), isFalse);
    expect(at(data, ['kinolune-core.db']).existsSync(), isTrue);
  });

  test('this program is in no package of its own', () {
    expect(ownPackageFamily(), isNull);
  }, skip: !Platform.isWindows);
}
