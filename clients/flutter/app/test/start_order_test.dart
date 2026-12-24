// SPDX-License-Identifier: MPL-2.0
//
// UI-076: the rule of the start, checked on the source: before `runApp` the
// app waits only for what is on the list here. If this test failed because
// a new service is awaited in main(), app_start.dart or `initFirst`: open
// it in lib/start/join_services.dart instead (docs/dev/app-start.md). A
// name goes on the list only if it reads this device and nothing else: no
// network, no keychain, no service that may not answer.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// What `await` stands before in [source], without arguments: `a.b`.
List<String> _awaited(String source) => [
  for (final m in RegExp(
    r'\bawait\s+([\w.?!]+)',
  ).allMatches(source.replaceAll(RegExp('//.*'), '')))
    m[1]!,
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

void main() {
  test('main() waits for the device and the library before the screen', () {
    final body = _function('lib/main.dart', 'Future<void> main(');
    final screen = body.indexOf('await _show(start.services');
    expect(screen, isNonNegative);
    expect(_awaited(body.substring(0, screen)), [
      'readStartDevice',
      'openDemo', // Made-up data only.
      '_openApp',
      'start.first',
      'FolderAccess.soon', // A quarter of a second at most, iOS only.
    ]);
    expect(_awaited(body.substring(screen)), [
      '_show', // Home; the services join after it.
      'joinServices',
      'followServices',
    ]);
  });

  test('opening the library waits for nothing else', () {
    expect(_awaited(_function('lib/main.dart', 'Future<AppStart> _openApp(')), [
      'trace.step',
      'openLibraryOrAsk',
      'trace.step',
    ]);
    expect(
      RegExp(r"trace\s*\.step\(\s*'(\w+)'")
          .allMatches(_function('lib/main.dart', 'Future<AppStart> _openApp('))
          .map((m) => m[1]),
      ['diagnostics', 'artwork'],
    );
    expect(
      _awaited(
        _function('lib/main.dart', 'Future<ImageCacheControl?> _openArtwork('),
      ),
      ['getApplicationCacheDirectory', 'RustArtworkCache.open'],
    );
  });

  test('the first screen waits for settings, profiles and sources only', () {
    final steps = _function(
      'lib/start/app_start.dart',
      'Future<void> first(',
      indent: '  ',
    );
    expect(RegExp(r"step\(\s*'([\w.]+)'").allMatches(steps).map((m) => m[1]), [
      'services.first',
      'tv_mode',
    ]);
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
      'systemTransparency.start', // Asks the system once.
      'music.setAudioProfile', // No player yet: keeps the values.
      '_loadProfile', // The library.
      'profileControl.init', // The library.
      '_loadPlaybackSettings', // Settings.
      'library.sources', // The library.
    });
  });
}
