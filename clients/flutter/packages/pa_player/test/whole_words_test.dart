// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/src/l10n/pa_player_strings.dart';
import 'package:pa_player/src/ui/whole_words.dart';

/// BUG-813: in the sheet of a TV «Синхронизация субтитров» was broken inside
/// its first word.
void main() {
  Future<RenderParagraph> lay(
    WidgetTester t,
    String text,
    double width, {
    double scale = 1,
    double? between,
  }) async {
    await t.pumpWidget(
      MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(scale)),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox(
              width: width,
              child: WholeWords(
                text,
                maxLines: 2,
                style: TextStyle(fontSize: 15, letterSpacing: between),
              ),
            ),
          ),
        ),
      ),
    );
    return t.renderObject(find.byType(RichText));
  }

  /// Every word stands on one line.
  void whole(RenderParagraph p, String text) {
    var at = 0;
    for (final word in text.split(' ')) {
      final boxes = p.getBoxesForSelection(
        TextSelection(baseOffset: at, extentOffset: at + word.length),
      );
      expect(boxes.map((b) => b.top).toSet(), hasLength(1), reason: word);
      at += word.length + 1;
    }
    expect(p.didExceedMaxLines, isFalse, reason: text);
  }

  testWidgets('a word is never broken, in any language', (t) async {
    for (final lang in ['en', 'ru', 'uk']) {
      final text = PaPlayerStrings.forLocale(Locale(lang)).subtitleDelay;
      // The letters of the test font are squares: as wide as they are high.
      final longest = text
          .split(' ')
          .map((w) => w.length)
          .reduce((a, b) => a > b ? a : b);
      final room = longest * 15 * .8;
      whole(await lay(t, text, room), text);
      whole(await lay(t, text, room * 1.3, scale: 1.3), text);
      // The space between letters stays as it is when they get smaller.
      whole(await lay(t, text, room + longest, between: 1.2), text);
    }
  });

  testWidgets('with room enough it is the size asked for', (t) async {
    final p = await lay(t, 'Size', 200);
    expect(p.text.style?.fontSize, 15);
  });
}
