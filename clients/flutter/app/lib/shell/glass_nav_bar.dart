// SPDX-License-Identifier: MPL-2.0
//
// The navigation of a computer and a TV (DSN-053): drops of dark glass that
// float over a page which runs edge to edge. The sections are words on one
// capsule, search and settings a drop of their own. While the page is
// scrolled down the bar steps back: the capsule draws together to the
// current section, search flows into it, and both open again when the page
// goes up, the pointer comes near or a key moves the focus into the bar.
// One surface of glass for everything: one blur, however many drops.

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show PaDrop, PaGlassDrops, PaSpectralBorder;

import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import 'liquid_span.dart';

/// One place of the bar: a word (a section) or a sign (a tool).
class GlassNavItem {
  const GlassNavItem({
    this.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.focusNode,
    this.onFocus,
    this.autofocus = false,
  });

  final Key? key;
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final FocusNode? focusNode;
  final ValueChanged<bool>? onFocus;
  final bool autofocus;
}

class GlassNavBar extends StatefulWidget {
  const GlassNavBar({
    super.key,
    required this.tabs,
    required this.tools,
    required this.selectedTab,
    required this.selectedTool,
    required this.back,
    this.sideRoom = 150,
  });

  final List<GlassNavItem> tabs;

  /// The first one (search) stays when the bar steps back.
  final List<GlassNavItem> tools;
  final int? selectedTab;
  final int? selectedTool;

  /// The page is scrolled: step back.
  final ValueListenable<bool> back;

  /// Free on both sides of the capsule (the logo, the tools).
  final double sideRoom;

  static double heightOf(KDensity d) => d.isTv ? 40 : 46;

  @override
  State<GlassNavBar> createState() => _GlassNavBarState();
}

class _GlassNavBarState extends State<GlassNavBar>
    with TickerProviderStateMixin {
  late final _lens = LiquidSpan(this);
  late final _step = LiquidStep(this);
  bool _near = false;

  /// The item with the remote's or the keyboard's focus.
  int? _focused;

  bool get _back =>
      widget.back.value &&
      !_near &&
      _focused == null &&
      widget.selectedTab != null;

  @override
  void initState() {
    super.initState();
    widget.back.addListener(_onBack);
  }

  @override
  void didUpdateWidget(GlassNavBar old) {
    super.didUpdateWidget(old);
    if (old.back != widget.back) {
      old.back.removeListener(_onBack);
      widget.back.addListener(_onBack);
    }
    _onBack();
  }

  void _onBack() {
    if (mounted) _step.go(_back ? 1 : 0, still: liquidStill(context));
  }

  void _onFocus(int i, GlassNavItem item, bool has) {
    item.onFocus?.call(has);
    if (!mounted) return;
    setState(() {
      if (has) {
        _focused = i;
      } else if (_focused == i) {
        _focused = null;
      }
    });
    _onBack();
  }

  @override
  void dispose() {
    widget.back.removeListener(_onBack);
    _lens.dispose();
    _step.dispose();
    super.dispose();
  }

  TextStyle? _style(BuildContext context, KDensity d) =>
      (d.isTv
              ? Theme.of(context).textTheme.titleMedium
              : Theme.of(context).textTheme.titleSmall)
          ?.copyWith(fontWeight: FontWeight.w600, letterSpacing: -.1);

  List<double> _widths(BuildContext context, TextStyle? style, double pad) => [
    for (final t in widget.tabs)
      () {
        final p = TextPainter(
          text: TextSpan(text: t.label, style: style),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 1,
        )..layout();
        final w = p.width.ceilToDouble() + 2 * pad;
        p.dispose();
        return w;
      }(),
  ];

  @override
  Widget build(BuildContext context) => MediaQuery.withClampedTextScaling(
    maxScaleFactor: 1.3,
    child: MouseRegion(
      onEnter: (_) {
        _near = true;
        _onBack();
      },
      onExit: (_) {
        _near = false;
        _onBack();
      },
      child: LayoutBuilder(
        builder: (context, box) => _bar(context, box.maxWidth),
      ),
    ),
  );

  Widget _bar(BuildContext context, double width) {
    final d = KDensity.of(context);
    final h = GlassNavBar.heightOf(d);
    const inset = 4.0;
    final cell = h - 2 * inset;
    final style = _style(context, d);
    var widths = _widths(context, style, d.isTv ? 15 : 16);
    double sum(Iterable<double> w) => w.fold(0, (a, b) => a + b);
    // BUG-174: words that do not fit become signs, not a hidden tab.
    final words = sum(widths) + 2 * inset <= width - 2 * widget.sideRoom;
    if (!words) widths = [for (final _ in widths) cell + 8];

    final full = sum(widths) + 2 * inset;
    // In the middle of the window, or as near as the tools allow.
    final toolsW = widget.tools.length * cell + 2 * inset;
    final left = math.max(
      math.min((width - full) / 2, width - toolsW - 12 - full),
      0.0,
    );
    final openCapsule = Rect.fromLTWH(left, 0, full, h);
    final openTools = Rect.fromLTWH(width - toolsW, 0, toolsW, h);
    final offsets = <double>[];
    var x = 0.0;
    for (final w in widths) {
      offsets.add(x);
      x += w;
    }
    final at = widget.selectedTab ?? 0;
    // Stepped back: the word of the section and the search sign in one drop.
    final small = widths[at] + 2 * inset;
    final smallH = h - 4;
    final joined = small + smallH - 8;
    final shutCapsule = Rect.fromLTWH((width - joined) / 2, 0, small, smallH);
    final shutTools = Rect.fromLTWH(shutCapsule.right - 8, 0, smallH, smallH);

    return SizedBox(
      height: h,
      child: ListenableBuilder(
        listenable: Listenable.merge([_step, _lens]),
        builder: (context, _) {
          final t = _step.value;
          final capsule = Rect.lerp(openCapsule, shutCapsule, t)!;
          final tools = Rect.lerp(openTools, shutTools, t)!;
          final fade = (1 - t * 2.6).clamp(0.0, 1.0);
          final rowH = capsule.height;
          double tabLeft(int i) =>
              capsule.left +
              inset +
              offsets[at] * (1 - t) +
              (offsets[i] - offsets[at]) * (1 - .3 * t);
          double toolLeft(int i) =>
              tools.left +
              (tools.height - cell) / 2 * t +
              inset * (1 - t) +
              i * cell * (1 - .3 * t);

          // The lens follows the choice; its place is relative to the open
          // bar, so stepping back carries it along.
          final tool = widget.selectedTool;
          final (l, r) = tool != null
              ? (
                  openTools.left + inset + tool * cell,
                  openTools.left + inset + (tool + 1) * cell,
                )
              : (
                  openCapsule.left + inset + offsets[at],
                  openCapsule.left + inset + offsets[at] + widths[at],
                );
          _lens.go(l, r, still: liquidStill(context));
          final shift = tool != null
              ? toolLeft(tool) - l
              : tabLeft(at) - (openCapsule.left + inset + offsets[at]);
          final lens = Rect.fromLTRB(
            _lens.left + shift,
            inset,
            math.max(_lens.right, _lens.left + 8) + shift,
            rowH - inset,
          );
          final chosen = tool != null
              ? widget.tabs.length + tool
              : widget.selectedTab;
          final lit = _focused != null && _focused == chosen;
          // Between the drops the lens carries the glass with it.
          final outside =
              lens.right > capsule.right && lens.left < tools.left ||
              lens.right < tools.left && lens.left > capsule.right;

          return PaGlassDrops(
            key: const ValueKey('nav-top-glass'),
            blend: 22,
            glint: ((lens.center.dx / width) * 2 - 1).clamp(-1.0, 1.0) * .8,
            drops: [
              PaDrop.capsule(capsule),
              PaDrop.capsule(tools),
              if (outside && _lens.moving) PaDrop.capsule(lens.inflate(inset)),
            ],
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                if (chosen != null)
                  Positioned.fromRect(
                    rect: lens,
                    child: IgnorePointer(
                      child: CustomPaint(
                        key: const ValueKey('nav-top-lens'),
                        foregroundPainter: PaSpectralBorder(
                          radius: lens.height / 2,
                          width: .8,
                          gap: -.8,
                          opacity: lit ? 0 : .3,
                          quiet: true,
                        ),
                        child: AnimatedContainer(
                          duration: KMotion.focusOut,
                          decoration: BoxDecoration(
                            color: lit
                                ? KColors.focusFill
                                : KColors.overlay(.13),
                            borderRadius: BorderRadius.circular(lens.height),
                          ),
                        ),
                      ),
                    ),
                  ),
                for (final (i, item) in widget.tabs.indexed)
                  Positioned(
                    left: tabLeft(i),
                    top: 0,
                    width: widths[i],
                    height: rowH,
                    child: _Item(
                      item: item,
                      word: words,
                      style: style,
                      selected: i == widget.selectedTab,
                      lit: _focused == i,
                      opacity: i == at ? 1 : fade,
                      onFocus: (f) => _onFocus(i, item, f),
                    ),
                  ),
                for (final (i, item) in widget.tools.indexed)
                  Positioned(
                    left: toolLeft(i),
                    top: 0,
                    width: cell,
                    height: rowH,
                    child: _Item(
                      item: item,
                      word: false,
                      style: style,
                      selected: i == widget.selectedTool,
                      lit: _focused == widget.tabs.length + i,
                      opacity: i == 0 ? 1 : fade,
                      onFocus: (f) => _onFocus(widget.tabs.length + i, item, f),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _Item extends StatelessWidget {
  const _Item({
    required this.item,
    required this.word,
    required this.style,
    required this.selected,
    required this.lit,
    required this.opacity,
    required this.onFocus,
  });

  final GlassNavItem item;
  final bool word;
  final TextStyle? style;
  final bool selected;
  final bool lit;
  final double opacity;
  final ValueChanged<bool> onFocus;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final color = lit && selected ? KColors.focusLabel : KColors.textPrimary;
    final body = KFocusable(
      key: item.key,
      focusNode: item.focusNode,
      autofocus: item.autofocus,
      onActivate: item.onTap,
      onFocusChange: onFocus,
      focusScale: 1,
      radius: 999,
      light: false,
      shadow: false,
      // The lens shows the focus of the chosen place.
      frame: !selected,
      selected: selected,
      semanticLabel: item.label,
      builder: (context, active) => Center(
        child: ExcludeSemantics(
          child: word
              ? Text(
                  item.label,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.visible,
                  style: style?.copyWith(
                    color: selected || active
                        ? color
                        : KColors.textPrimary.withValues(alpha: .78),
                  ),
                )
              : Icon(
                  item.icon,
                  size: d.isTv ? 19 : 20,
                  color: selected || active
                      ? color
                      : KColors.textPrimary.withValues(alpha: .86),
                ),
        ),
      ),
    );
    return IgnorePointer(
      ignoring: opacity < .3,
      child: Opacity(
        opacity: opacity,
        alwaysIncludeSemantics: true,
        child: word
            ? body
            : Tooltip(
                message: item.label,
                excludeFromSemantics: true,
                child: body,
              ),
      ),
    );
  }
}
