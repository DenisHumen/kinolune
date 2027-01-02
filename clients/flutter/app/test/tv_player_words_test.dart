// SPDX-License-Identifier: MPL-2.0
//
// BUG-813: the words under the buttons of the player of a TV are whole in the
// letters of the app.

import 'dart:io';

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/theme/kinolune_theme.dart' show kFontFamily;
import 'package:material_ui/material_ui.dart';
// The panel is made by the player alone.
// ignore: implementation_imports
import 'package:pa_player/src/l10n/pa_player_strings.dart';
// ignore: implementation_imports
import 'package:pa_player/src/video/tv/tv_panel.dart';

import 'support/test_app.dart';

void main() {
  setUpAll(loadAppFonts);

  // Without the letters of the app every letter is a square.
  final letters = File(
    '../../../design/flutter/pa_design/fonts/InterVariable.ttf',
  ).existsSync();

  // DSN-082: the word stands over the button the remote is on.
  for (final scale in [1.0, 1.3]) {
    testWidgets('«Next episode» and its neighbours are whole, x$scale', (
      t,
    ) async {
      for (final lang in ['en', 'ru', 'uk']) {
        final l = PaPlayerStrings.forLocale(Locale(lang));
        for (final word in [l.subtitles, l.audio, l.nextEpisode]) {
          await t.pumpWidget(
            MaterialApp(
              theme: ThemeData(fontFamily: kFontFamily),
              home: MediaQuery(
                data: MediaQueryData(textScaler: TextScaler.linear(scale)),
                child: Scaffold(
                  body: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      TvPanelAction(
                        key: ValueKey(word),
                        button: const Focus(
                          autofocus: true,
                          child: SizedBox.square(dimension: 44),
                        ),
                        word: word,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
          await t.pump();
          final p = t.renderObject<RenderParagraph>(find.byType(RichText));
          expect(p.didExceedMaxLines, isFalse, reason: '$lang: $word');
          expect(
            p.getMaxIntrinsicWidth(double.infinity),
            lessThanOrEqualTo(p.size.width + .5),
            reason: '$lang: $word',
          );
        }
      }
    }, skip: !letters);
  }
}
