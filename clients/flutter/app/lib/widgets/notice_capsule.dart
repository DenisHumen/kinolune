// SPDX-License-Identifier: MPL-2.0
//
// Whatever the app says by itself (DSN-054): a new film, a stream that went
// on air, «Continue here», an update. One form for all of them: a capsule of
// glass with a picture or a sign, one line and a quiet second one, and at
// most one action, beside the words or, with no room there, under them (the
// words come first). It opens into more on touch, under the pointer
// and with the focus of the remote: the same glass grows downwards.
//
// - [NoticeCapsule]: the form.
// - [NoticeSign]: a sign in the place of the picture.
// - [NoticeButton]: the small action at the end.
// - [NoticeStackEdge]: a hint of the notices that wait behind this one.

import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';

import '../theme/kinolune_theme.dart';
import 'focusable.dart';
import 'k_window.dart' show KActions;

/// How wide a notice is in the corner of a wide window.
const kNoticeWidth = 400.0;

class NoticeCapsule extends StatelessWidget {
  const NoticeCapsule({
    super.key,
    this.glassKey,
    required this.leading,
    required this.title,
    this.titleKey,
    this.detail,
    this.detailKey,
    this.actions = const [],
    this.ends = const [],
    this.onTap,
    this.tapKey,
    this.open = false,
    this.below,
    this.titleLines = 1,
    this.detailLines = 1,
    this.hug = false,
    this.stack = false,
  }) : assert(!hug || below == null);

  final Key? glassKey;

  /// 44 on every side: a picture with small corners or a [NoticeSign].
  final Widget leading;
  final String title;
  final Key? titleKey;
  final String? detail;
  final Key? detailKey;

  /// [NoticeButton]s with words, the main one last. They stand beside the
  /// words of the notice while those fit in one line each, otherwise under
  /// them: what is said comes before what can be done.
  final List<Widget> actions;

  /// Round ones at the very end: the cross.
  final List<Widget> ends;
  final VoidCallback? onTap;
  final Key? tapKey;

  /// [below] is there, the words have more lines.
  final bool open;
  final Widget? below;
  final int titleLines;
  final int detailLines;

  /// As wide as its words, up to the room it is given; otherwise all of it.
  final bool hug;

  /// The actions stand under the words even when there is room beside them.
  final bool stack;

  static const _radius = 30.0;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final motion = PaMotion.of(context);
    final large = MediaQuery.textScalerOf(context).scale(10) > 13;
    final more = open || large ? 2 : 0;
    final words = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          key: titleKey,
          maxLines: titleLines + more,
          overflow: TextOverflow.ellipsis,
          style: theme.titleSmall?.copyWith(
            fontSize: d.isTv ? 16 : 15,
            height: 1.25,
            fontWeight: FontWeight.w600,
            letterSpacing: -.2,
          ),
        ),
        if (detail case final line? when line.isNotEmpty)
          Text(
            line,
            key: detailKey,
            maxLines: detailLines + more,
            overflow: TextOverflow.ellipsis,
            style: theme.bodySmall?.copyWith(
              fontSize: d.isTv ? 14 : 13,
              height: 1.3,
              color: KColors.textSecondary,
            ),
          ),
      ],
    );
    final head = _Head(
      fill: !hug,
      stack: stack,
      leading: leading,
      words: words,
      actions: switch (actions) {
        [] => null,
        [final one] => one,
        _ => KActions(gap: 8, children: actions),
      },
      ends: ends.isEmpty
          ? null
          : Row(mainAxisSize: MainAxisSize.min, children: ends),
    );
    return PaGlass(
      key: glassKey,
      level: PaGlassLevel.thick,
      borderRadius: BorderRadius.circular(_radius),
      child: Material(
        type: MaterialType.transparency,
        borderRadius: BorderRadius.circular(_radius),
        clipBehavior: Clip.antiAlias,
        child: PaAnimatedSize(
          duration: motion.normal,
          curve: motion.emphasized,
          alignment: Alignment.topCenter,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: hug
                ? CrossAxisAlignment.start
                : CrossAxisAlignment.stretch,
            children: [
              if (onTap == null)
                head
              else
                InkWell(
                  key: tapKey,
                  onTap: onTap,
                  // The words are read by themselves, the action has its
                  // own name; the remote goes to the buttons.
                  canRequestFocus: false,
                  child: head,
                ),
              if (open) ?below,
            ],
          ),
        ),
      ),
    );
  }
}

enum _Part { leading, words, actions, ends }

/// The picture, the words, the actions, the cross. The words decide: with
/// room for them in one line the actions stand beside them, otherwise under
/// them, from the edge of the words to the end.
class _Head extends SlottedMultiChildRenderObjectWidget<_Part, RenderBox> {
  const _Head({
    required this.fill,
    required this.stack,
    required this.leading,
    required this.words,
    this.actions,
    this.ends,
  });

  final bool fill;
  final bool stack;
  final Widget leading;
  final Widget words;
  final Widget? actions;
  final Widget? ends;

  @override
  Iterable<_Part> get slots => _Part.values;

  @override
  Widget? childForSlot(_Part slot) => switch (slot) {
    _Part.leading => leading,
    _Part.words => words,
    _Part.actions => actions,
    _Part.ends => ends,
  };

  @override
  _RenderHead createRenderObject(BuildContext context) =>
      _RenderHead(fill: fill, stack: stack, rtl: _rtl(context));

  @override
  void updateRenderObject(BuildContext context, _RenderHead renderObject) =>
      renderObject.follow(fill: fill, stack: stack, rtl: _rtl(context));

  static bool _rtl(BuildContext context) =>
      Directionality.of(context) == TextDirection.rtl;
}

class _RenderHead extends RenderBox
    with SlottedContainerRenderObjectMixin<_Part, RenderBox> {
  _RenderHead({required this._fill, required this._stack, required this._rtl});

  bool _fill, _stack, _rtl;

  void follow({required bool fill, required bool stack, required bool rtl}) {
    if (fill == _fill && stack == _stack && rtl == _rtl) return;
    _fill = fill;
    _stack = stack;
    _rtl = rtl;
    markNeedsLayout();
  }

  static const _pad = 8.0, _sign = 44.0, _gap = 12.0;

  /// The start of the words.
  static const _in = _pad + _sign + _gap;

  RenderBox get _leading => childForSlot(_Part.leading)!;
  RenderBox get _words => childForSlot(_Part.words)!;
  RenderBox? get _actions => childForSlot(_Part.actions);
  RenderBox? get _ends => childForSlot(_Part.ends);

  double _wide(RenderBox? b) =>
      b == null ? 0 : b.getMaxIntrinsicWidth(double.infinity).ceilToDouble();

  /// Room after the words: nothing, the cross, the actions.
  double get _after => _ends == null ? 16 : _wide(_ends) + 4 + _pad;

  /// All of it in one row.
  double get _oneRow =>
      _in +
      _wide(_words) +
      (_actions == null ? 0 : _wide(_actions) + 12) +
      (_actions != null && _ends == null ? _pad : _after);

  Size _place(
    BoxConstraints c,
    Size Function(RenderBox, BoxConstraints) size,
    void Function(RenderBox, Offset)? put,
  ) {
    final actions = _actions, ends = _ends;
    final want = _oneRow;
    final under = actions != null && (_stack || want > c.maxWidth);
    final wish = under
        ? _in + math.max(_wide(_words), _wide(actions)) + _after
        : want;
    final width = _fill && c.maxWidth.isFinite
        ? c.maxWidth
        : c.constrainWidth(math.min(wish, c.maxWidth));
    size(_leading, BoxConstraints.tight(const Size.square(_sign)));
    final e = ends == null ? Size.zero : size(ends, const BoxConstraints());
    final beside = actions == null || under
        ? Size.zero
        : size(actions, BoxConstraints.tightFor(width: _wide(actions)));
    final room =
        width -
        _in -
        (ends == null
            ? (beside == Size.zero ? 16 : _pad)
            : e.width + 4 + _pad) -
        (beside == Size.zero ? 0 : beside.width + 12);
    final w = size(_words, BoxConstraints(maxWidth: math.max(0, room)));
    final row = [_sign, w.height, e.height, beside.height].reduce(math.max);
    var height = row + 2 * _pad;
    double left(double x, double wide) => _rtl ? width - x - wide : x;
    if (put != null) {
      double mid(double h) => _pad + (row - h) / 2;
      put(_leading, Offset(left(_pad, _sign), mid(_sign)));
      put(_words, Offset(left(_in, w.width), mid(w.height)));
      var end = width - _pad;
      if (ends != null) {
        put(ends, Offset(left(end - e.width, e.width), mid(e.height)));
        end -= e.width + 4;
      }
      if (beside != Size.zero) {
        put(
          actions!,
          Offset(left(end - beside.width, beside.width), mid(beside.height)),
        );
      }
    }
    if (under) {
      final wide = math.max(0.0, width - _in - 14);
      final a = size(actions, BoxConstraints.tightFor(width: wide));
      put?.call(actions, Offset(left(_in, wide), height));
      height += a.height + 14;
    }
    return c.constrain(Size(width, height));
  }

  @override
  void performLayout() => size = _place(constraints, (b, c) {
    b.layout(c, parentUsesSize: true);
    return b.size;
  }, (b, at) => (b.parentData! as BoxParentData).offset = at);

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      _place(constraints, (b, c) => b.getDryLayout(c), null);

  @override
  double computeMaxIntrinsicWidth(double height) => _oneRow;

  @override
  double computeMinIntrinsicWidth(double height) =>
      _in + _words.getMinIntrinsicWidth(height) + _after;

  @override
  double computeMinIntrinsicHeight(double width) =>
      computeDryLayout(BoxConstraints(maxWidth: width)).height;

  @override
  double computeMaxIntrinsicHeight(double width) =>
      computeMinIntrinsicHeight(width);

  @override
  void paint(PaintingContext context, Offset offset) {
    for (final b in children) {
      context.paintChild(b, offset + (b.parentData! as BoxParentData).offset);
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    for (final b in children) {
      final hit = result.addWithPaintOffset(
        offset: (b.parentData! as BoxParentData).offset,
        position: position,
        hitTest: (result, at) => b.hitTest(result, position: at),
      );
      if (hit) return true;
    }
    return false;
  }
}

/// A sign where a notice has no picture.
class NoticeSign extends StatelessWidget {
  const NoticeSign(this.icon, {super.key, this.tone, this.busy, this.progress});

  final IconData icon;

  /// Colour of the sign where the state has one.
  final Color? tone;

  /// The ring runs round it; null: no ring.
  final bool? busy;
  final double? progress;

  @override
  Widget build(BuildContext context) {
    final glyph = Icon(icon, size: 22, color: tone ?? KColors.onArt);
    return ExcludeSemantics(
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: busy == null ? KColors.overlay(.12) : KColors.lens,
        ),
        child: busy == null
            ? Center(child: glyph)
            : PaMoonRing(
                busy: busy! && progress == null,
                progress: progress,
                inset: 3,
                child: Center(child: glyph),
              ),
      ),
    );
  }
}

/// The small action of a notice. [main]: the white one.
class NoticeButton extends StatelessWidget {
  const NoticeButton({
    super.key,
    this.label,
    this.icon,
    required this.name,
    required this.onPressed,
    this.main = false,
    this.focusNode,
  }) : assert(label != null || icon != null);

  /// A cross: closes the notice.
  const NoticeButton.close({
    super.key,
    required this.name,
    required this.onPressed,
    this.focusNode,
  }) : label = null,
       icon = Icons.close_rounded,
       main = false;

  final String? label;
  final IconData? icon;

  /// For screen readers.
  final String name;
  final VoidCallback? onPressed;
  final bool main;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final words = label;
    return KFocusable(
      focusNode: focusNode,
      focusable: onPressed != null,
      onActivate: onPressed,
      radius: 999,
      focusScale: 1,
      light: false,
      shadow: false,
      semanticLabel: name,
      builder: (context, active) {
        final white = d.isTv ? active : main;
        final fg = white ? KColors.focusLabel : KColors.onArt;
        return AnimatedContainer(
          duration: PaMotion.of(context).duration(KMotion.focus),
          constraints: BoxConstraints(
            minHeight: 40,
            minWidth: 40,
            maxWidth: MediaQuery.sizeOf(context).width * .42,
          ),
          padding: words == null
              ? const EdgeInsets.all(8)
              : const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: white
                ? KColors.focusFill
                : KColors.onArt.withValues(
                    alpha: active ? .24 : (words == null ? 0 : .14),
                  ),
          ),
          child: ExcludeSemantics(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (icon case final i?)
                  Icon(
                    i,
                    size: 20,
                    color: words == null && !white ? KColors.textSecondary : fg,
                  ),
                if (icon != null && words != null) const SizedBox(width: 6),
                if (words != null)
                  Flexible(
                    child: Text(
                      words,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.labelLarge
                          ?.copyWith(color: fg, height: 1.15),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// The lower edge of the notice that waits behind this one.
class NoticeStackEdge extends StatelessWidget {
  const NoticeStackEdge({
    super.key,
    required this.more,
    required this.label,
    required this.child,
  });

  /// How many wait.
  final int more;

  /// The same in words, for screen readers.
  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) => more <= 0
      ? child
      : Stack(
          children: [
            Padding(padding: const EdgeInsets.only(bottom: 7), child: child),
            Positioned(
              left: 26,
              right: 26,
              bottom: 0,
              height: 7,
              child: Semantics(
                label: label,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: KColors.lens.withValues(alpha: .72),
                    borderRadius: const BorderRadius.vertical(
                      bottom: Radius.circular(12),
                    ),
                    border: Border(
                      bottom: BorderSide(color: KColors.overlay(.22)),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
}
