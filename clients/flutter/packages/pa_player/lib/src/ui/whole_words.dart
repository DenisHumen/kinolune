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
      final asked = MediaQuery.textScalerOf(context);
      final painter = TextPainter(
        textDirection: Directionality.of(context),
        textScaler: asked,
        maxLines: 1,
      );
      final whole = DefaultTextStyle.of(context).style.merge(style);
      var longest = 0.0;
      for (final word in text.split(' ')) {
        painter
          ..text = TextSpan(text: word, style: whole)
          ..layout();
        longest = math.max(longest, painter.width.ceilToDouble());
      }
      painter.dispose();
      final fits = !box.hasBoundedWidth || longest <= box.maxWidth;
      final size = whole.fontSize ?? 14;
      return Text(
        text,
        maxLines: maxLines,
        overflow: TextOverflow.ellipsis,
        style: fits
            ? style
            : style.copyWith(
                fontSize: size * math.max(_least, box.maxWidth / longest),
              ),
      );
    },
  );
}
