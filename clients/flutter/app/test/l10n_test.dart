// SPDX-License-Identifier: MPL-2.0
//
// Localisation checks (UI-020). They run in CI with `flutter test`:
// * every key of app_en.arb is translated in app_ru.arb (and nothing extra),
//   placeholders match, Russian plurals have one/few/many;
// * app_en_XA.arb (pseudo-locale) is up to date with app_en.arb;
// * no hardcoded user-facing strings in lib/ (heuristic, see _hardcoded);
// * Russian plural forms and number formats.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/features/music/music_extras_settings.dart'
    show decibelsLabel;
import 'package:kinolune/l10n/l10n.dart';

import '../tool/pseudo_l10n.dart';

Map<String, dynamic> _arb(String locale) =>
    jsonDecode(File('lib/l10n/app_$locale.arb').readAsStringSync())
        as Map<String, dynamic>;

Set<String> _keys(Map<String, dynamic> arb) =>
    arb.keys.where((k) => !k.startsWith('@')).toSet();

/// Placeholder names used in an ICU message (`{name}` and `{name, plural…`).
/// A one-word answer of a select (`moon{moon}`) is a text, not a name.
Set<String> _placeholders(String message) => {
  for (final m in RegExp(
    message.contains(', select,') ? r'(?<!\w)\{(\w+)[,}]' : r'\{(\w+)[,}]',
  ).allMatches(message))
    m.group(1)!,
};

// ------------------------------------------------------------ hardcoded text

/// Files that legitimately contain English literals: generated l10n, demo
/// content (fictional titles), licence notices and product constants.
const _exempt = [
  'lib/l10n/',
  'lib/fakes/',
  'lib/branding.dart',
  'lib/licenses.dart',
  'lib/main.dart',
];

/// Widget arguments that are shown to the user.
final _uiArg = RegExp(
  r'''\b(Text|SelectableText|Tooltip)\(\s*(['"])((?:(?!\2).)*)\2'''
  r'''|\b(tooltip|label|labelText|hintText|helperText|errorText|title|subtitle|message|semanticLabel|semanticsLabel|dialogTitle|content)\s*:\s*(['"])((?:(?!\5).)*)\5''',
  dotAll: true,
);

/// Sentence-like literals anywhere: `'Capitalised lower…'` (not `'Noto Sans'`).
final _sentence = RegExp(r'''(['"])([A-Z][a-z]* [a-z][^'"]*)\1''');

/// Replaces [pattern] matches by their line breaks only, so line numbers stay.
String _blank(String code, RegExp pattern) => code.replaceAllMapped(
  pattern,
  (m) => '\n' * '\n'.allMatches(m.group(0)!).length,
);

bool _hasWords(String literal) {
  // Interpolations and escapes are not text.
  final text = literal
      .replaceAll(RegExp(r'\$\{[^}]*\}'), '')
      .replaceAll(RegExp(r'\$\w+'), '')
      .replaceAll(RegExp(r'\\.'), '');
  return RegExp('[A-Za-zА-Яа-яЁё]{2,}').hasMatch(text);
}

List<String> _hardcoded() {
  final found = <String>[];
  final files = Directory('lib')
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'));
  for (final f in files) {
    final path = f.path.replaceAll(r'\', '/');
    if (_exempt.any(path.startsWith)) continue;
    final lines = f.readAsLinesSync();
    // Drop comments and lines marked `// l10n-ignore`.
    var code = [
      for (final line in lines)
        line.contains('l10n-ignore') || line.trimLeft().startsWith('//')
            ? ''
            : line,
    ].join('\n');
    // Interpolations (may hold nested quotes) and log calls are not UI text.
    var prev = '';
    while (prev != code) {
      prev = code;
      code = _blank(code, RegExp(r'\$\{[^{}]*\}'));
    }
    code = _blank(code, RegExp(r'debugPrint\([^;]*\);', dotAll: true));
    int lineOf(int offset) => '\n'.allMatches(code.substring(0, offset)).length;
    for (final m in _uiArg.allMatches(code)) {
      final literal = m.group(3) ?? m.group(6)!;
      if (_hasWords(literal)) {
        found.add('$path:${lineOf(m.start) + 1}: ${m.group(0)!.trim()}');
      }
    }
    for (final m in _sentence.allMatches(code)) {
      if (lines[lineOf(m.start)].contains('Exception(')) continue;
      found.add('$path:${lineOf(m.start) + 1}: ${m.group(0)}');
    }
  }
  return found.toSet().toList()..sort();
}

void main() {
  group('ARB files', () {
    final en = _arb('en');
    final ru = _arb('ru');

    test('ru has exactly the keys of en', () {
      final missing = _keys(en).difference(_keys(ru));
      final extra = _keys(ru).difference(_keys(en));
      expect(missing, isEmpty, reason: 'Untranslated keys in app_ru.arb');
      expect(extra, isEmpty, reason: 'Keys missing from app_en.arb');
    });

    test('translations are non-empty and keep placeholders', () {
      for (final k in _keys(en)) {
        final r = ru[k] as String?;
        if (r == null) continue;
        expect(r.trim(), isNotEmpty, reason: k);
        expect(
          _placeholders(r),
          _placeholders(en[k] as String),
          reason: 'Placeholders differ in "$k"',
        );
      }
    });

    test('Russian plurals have one, few and many', () {
      for (final k in _keys(en)) {
        if (!(en[k] as String).contains(', plural,')) continue;
        final r = ru[k] as String;
        for (final form in ['one{', 'few{', 'many{', 'other{']) {
          expect(r, contains(form), reason: '"$k" lacks $form…}');
        }
      }
    });

    // QA-009: gen-l10n maps `=1` and `one` to the same form, so the later
    // one silently wins (an ICU syntax warning).
    test('no plural has both =1 and one', () {
      for (final locale in ['en', 'ru', 'uk']) {
        final arb = _arb(locale);
        for (final k in _keys(arb)) {
          final m = arb[k] as String;
          expect(
            m.contains('=1{') && m.contains(' one{'),
            isFalse,
            reason: 'app_$locale.arb "$k": =1 is overridden by one',
          );
        }
      }
    });

    // QA-009: "1 tracks" — a count shown before an English plural noun must
    // be a `plural` message (or written as "tracks: {count}").
    test('counts before English plural nouns use plural', () {
      // Counts that are never 1 (a PIN of at least 4 digits, HDR brightness).
      const neverOne = {'profilesPinTooShort', 'subtitlesHdrBrightnessValue'};
      for (final k in _keys(en)) {
        if (neverOne.contains(k)) continue;
        final meta = en['@$k'] as Map<String, dynamic>?;
        final placeholders =
            (meta?['placeholders'] as Map<String, dynamic>?) ?? const {};
        final message = en[k] as String;
        for (final MapEntry(key: name, value: p) in placeholders.entries) {
          final type = (p as Map<String, dynamic>)['type'];
          if (type != 'int' && type != 'num' && type != 'double') continue;
          if (message.contains('{$name, plural,')) continue;
          // A year is not a count ("year {year} matches").
          if (name.toLowerCase().contains('year')) continue;
          expect(
            RegExp('\\{$name\\} +[a-z]{2,}s\\b').hasMatch(message),
            isFalse,
            reason: '"$k": "{$name} …s" reads "1 …s"; use plural: $message',
          );
        }
      }
    });

    test('keys carry a feature prefix', () {
      const prefixes = [
        'common',
        // TV-005.
        'tvMode',
        // SUB-023.
        'achievement',
        // SUB-030.
        'installCount',
        'nav',
        'app',
        'shell',
        'home',
        // DSN-018.
        'forYou',
        'library',
        'music',
        'search',
        'detail',
        // PLAY-018.
        'discMenu',
        // PLAY-020, UI-048.
        'driveDisc',
        'show',
        'format',
        // DSN-054.
        'genre',
        'fixMatch',
        'devices',
        'twitch',
        'addSource',
        'sourceCredit',
        'sources',
        'settings',
        'subtitles',
        'about',
        'onboarding',
        'secrets',
        // SRV-016: Twitch on the user's own server.
        'serverTrash',
        'serverTwitch',
        'browser',
        'profiles',
        'offline',
        'outOfReach',
        // UI-058: «Films on another computer?».
        'tour',
        // PLAY-004: Settings → Languages and sound.
        'tracks',
        // PKG-018: in-app updates.
        'updates',
        // UI-026: in-app notice banners.
        'notice',
        // UI-027: typing on the TV from a phone; UI-050: its remote.
        'remote',
        // UI-025: personal media and the content type of a source.
        'person',
        'personal',
        'files',
        'sourceContent',
        // META-016: the review inbox «На проверку».
        'review',
        // UI-037: watched state on stills and posters.
        'watched',
        // MUS-018: audiobooks and their player.
        'audiobook',
        // UI-022: the macOS menu bar.
        'menu',
        // UI-018: the Downloads screen.
        'downloads',
        // UI-044: plain-language errors and «Всё ли в порядке».
        'error',
        'health',
        // UI-017: the Status screen.
        'status',
        // UI-047: the "just watch" mode of a profile.
        'justWatch',
        // SRV-021: setting up the own server from the app.
        'serverSetup',
        'serverMachine',
        'serverNight',
        'serverManage',
        'serverFamily',
        'serverCompat',
        // SRV-028: which folders of the server are open to it.
        'serverFolder',
        // SRV-013: reaching the own server outside the home.
        'serverOs',
        'serverRemote',
        // SRV-029: away from home, and what is closed.
        'serverAway',
        'serverMore',
        'serverSync',
        // PLAY-012: Google Cast and AirPlay.
        'cast',
        // LIB-027: uploading files into the library.
        'libUpload',
        // LIB-028: grey live cards of uploads on every device.
        'liveUpload',
        // UI-046: setting up a new device from the phone.
        'newDevice',
        // SYNC-011: Trakt.
        'trakt',
        // MUS-015: scrobbling and the equalizer.
        'scrobble',
        'eq',
        // SYNC-015: joining the family over the LAN.
        'family',
        // SUB-043: the devices of one account find each other.
        'findDevices',
        'joinPicture',
        'cloudNews',
        // UI-053: the availability indicator and «Состояние подключений».
        'availability',
        // DIST-032: Wi-Fi and network from Home.
        'network',
        // DIST-036: Kinolune OS updates on the device's own screen.
        'osUpdate',
        // NET-025: the Nextcloud sign-in.
        'nextcloud',
        // UI-057: when the next episode of an ongoing show airs.
        'airing',
        // UI-064: unpaired folder sync and the server's AniDB account.
        'ui064',
        // DSN-061: the TV mode (docs/design/tv-mode.md, appendix A).
        'tv',
        // SUB-016: the Kinolune+ paywall and its account row.
        'plus',
        // SUB-010: the web checkout of the subscription (full builds).
        'plusCheckout',
        // SUB-010: the Kinolune+ cloud account.
        'account',
        // META-042: the one-time notice about trace.moe frame search.
        'frameSearch',
        // META-043: which database each field of a title came from.
        'fieldSources',
        'sourceField',
        'sourceOpen',
        'sourceWikipedia',
        // UI-079: files opened from the Finder.
        'openFiles',
        // UI-039: uploading from a computer's browser into «Личное».
        'webUpload',
        // UI-082: a title handed over by another Apple device.
        'handoff',
        // PKG-013: the banner of the demo library.
        'demo',
        // MUS-014: the music library in the car.
        'carplay',
      ];
      for (final k in _keys(en)) {
        expect(
          prefixes.any((p) => k.startsWith(p)),
          isTrue,
          reason: '"$k" has no known feature prefix (add one to the list)',
        );
      }
    });

    test('pseudo-locale app_en_XA.arb is up to date', () {
      final expected = buildPseudoArb(File(enArbPath).readAsStringSync());
      expect(
        File(pseudoArbPath).readAsStringSync(),
        expected,
        reason: 'Run `dart run tool/pseudo_l10n.dart` in clients/flutter/app',
      );
    });
  });

  test('fractions follow the language (BUG-618)', () {
    final uk = lookupAppLocalizations(const Locale('uk'));
    final en = lookupAppLocalizations(const Locale('en'));
    expect(decibelsLabel(uk, 6), '+6,0 дБ'); // l10n-ignore
    expect(decibelsLabel(uk, -4), '−4,0 дБ'); // l10n-ignore
    expect(decibelsLabel(en, 4.5), '+4.5 dB');
  });

  test('no hardcoded user-facing strings in lib/', () {
    final found = _hardcoded();
    expect(
      found,
      isEmpty,
      reason:
          'Move these strings to lib/l10n/app_en.arb and app_ru.arb, or mark '
          'a non-translatable literal with `// l10n-ignore`:\n'
          '${found.join('\n')}',
    );
  });

  group('messages', () {
    final ru = lookupAppLocalizations(const Locale('ru'));
    final en = lookupAppLocalizations(const Locale('en'));

    test('Russian plural forms', () {
      expect(ru.libraryMovieCount(1), '1 фильм');
      expect(ru.libraryMovieCount(3), '3 фильма');
      expect(ru.libraryMovieCount(5), '5 фильмов');
      expect(ru.libraryMovieCount(11), '11 фильмов');
      expect(ru.libraryMovieCount(21), '21 фильм');
      expect(ru.libraryMovieCount(0), '0 фильмов');
      expect(ru.showEpisodeCount(2), '2 серии');
      expect(ru.showEpisodeCount(25), '25 серий');
      expect(ru.musicTrackCount(1), '1 трек');
      expect(ru.settingsScanFiles(3, 21), 'Сканирование… 3 из 21 файла');
      expect(ru.settingsScanFiles(3, 40), 'Сканирование… 3 из 40 файлов');
    });

    test('English plural forms', () {
      expect(en.libraryMovieCount(1), '1 title');
      expect(en.libraryMovieCount(14), '14 titles');
      expect(en.showSeasonCount(1), '1 season');
      expect(en.showSeasonCount(3), '3 seasons');
    });

    test('percentages follow the locale', () {
      expect(en.detailMatched(.92), 'Matched 92%');
      expect(ru.detailMatched(.92), 'Распознано на 92 %');
    });

    test('pseudo-locale accents and pads English', () {
      final xa = lookupAppLocalizations(kPseudoLocale);
      expect(xa.navHome, startsWith('[Ĥóɱé'));
      expect(xa.navHome.length, greaterThan(en.navHome.length));
      expect(xa.libraryMovieCount(2), contains('2'));
    });
  });
}
