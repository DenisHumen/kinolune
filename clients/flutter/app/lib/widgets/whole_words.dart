// SPDX-License-Identifier: MPL-2.0
//
// A title whose words are not cut in two (DSN-054): with large text on a
// narrow screen «Налаштування» does not fit a line, and Flutter breaks it in
// the middle of the word. Here the letters are made just small enough for
// the longest word; a title that fits is not touched.

import 'package:material_ui/material_ui.dart';

/// How large the title of a page grows with the text of the system. It is
/// large already: at three times its size it would take the screen from what
/// the page is about (iOS keeps its large titles the same way).
TextScaler headingScaler(BuildContext context) =>
    MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.7);

class WholeWords extends StatelessWidget {
  const WholeWords(
    this.text, {
    super.key,
    this.style,
    this.textAlign,
    this.heading = false,
  });

  /// The title of a page ([headingScaler]).
  final bool heading;

  final String text;
  final TextStyle? style;
  final TextAlign? textAlign;

  @override
  Widget build(BuildContext context) {
    final own = DefaultTextStyle.of(context).style.merge(style);
    final scaler = heading
        ? headingScaler(context)
        : MediaQuery.textScalerOf(context);
    return LayoutBuilder(
      builder: (context, box) {
        var widest = 0.0;
        if (box.maxWidth.isFinite) {
          for (final word in text.split(RegExp(r'[\s\-]+'))) {
            final p = TextPainter(
              text: TextSpan(text: word, style: own),
              textDirection: Directionality.of(context),
              textScaler: scaler,
              maxLines: 1,
            )..layout();
            if (p.width > widest) widest = p.width;
            p.dispose();
          }
        }
        // A point less: the line breaks at the exact width.
        final fits = widest <= box.maxWidth - 1 || widest == 0;
        return Text(
          text,
          textAlign: textAlign,
          textScaler: scaler,
          style: fits
              ? style
              : own.copyWith(
                  fontSize: own.fontSize! * (box.maxWidth - 1) / widest,
                ),
        );
      },
    );
  }
}
