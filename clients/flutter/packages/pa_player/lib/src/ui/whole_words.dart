// SPDX-License-Identifier: MPL-2.0
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// A short label that never breaks inside a word: «Синхронизация субтитров»
/// is two lines, and where its longest word is wider than the room the
/// letters get smaller, as far as [_least] of their size (BUG-813).
class WholeWords extends StatelessWidget {
  const WholeWords(this.text, {super.key, required this.style, this.maxLines});

  final String text;
  final TextStyle style;
  final int? maxLines;

  static const _least = .7;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final painter = TextPainter(
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      );
      final whole = DefaultTextStyle.of(context).style.merge(style);
      final asked = whole.fontSize ?? 14;
      double longest(double size) {
        var wide = 0.0;
        for (final word in text.split(' ')) {
          painter
            ..text = TextSpan(
              text: word,
              style: whole.copyWith(fontSize: size),
            )
            ..layout();
          wide = math.max(wide, painter.width.ceilToDouble());
        }
        return wide;
      }

      // Measured at every size: the space between letters may not shrink
      // with them.
      var size = asked;
      while (box.hasBoundedWidth &&
          size > asked * _least &&
          longest(size) > box.maxWidth) {
        size -= .25;
      }
      painter.dispose();
      return Text(
        text,
        maxLines: maxLines,
        overflow: TextOverflow.ellipsis,
        style: size == asked ? style : style.copyWith(fontSize: size),
      );
    },
  );
}
