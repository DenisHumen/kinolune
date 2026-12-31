// SPDX-License-Identifier: MPL-2.0
//
// BUG-289: a viewer picks a track by "Русский", not by "rus (subrip)".
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/src/l10n/track_names.dart';

void main() {
  const ru = PaPlayerStrings.ru;
  String label(String? language, [String? title]) => ru.trackLabel(
    MediaTrack(id: '1', language: language, title: title, codec: 'subrip'),
  );

  test('the language is a word of the app language', () {
    expect(label('rus'), 'Русский');
    expect(label('ja'), 'Японский');
    expect(label('pt-BR'), 'Португальский (BR)');
    expect(trackLanguageName('jpn', 'en'), 'Japanese');
    expect(trackLanguageName('jpn', 'uk'), 'Японська');
    expect(label('tam'), 'tam', reason: 'unknown: the tag is all we have');
    expect(label('und'), 'Дорожка 1');
    expect(label('auto'), 'Дорожка 1');
    expect(label(null), 'Дорожка 1');
  });

  test('languages have a name in each language of the app', () {
    for (final code in ['rus', 'eng', 'heb', 'ind', 'hrv', 'vie']) {
      for (final ui in ['en', 'ru', 'uk']) {
        expect(trackLanguageName(code, ui), isNot(code), reason: '$code $ui');
      }
    }
  });

  test('the title adds to the language and does not repeat it', () {
    expect(label('rus', 'AniLibria'), 'Русский · AniLibria');
    expect(label('eng', 'English'), 'Английский');
    expect(label('eng', 'English (SDH)'), 'Английский · SDH');
    expect(label('rus', 'Русский - Дубляж'), 'Русский · Дубляж');
    expect(label('eng', 'French dub'), 'Английский · French dub');
    expect(label(null, 'Director'), 'Director');
  });

  test('a subtitle file names its language', () {
    expect(subtitleFileLanguage('Night Ferry S01E01.fr.srt'), 'fr');
    expect(subtitleFileLanguage('Film.2020.en.forced.srt'), 'en');
    expect(subtitleFileLanguage('Film.2020.pt-BR.srt'), 'pt-BR');
    expect(subtitleFileLanguage('Film.srt'), isNull);
    expect(subtitleFileLanguage('It.srt'), isNull);
    expect(subtitleFileLanguage('Film.WEB.DDP.srt'), isNull);
  });

  test('a mark in the title is not said again', () {
    const sdh = MediaTrack(id: '2', language: 'eng', title: 'SDH');
    expect(PaPlayerStrings.en.trackLabel(sdh), 'English · SDH');
  });

  test('codecs have their usual names', () {
    expect(trackCodecName('subrip'), 'SRT');
    expect(trackCodecName('hdmv_pgs_subtitle'), 'PGS');
    expect(trackCodecName('eac3'), 'E-AC-3');
    expect(trackCodecName('pcm_s24le'), 'PCM');
    expect(trackCodecName('aac'), 'AAC');
    expect(trackCodecName(null), isNull);
  });
}
