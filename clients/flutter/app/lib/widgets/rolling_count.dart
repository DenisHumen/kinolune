// SPDX-License-Identifier: MPL-2.0
//
// A number that rolls to its new value the way Twitch's viewer count does
// (TWI-044): every changed character slides up (the number grew) or down
// (it fell) while the rest stays put, and the width moves smoothly from the
// old string to the new one, so "9 999 → 10 000" or "999,9 тыс. → 1 млн"
// never makes the neighbours jump. Digits are tabular, so a digit change
// alone keeps the width. Duration and curve are the `motion.count.roll`
// token (DSN-025, PaMotion). Reduce Motion (OS or app setting): the new
// value at once. Screen readers hear only the final number, never a frame
// in between.
//
// Built for viewer counts, but generic: any int, full ("12 345") or
// compact ("12,3 тыс.", "12.3K") in the UI language.

import 'dart:math' as math;
import 'dart:ui' show FontFeature, lerpDouble;

import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart' show NumberFormat;
import 'package:pa_design/pa_design.dart' show PaMotion, PaMotionTokens;

/// How long a roll takes by default: the `motion.count.roll` token.
final Duration rollingCountDuration =
    PaMotionTokens.standard.countRoll.duration;

/// [n] in the UI language [locale]: `12,345` / `12 345`, or with
/// [compact] `12.3K` / `12,3 тыс.`.
String formatCount(String locale, int n, {bool compact = false}) =>
    (compact
            ? NumberFormat.compact(locale: locale)
            : NumberFormat.decimalPattern(locale))
        .format(n);

class RollingCount extends StatefulWidget {
  const RollingCount({
    super.key,
    required this.value,
    this.compact = false,
    this.style,
    this.format,
    this.semanticsLabel,
    this.duration,
  });

  final int value;

  /// `12,3 тыс.` instead of `12 345` (ignored with [format]).
  final bool compact;

  /// Merged over the ambient [DefaultTextStyle]; digits are made tabular.
  final TextStyle? style;

  /// Overrides the locale formatting.
  final String Function(int value)? format;

  /// What a screen reader says for the shown text (e.g. "12 345
  /// viewers"); the text itself by default.
  final String Function(String text)? semanticsLabel;

  /// Overrides the `motion.count.roll` duration (Reduce Motion still wins).
  final Duration? duration;

  @override
  State<RollingCount> createState() => _RollingCountState();
}

class _RollingCountState extends State<RollingCount>
    with SingleTickerProviderStateMixin {
  late final AnimationController _roll = AnimationController(vsync: this)
    ..addStatusListener(_onStatus);

  /// The text before the running roll; null while still.
  String? _from;

  /// The roll goes up (the number grew).
  bool _up = true;

  /// The text the last build showed as final.
  String? _shown;

  String _text(BuildContext context, int v) =>
      widget.format?.call(v) ??
      formatCount(
        Localizations.maybeLocaleOf(context)?.toLanguageTag() ?? 'en',
        v,
        compact: widget.compact,
      );

  void _onStatus(AnimationStatus s) {
    if (s == AnimationStatus.completed && mounted) {
      setState(() => _from = null);
    }
  }

  /// The roll's duration in effect: zero under Reduce Motion.
  Duration _duration(PaMotion m) =>
      m.duration(widget.duration ?? m.tokens.countRoll.duration);

  @override
  void didUpdateWidget(RollingCount old) {
    super.didUpdateWidget(old);
    final motion = PaMotion.of(context);
    _roll.duration = _duration(motion);
    if (old.value == widget.value) return;
    final reduce = _roll.duration == Duration.zero;
    final before = _shown;
    final after = _text(context, widget.value);
    // Same text (a compact "12.3K" that stays): nothing to roll.
    if (before == after) return;
    if (reduce || before == null) {
      _roll.stop();
      _from = null;
      return;
    }
    // A roll that is still running snaps to its end and the new one
    // starts from there: always from what the number last settled on.
    _from = before;
    _up = widget.value > old.value;
    _roll.forward(from: 0);
  }

  @override
  void dispose() {
    _roll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = DefaultTextStyle.of(context).style
        .merge(widget.style)
        .copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
    final motion = PaMotion.of(context);
    final text = _text(context, widget.value);
    _shown = text;
    final from = _from;
    final label = widget.semanticsLabel?.call(text) ?? text;
    final Widget child = from == null
        ? Text(text, style: style, maxLines: 1, softWrap: false)
        : AnimatedBuilder(
            animation: _roll,
            builder: (context, _) => _RollFrame(
              key: const ValueKey('rolling-count-frame'),
              from: from,
              to: text,
              t: motion.tokens.countRoll.curve.transform(_roll.value),
              up: _up,
              style: style,
            ),
          );
    // Only the settled number is announced, never a frame of a roll.
    return Semantics(label: label, excludeSemantics: true, child: child);
  }
}

/// A character of a laid-out line: its left edge and width.
typedef _Glyph = ({String ch, double left, double width});

/// [text] laid out in [style]: the width, the height and every character's
/// place, so the frame puts each character exactly where a plain [Text]
/// of that string puts it.
({double width, double height, List<_Glyph> glyphs}) _layout(
  String text,
  TextStyle style,
  TextScaler scaler,
  TextDirection direction,
) {
  final p = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: direction,
    textScaler: scaler,
    maxLines: 1,
  )..layout();
  final glyphs = <_Glyph>[];
  for (var i = 0; i < text.length; i++) {
    final boxes = p.getBoxesForSelection(
      TextSelection(baseOffset: i, extentOffset: i + 1),
    );
    final box = boxes.isEmpty ? null : boxes.first;
    glyphs.add((
      ch: text[i],
      left: box?.left ?? 0,
      width: box == null ? 0 : box.right - box.left,
    ));
  }
  final r = (width: p.width, height: p.height, glyphs: glyphs);
  p.dispose();
  return r;
}

/// One frame of a roll from [from] to [to] at [t] (0…1, eased).
class _RollFrame extends StatelessWidget {
  const _RollFrame({
    super.key,
    required this.from,
    required this.to,
    required this.t,
    required this.up,
    required this.style,
  });

  final String from;
  final String to;
  final double t;
  final bool up;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final scaler =
        MediaQuery.maybeTextScalerOf(context) ?? TextScaler.noScaling;
    final dir = Directionality.maybeOf(context) ?? TextDirection.ltr;
    final a = _layout(from, style, scaler, dir);
    final b = _layout(to, style, scaler, dir);
    final width = lerpDouble(a.width, b.width, t)!;
    final height = math.max(a.height, b.height);
    // Numbers line up on their last digit: pair characters from the right.
    final n = math.max(a.glyphs.length, b.glyphs.length);
    final children = <Widget>[];
    Widget glyph(String ch, double left, double dy, double opacity) =>
        Positioned(
          left: left,
          top: dy,
          child: Opacity(
            opacity: opacity.clamp(0.0, 1.0),
            child: Text(
              ch,
              style: style,
              maxLines: 1,
              softWrap: false,
              textScaler: scaler,
            ),
          ),
        );
    for (var k = 0; k < n; k++) {
      final i = a.glyphs.length - 1 - k;
      final j = b.glyphs.length - 1 - k;
      final old = i >= 0 ? a.glyphs[i] : null;
      final neu = j >= 0 ? b.glyphs[j] : null;
      // Distances from the right edge, moved smoothly from old to new.
      final fromRight = switch ((old, neu)) {
        (final o?, final w?) => lerpDouble(
          a.width - o.left,
          b.width - w.left,
          t,
        )!,
        (final o?, null) => a.width - o.left,
        (null, final w?) => b.width - w.left,
        _ => 0.0,
      };
      final left = width - fromRight;
      if (old != null && neu != null && old.ch == neu.ch) {
        children.add(glyph(neu.ch, left, 0, 1));
        continue;
      }
      // The old character leaves (up when the number grew), the new one
      // comes in from the other side.
      final out = (up ? -1 : 1) * height * t;
      final into = (up ? 1 : -1) * height * (1 - t);
      if (old != null) children.add(glyph(old.ch, left, out, 1 - t));
      if (neu != null) children.add(glyph(neu.ch, left, into, t));
    }
    return SizedBox(
      width: width,
      height: height,
      child: ClipRect(
        child: Stack(clipBehavior: Clip.none, children: children),
      ),
    );
  }
}
