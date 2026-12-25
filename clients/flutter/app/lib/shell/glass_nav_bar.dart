// SPDX-License-Identifier: MPL-2.0
//
// The navigation of a computer and a TV (DSN-053): drops of dark glass that
// float over a page which runs edge to edge. The sections are words on one
// capsule, search and settings a drop of their own. While the page is
// scrolled down the bar steps back: the capsule draws together to the
// current section, and it opens again when the page goes up, the pointer
// comes near or a key moves the focus into the bar. The tools stay: search,
// settings and «Режим ТВ» are always one press away. One surface of glass
// for everything: one blur, however many drops. A tablet has the same bar,
// a little taller, with the profile in place of the settings sign.

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaDrop, PaGlassDrops;

import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import '../widgets/sliding_lens.dart' show KLens;
import 'breakpoints.dart';
import 'liquid_span.dart';

/// The dark under what floats at the top of a scrolled page: the bar, and on
/// a phone «Назад» of a title (DSN-054). Words of the page never mix with
/// them.
class PageTopShade extends StatelessWidget {
  const PageTopShade({super.key});

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        // Eased by hand: a straight ramp shows where it ends. Behind the
        // logo and the sections solid.
        colors: [
          for (final a in const [1.0, 1.0, .9, .64, .34, .1, 0.0])
            KColors.bgBase.withValues(alpha: a),
        ],
        stops: const [0, .54, .64, .74, .84, .94, 1],
      ),
    ),
  );
}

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
    this.sign,
  });

  /// Drawn instead of [icon]: the picture of the profile.
  final Widget? sign;

  final Key? key;
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final FocusNode? focusNode;
  final ValueChanged<bool>? onFocus;
  final bool autofocus;
}

/// «Back» of the pages of titles in the row of the floating bar, in the
/// place of the logo: a page with its own button there would have it under
/// the shade of the bar. The pages say here that they want one.
class BarBack extends InheritedWidget {
  const BarBack({super.key, required this.pages, required super.child});

  /// The pages that ask for the button.
  final BarBackPages pages;

  /// Null where no bar floats over the page.
  static BarBackPages? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<BarBack>()?.pages;

  @override
  bool updateShouldNotify(BarBack old) => old.pages != pages;
}

/// Routes of the pages that want «Back» in the bar. They say so while the
/// tree is built (a window made wider, a phone turned), so the bar hears of
/// it after the frame.
class BarBackPages extends ChangeNotifier {
  final _routes = <ModalRoute<Object?>>{};
  bool _disposed = false;

  /// Whether one of them fits [test].
  bool any(bool Function(ModalRoute<Object?> route) test) => _routes.any(test);

  void add(ModalRoute<Object?> route) {
    if (_routes.add(route)) _tell();
  }

  void remove(ModalRoute<Object?>? route) {
    if (_routes.remove(route)) _tell();
  }

  void _tell() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!_disposed) notifyListeners();
  });

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// A page without a picture (DSN-053): it begins below the bar that floats
/// over the pages, so nothing scrolled to its edge is hidden there. On a
/// phone nothing floats at the top and the page keeps its own insets.
class BelowBar extends StatelessWidget {
  const BelowBar({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final phone = NavLayout.of(context) == NavLayout.tabs;
    return Padding(
      padding: EdgeInsets.only(
        top: phone ? 0 : MediaQuery.paddingOf(context).top,
      ),
      child: MediaQuery.removePadding(
        context: context,
        removeTop: !phone,
        child: child,
      ),
    );
  }
}

/// A page that wants «Back» in the bar while it is on screen.
mixin WantsBarBack<T extends StatefulWidget> on State<T> {
  BarBackPages? _bar;
  ModalRoute<Object?>? _route;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bar = BarBack.maybeOf(context), route = ModalRoute.of(context);
    if (bar == _bar && route == _route) return;
    _bar?.remove(_route);
    _bar = bar;
    _route = route;
    if (route != null) bar?.add(route);
  }

  @override
  void dispose() {
    _bar?.remove(_route);
    super.dispose();
  }
}

class GlassNavBar extends StatefulWidget {
  const GlassNavBar({
    super.key,
    required this.tabs,
    required this.tools,
    required this.selectedTab,
    required this.selectedTool,
    required this.back,
    this.lead = 150,
    this.logo,
    this.tabsEnd,
  });

  final List<GlassNavItem> tabs;

  /// They stay when the bar steps back.
  final List<GlassNavItem> tools;
  final int? selectedTab;
  final int? selectedTool;

  /// The page is scrolled: step back.
  final ValueListenable<bool> back;

  /// Taken at the start by the logo; 0 without it.
  final double lead;

  /// Drawn in [lead], and given up when the words need its place (a TV).
  final Widget? logo;

  /// Where the sections have to end, short of the tools: the fold of a
  /// half-open iPhone Duo (UI-080). They stand in the middle before it.
  final double? tabsEnd;

  static double heightOf(KDensity d) => d.isTv ? 40 : (d.isPhone ? 52 : 46);

  @override
  State<GlassNavBar> createState() => _GlassNavBarState();
}

class _GlassNavBarState extends State<GlassNavBar>
    with TickerProviderStateMixin {
  late final _lens = LiquidSpan(this);
  late final _step = LiquidStep(this);
  bool _near = false;

  /// The item with the remote's or the keyboard's focus ([_idOf]): places
  /// shift when a section or Downloads comes and goes.
  Object? _focused;

  static Object _idOf(GlassNavItem item) => item.key ?? item.label;

  bool get _back =>
      widget.back.value &&
      !_near &&
      (_focused == null || !KFocusLook.shownIn(context)) &&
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
    if (_focused != null &&
        !widget.tabs
            .followedBy(widget.tools)
            .any((i) => _idOf(i) == _focused)) {
      _focused = null;
    }
    _onBack();
  }

  /// A click hides the focus: the bar may step back again.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    KFocusLook.of(context);
    _onBack();
  }

  void _onBack() {
    if (mounted) _step.go(_back ? 1 : 0, still: liquidStill(context));
  }

  void _onFocus(GlassNavItem item, bool has) {
    item.onFocus?.call(has);
    if (!mounted) return;
    setState(() {
      if (has) {
        _focused = _idOf(item);
      } else if (_focused == _idOf(item)) {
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
          ?.copyWith(
            fontSize: d.isTv ? null : 13.5,
            fontWeight: FontWeight.w600,
            letterSpacing: -.1,
          );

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
    // A mouse click hides the focus, and with it the white lens.
    final focused = KFocusLook.of(context) ? _focused : null;
    double sum(Iterable<double> w) => w.fold(0, (a, b) => a + b);
    // BUG-174: words that do not fit become signs, not a hidden tab.
    final toolsW = widget.tools.length * cell + 2 * inset;
    const gap = 12.0;
    var lead = widget.lead > 0 ? widget.lead + gap : 0.0;
    final end = math.min(
      width - toolsW - gap,
      widget.tabsEnd ?? double.infinity,
    );
    bool fit() => sum(widths) + 2 * inset <= end - lead;
    // Nothing on a TV explains a sign: no pointer, no tooltip. The words
    // stand closer first, then take the place of the logo.
    if (d.isTv && !fit()) widths = [for (final w in widths) w - 8];
    if (widget.logo != null && !fit()) lead = 0;
    final words = fit();
    // Still too many: on a TV the chosen one, which is the one in focus
    // there, keeps its word.
    final named = d.isTv ? widget.selectedTab : null;
    if (!words) {
      widths = [for (final (i, w) in widths.indexed) i == named ? w : cell + 8];
    }

    final full = sum(widths) + 2 * inset;
    // In the middle of the window, or as near as its neighbours allow.
    final left = math.max(
      math.min(((widget.tabsEnd ?? width) - full) / 2, end - full),
      math.min(lead, math.max(end - full, 0.0)),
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
    // Stepped back: only the word of the section, where the capsule was.
    final small = widths[at] + 2 * inset;
    final shutCapsule = Rect.fromLTWH(
      openCapsule.center.dx - small / 2,
      0,
      small,
      h,
    );

    final chosen = widget.selectedTool != null
        ? widget.tools[widget.selectedTool!]
        : widget.selectedTab != null
        ? widget.tabs[widget.selectedTab!]
        : null;
    // Built once: while the bar draws together its words only move and fade.
    final tabs = [
      for (final (i, item) in widget.tabs.indexed)
        _Item(
          item: item,
          word: words || i == named,
          style: style,
          selected: i == widget.selectedTab,
          lit: focused == _idOf(item),
          onFocus: (f) => _onFocus(item, f),
        ),
    ];
    final signs = [
      for (final (i, item) in widget.tools.indexed)
        Positioned(
          key: ValueKey(('tool', _idOf(item))),
          left: openTools.left + inset + i * cell,
          top: 0,
          width: cell,
          height: h,
          child: _Item(
            item: item,
            word: false,
            style: style,
            selected: i == widget.selectedTool,
            lit: focused == _idOf(item),
            onFocus: (f) => _onFocus(item, f),
          ),
        ),
    ];

    return SizedBox(
      height: h,
      child: ListenableBuilder(
        listenable: Listenable.merge([_step, _lens]),
        builder: (context, _) {
          final t = _step.value;
          final capsule = Rect.lerp(openCapsule, shutCapsule, t)!;
          final fade = (1 - t * 2.6).clamp(0.0, 1.0);
          final rowH = capsule.height;
          double tabLeft(int i) =>
              capsule.left +
              inset +
              offsets[at] * (1 - t) +
              (offsets[i] - offsets[at]) * (1 - .3 * t);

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
              ? 0.0
              : tabLeft(at) - (openCapsule.left + inset + offsets[at]);
          final lens = Rect.fromLTRB(
            _lens.left + shift,
            inset,
            math.max(_lens.right, _lens.left + 8) + shift,
            rowH - inset,
          );
          final lit = chosen != null && focused == _idOf(chosen);
          // Between the drops the lens carries the glass with it.
          final outside =
              lens.right > capsule.right && lens.left < openTools.left ||
              lens.right < openTools.left && lens.left > capsule.right;

          return PaGlassDrops(
            key: const ValueKey('nav-top-glass'),
            // In a narrow window the drops stand close: apart at rest.
            blend: openTools.left - openCapsule.right < 24 ? 6 : 22,
            // On a TV the strong edge belongs to the focus: the menu is
            // quiet until the remote comes up to it.
            edge: d.isTv ? (focused == null ? .4 : .7) : 1,
            drops: [
              PaDrop.capsule(capsule),
              PaDrop.capsule(openTools),
              if (outside && _lens.moving) PaDrop.capsule(lens.inflate(inset)),
            ],
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                if (lead > 0 && widget.logo != null)
                  Positioned(
                    left: 0,
                    top: 0,
                    height: h,
                    child: Center(child: widget.logo),
                  ),
                if (chosen != null)
                  Positioned.fromRect(
                    rect: lens,
                    child: IgnorePointer(
                      child: KLens(
                        key: const ValueKey('nav-top-lens'),
                        radius: lens.height / 2,
                        lit: lit,
                      ),
                    ),
                  ),
                for (final (i, tab) in tabs.indexed)
                  Positioned(
                    key: ValueKey(('tab', _idOf(widget.tabs[i]))),
                    left: tabLeft(i),
                    top: 0,
                    width: widths[i],
                    height: rowH,
                    child: BarPlace(opacity: i == at ? 1 : fade, child: tab),
                  ),
                ...signs,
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
    required this.onFocus,
  });

  final GlassNavItem item;
  final bool word;
  final TextStyle? style;
  final bool selected;
  final bool lit;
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
                  // Which one is chosen says the lens, not a fainter word.
                  style: style?.copyWith(color: color),
                )
              : item.sign ??
                    Icon(item.icon, size: d.isTv ? 19 : 20, color: color),
        ),
      ),
    );
    // On a TV nothing points at a sign; one tree, so a word that becomes a
    // sign keeps the focus.
    return word || d.isTv
        ? body
        : Tooltip(message: item.label, excludeFromSemantics: true, child: body);
  }
}
