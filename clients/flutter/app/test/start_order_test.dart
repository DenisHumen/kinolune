// SPDX-License-Identifier: MPL-2.0
//
// UI-076: the rule of the start, checked on the source: before `runApp` the
// app waits only for what is on the list here. If this test failed because
// a new service is awaited in main.dart, lib/start/ or `initFirst`: open
// it in lib/start/join_services.dart instead (docs/dev/app-start.md). A
// name goes on the list only if it reads this device and nothing else: no
// network, no keychain, no service that may not answer.
//
// What the functions on the list do inside is checked by running them:
// test/start_hang_test.dart.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Every `await` of [source]: the name it stands before (`a.b`), or, for any
/// other form (`await (a, b).wait`, `await for`), the text after it, which
/// is on no list.
List<String> _awaited(String source) => [
  for (final m in RegExp(
    r'\bawait\b\s*(for\b|[\w.?!]+|[^;]{0,60})',
  ).allMatches(source.replaceAll(RegExp('//.*'), '')))
    m[1]!.replaceAll(RegExp(r'\s+'), ' '),
];

/// The text of [file] from [from] to the closing brace of that function at
/// [indent].
String _function(String file, String from, {String indent = ''}) {
  final text = File(file).readAsStringSync().replaceAll('\r\n', '\n');
  final start = text.indexOf(from);
  expect(start, isNonNegative, reason: '$from is not in $file');
  final end = text.indexOf('\n$indent}\n', start);
  return text.substring(start, end);
}

List<String?> _steps(String source) => [
  for (final m in RegExp(r"\bstep\(\s*'([\w.]+)'").allMatches(source)) m[1],
];

void main() {
  test('every form of await is seen', () {
    expect(
      _awaited('''
        await a.b(); // await comment
        await (c(), d).wait;
        await for (final x in y) {}
        await
            e();
      '''),
      ['a.b', '(c(), d).wait', 'for', 'e'],
    );
  });

  test('main() shows the screen before it opens the services', () {
    expect(_awaited(_function('lib/main.dart', 'Future<void> main(')), [
      'startUp',
      '_show', // Home; the services join after it.
      'joinServices',
      'followServices',
    ]);
    expect(
      _function('lib/main.dart', 'Future<void> _show('),
      // Not `unawaited`.
      isNot(contains(RegExp(r'\bawait\b'))),
    );
  });

  test('before the screen: the device and the library', () {
    expect(_awaited(_function('lib/main.dart', '\nstartUp(')), [
      'readStartDevice',
      'openDemo', // Made-up data only.
      '_openApp',
      'start.first',
      'FolderAccess.soon', // A quarter of a second at most, iOS only.
    ]);
    final device = _function(
      'lib/start/start_device.dart',
      'Future<StartDevice> readStartDevice(',
    );
    expect(_awaited(device), [
      'StartTrace.instance.step',
      'StartTrace.instance.step',
    ]);
    expect(_steps(device), ['device', 'glass']);
    // What is asked at once in the step `device`.
    final asked = RegExp(
      r'=> \((.*?)\)\.wait',
      dotAll: true,
    ).firstMatch(device.replaceAll(RegExp('//.*'), ''))![1]!;
    expect([for (final part in asked.split(',')) part.trim()]..remove(''), [
      'detectFormFactor()',
      'detectPerformanceProfile()',
      'getApplicationSupportDirectory()',
    ]);
  });

  test('opening the library waits for nothing else', () {
    final open = _function('lib/main.dart', 'Future<AppStart> _openApp(');
    expect(_awaited(open), ['trace.step', 'openLibraryOrAsk', 'trace.step']);
    expect(_steps(open), ['diagnostics', 'artwork']);
    expect(
      _awaited(
        _function('lib/main.dart', 'Future<ImageCacheControl?> _openArtwork('),
      ),
      ['getApplicationCacheDirectory', 'RustArtworkCache.open'],
    );
    final library = _function(
      'lib/start/open_library.dart',
      'Future<OpenedLibrary> openLibraryOrAsk(',
    );
    expect(_awaited(library), [
      'StartTrace.instance.step', // The library itself.
      'canRestorePreMigrationCopy', // Only when it did not open, and below.
      'repairAppLibrary',
      'retry.future',
    ]);
    expect(_steps(library), ['library.open']);
    expect(
      _awaited(
        _function(
          'lib/diagnostics/core_diagnostics.dart',
          'Future<Diagnostics> startDiagnostics(',
        ),
      ),
      ['RustLibrary.ensureInitialized'],
    );
  });

  test('the first screen waits for settings, profiles and sources only', () {
    final steps = _function(
      'lib/start/app_start.dart',
      'Future<void> first(',
      indent: '  ',
    );
    // The window of the TV mode first: it is over the screen before the rest.
    expect(_steps(steps), ['tv_mode', 'services.first']);
    expect(_awaited(steps), hasLength(2), reason: 'only the steps above');
    final init = _function(
      'lib/services/app_services.dart',
      'Future<void> initFirst(',
      indent: '  ',
    );
    expect(_awaited(init).toSet().difference({'preferences.read'}), {
      '_syncMetadataLanguage', // Tells the open library a language.
      'twitch.initLocal', // Settings.
      'continueHidden.load', // Settings.
      '_loadAdvancedSettingsGroups', // Settings.
      'systemTransparency.start', // A quarter of a second at most.
      'ownMusicEngine.load', // A setting.
      'AndroidExclusiveDevice.probe', // One question to Android, no waiting.
      'music.setAudioProfile', // No player yet: keeps the values.
      '_loadProfile', // The library.
      'profileControl.init', // The library.
      '_loadPlaybackSettings', // Settings.
      'library.sources', // The library.
    });
  });
}
