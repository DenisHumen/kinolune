// SPDX-License-Identifier: MPL-2.0
//
// The large-text suite (support/text_scale_screens.dart) runs as one file per
// locale and surface group, the layout suite (support/l10n_layout_screens.dart)
// as one file per locale, so that the test runner spreads them over workers.
// This test fails if a surface is in no group or a locale or group has no
// file, so the split never drops checks.

import 'dart:io';
import 'dart:ui' show Locale;

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/l10n/l10n.dart';

import 'support/l10n_layout_screens.dart';
import 'support/text_scale_screens.dart';

String _fileTag(Locale l) => localeTag(l).toLowerCase().replaceAll('-', '_');

void main() {
  test('every large-text surface is in exactly one group', () {
    final grouped = [for (final g in textScaleShards.values) ...g];
    expect(grouped.toSet().length, grouped.length);
    expect(grouped.toSet(), textScaleSurfaces.toSet());
  });

  test('every large-text locale and group has a test file', () {
    for (final locale in textScaleLocales) {
      for (final shard in textScaleShards.keys) {
        final file = File(
          'test/text_scale_${_fileTag(locale)}_${shard}_test.dart',
        );
        expect(file.existsSync(), isTrue, reason: file.path);
        expect(
          file.readAsStringSync().replaceAll(RegExp(r'\s'), ''),
          contains(
            "textScaleTests(constLocale('${localeTag(locale)}'),"
            "textScaleShards['$shard']!)",
          ),
          reason: file.path,
        );
      }
    }
  });

  test('every locale of the TV mode sizes has a test file', () {
    for (final locale in tvModeSizeLocales) {
      final file = File('test/tv_mode_size_${_fileTag(locale)}_test.dart');
      expect(file.existsSync(), isTrue, reason: file.path);
      expect(
        file.readAsStringSync(),
        contains("tvModeSizeTests(const Locale('${localeTag(locale)}'))"),
        reason: file.path,
      );
    }
  });

  test('every layout locale has a test file', () {
    for (final locale in l10nLayoutLocales) {
      final file = File('test/l10n_layout_${_fileTag(locale)}_test.dart');
      expect(file.existsSync(), isTrue, reason: file.path);
      expect(
        file.readAsStringSync(),
        contains('l10nLayoutTests('),
        reason: file.path,
      );
    }
  });
}
