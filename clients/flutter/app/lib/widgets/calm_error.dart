// SPDX-License-Identifier: MPL-2.0
//
// DSN-042: an inline error in the v2 style — a small status mark and the
// words in the text colour, like the full [ErrorView] after DSN-030. Red
// text stays for destructive actions («Удалить») only.

import 'package:material_ui/material_ui.dart';

import '../theme/kinolune_theme.dart';

/// A line (or a few) saying what went wrong, calmly.
class CalmErrorText extends StatelessWidget {
  const CalmErrorText(
    this.text, {
    super.key,
    this.textKey,
    this.style,
    this.maxLines,
    this.overflow,
  });

  final String text;

  /// Key of the [Text] itself (tests read its words).
  final Key? textKey;

  /// The text style; its colour is replaced by the text colour.
  final TextStyle? style;
  final int? maxLines;
  final TextOverflow? overflow;

  @override
  Widget build(BuildContext context) {
    final base = style ?? Theme.of(context).textTheme.bodySmall;
    final size = (base?.fontSize ?? 13) + 2;
    // Of its own: a screen reader read it before what it is about.
    return Semantics(
      container: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ExcludeSemantics(
            child: Padding(
              padding: const EdgeInsets.only(top: 1, right: 8),
              child: Icon(
                Icons.error_outline_rounded,
                size: size,
                color: KColors.statusProblem,
              ),
            ),
          ),
          Flexible(
            child: Text(
              text,
              key: textKey,
              maxLines: maxLines,
              overflow: overflow,
              style: base?.copyWith(color: KColors.textSecondary),
            ),
          ),
        ],
      ),
    );
  }
}
