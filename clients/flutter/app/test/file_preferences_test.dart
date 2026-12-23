// SPDX-License-Identifier: MPL-2.0
//
// BUG-235: `preferences.json` survives overlapping writes and a write cut
// short: one write at a time, through a temporary file, and a damaged file
// is kept aside instead of being replaced by an empty one.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/services/preferences.dart';

/// A file whose writes finish when the test says so.
class _GatedFile implements File {
  _GatedFile(this._real, this._gate);

  final File _real;
  final _Gate _gate;

  @override
  String get path => _real.path;
  @override
  Directory get parent => _real.parent;
  @override
  Future<bool> exists() => _real.exists();
  @override
  Future<String> readAsString({Encoding encoding = utf8}) =>
      _real.readAsString(encoding: encoding);
  @override
  Future<File> rename(String newPath) => _real.rename(newPath);

  @override
  Future<File> writeAsString(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) async {
    _gate.targets.add(path);
    _gate.inFlight++;
    if (_gate.inFlight > _gate.most) _gate.most = _gate.inFlight;
    final c = Completer<void>();
    _gate.waiting.add(c);
    await c.future;
    await _real.writeAsString(contents, flush: flush);
    _gate.inFlight--;
    return this;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Gate {
  final waiting = <Completer<void>>[];
  final targets = <String>[];
  int inFlight = 0;
  int most = 0;

  /// Lets the writes finish, one after another, until [done] completes.
  Future<void> openUntil(Future<void> done) async {
    var over = false;
    unawaited(done.whenComplete(() => over = true));
    while (!over) {
      if (waiting.isNotEmpty) waiting.removeAt(0).complete();
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }
}

void main() {
  late Directory dir;
  late String path;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('kinolune-prefs');
    path = '${dir.path}/preferences.json';
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('a damaged file is kept aside, not replaced by an empty one', () async {
    const damaged = '{"ui_locale":"ru","onboarding_done":"tr';
    File(path).writeAsStringSync(damaged);
    final p = FilePreferences(path);
    expect(await p.read(Preferences.locale), isNull);
    expect(File(path).readAsStringSync(), damaged, reason: 'only read so far');
    await p.write('a', '1');
    expect(File('$path.bad').readAsStringSync(), damaged);
    expect(jsonDecode(File(path).readAsStringSync()), {'a': '1'});
    // Not again for a file that is fine.
    await p.write('a', '2');
    expect(File('$path.bad').readAsStringSync(), damaged);
  });

  test('writes never overlap; those that wait become one', () async {
    final gate = _Gate();
    await IOOverrides.runZoned(() async {
      final p = FilePreferences(path);
      final all = Future.wait([
        for (var i = 0; i < 20; i++) p.write('eq', '$i' * (20 - i)),
      ]);
      await gate.openUntil(all);
    }, createFile: (path) => _GatedFile(Zone.root.run(() => File(path)), gate));
    expect(gate.most, 1, reason: 'one write at a time');
    expect(gate.waiting, isEmpty);
    expect(gate.targets.length, lessThan(20));
    expect(
      gate.targets,
      everyElement(isNot(path)),
      reason: 'the file itself is never truncated',
    );
    expect(jsonDecode(File(path).readAsStringSync()), {'eq': '19'});
  });

  test('a finished write is on the disk', () async {
    final p = FilePreferences(path);
    // A second write while the first one is running waits for its own.
    final first = p.write('a', '1');
    await p.write('b', '2');
    expect(jsonDecode(File(path).readAsStringSync()), {'a': '1', 'b': '2'});
    await first;
    await p.write('a', null);
    expect(await FilePreferences(path).read('a'), isNull);
    expect(await FilePreferences(path).read('b'), '2');
    expect(dir.listSync().map((f) => f.uri.pathSegments.last), [
      'preferences.json',
    ]);
  });

  test('first reads and writes at once share one map', () async {
    File(path).writeAsStringSync('{"old":"1"}');
    final p = FilePreferences(path);
    await Future.wait([p.write('a', '1'), p.read('old'), p.write('b', '2')]);
    expect(jsonDecode(File(path).readAsStringSync()), {
      'old': '1',
      'a': '1',
      'b': '2',
    });
  });
}
