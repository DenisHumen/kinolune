// SPDX-License-Identifier: MPL-2.0
//
// The tab bar of the phone (DSN-046): the tabs sit on one floating glass
// capsule with a lens under the current one, Search stands apart in a circle
// at the trailing end. The same on Android: the app looks one way on every
// touch screen.
//
// DSN-053: capsule and circle are two drops on one surface of glass. The
// lens goes over like a drop of water; on its way to Search it pulls the
// glass along and the two flow together for a moment. While the page is
// scrolled down the capsule draws together to the sign of the current
// section and leaves the page to the pictures.

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show PaDrop, PaDropsClipper, PaGlassDrops;

import '../theme/kinolune_theme.dart';
import '../widgets/sliding_lens.dart' show KLens;
import 'liquid_span.dart';

/// One tab of a [PhoneTabBar].
class PhoneTab {
  const PhoneTab({
    required this.icon,
    required this.selectedIcon,
    required this.label,
  });

  final IconData icon;
  final IconData selectedIcon;
  final String label;
}

class PhoneTabBar extends StatefulWidget {
  const PhoneTabBar({
    super.key,
    required this.tabs,
    required this.selected,
    required this.onSelected,
    required this.search,
    required this.searchSelected,
    required this.onSearch,
    this.back,
  });

  final List<PhoneTab> tabs;

  /// Index in [tabs]; null when the page on screen has no tab (Settings).
  final int? selected;
  final ValueChanged<int> onSelected;
  final PhoneTab search;
  final bool searchSelected;
  final VoidCallback onSearch;

  /// The page is scrolled down: the bar steps back.
  final ValueNotifier<bool>? back;

  static const height = 58.0;

  @override
  State<PhoneTabBar> createState() => _PhoneTabBarState();
}

class _PhoneTabBarState extends State<PhoneTabBar>
    with TickerProviderStateMixin {
  late final _lens = LiquidSpan(this);
  late final _step = LiquidStep(this);

  static const _h = PhoneTabBar.height;

  /// Stepped back the drops are a little smaller.
  static const _small = 50.0;
  static const _inset = 4.0;

  ValueListenable<bool>? get _back => widget.back;

  @override
  void initState() {
    super.initState();
    _back?.addListener(_onBack);
  }

  @override
  void didUpdateWidget(PhoneTabBar old) {
    super.didUpdateWidget(old);
    if (old.back != widget.back) {
      old.back?.removeListener(_onBack);
      _back?.addListener(_onBack);
    }
    _onBack();
  }

  void _onBack() {
    if (!mounted) return;
    final back = (_back?.value ?? false) && widget.selected != null;
    _step.go(back ? 1 : 0, still: liquidStill(context));
  }

  @override
  void dispose() {
    _back?.removeListener(_onBack);
    _lens.dispose();
    _step.dispose();
    super.dispose();
  }

  /// The drop that is left opens the bar and, as a tap on the current tab
  /// always does, takes the page to its root or to its top.
  void _tap(int i) {
    widget.back?.value = false;
    widget.onSelected(i);
  }

  @override
  Widget build(BuildContext context) => MediaQuery.withClampedTextScaling(
    // The bar keeps its height: larger text has the long-press and the
    // screen reader, as the system tab bar does.
    maxScaleFactor: 1.2,
    child: SizedBox(
      height: _h,
      child: LayoutBuilder(
        builder: (context, box) {
          // Built once: while the bar draws together they only move and fade.
          final wordSize = _wordSize(context, box.maxWidth);
          final tabs = [
            for (final (i, tab) in widget.tabs.indexed)
              _Tab(
                tab: tab,
                selected: i == widget.selected,
                index: i,
                count: widget.tabs.length + 1,
                word: _step,
                wordSize: wordSize,
                onTap: () => _tap(i),
              ),
          ];
          final search = _Tab(
            tab: widget.search,
            selected: widget.searchSelected,
            index: widget.tabs.length,
            count: widget.tabs.length + 1,
            onTap: widget.onSearch,
          );
          return ListenableBuilder(
            listenable: Listenable.merge([_step, _lens]),
            builder: (context, _) => _bar(box.maxWidth, tabs, search),
          );
        },
      ),
    ),
  );

  /// Six tabs are narrow on a small phone: the longest word sets the size of
  /// all of them, so that no word is smaller than its neighbours (BUG-456).
  double _wordSize(BuildContext context, double width) {
    final room = (width - _h - 8 - 2 * _inset) / widget.tabs.length - 4;
    var widest = 0.0;
    for (final tab in widget.tabs) {
      final painter = TextPainter(
        text: TextSpan(
          text: tab.label,
          style: DefaultTextStyle.of(context).style.merge(_wordStyle(context)),
        ),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      widest = math.max(widest, painter.width);
      painter.dispose();
    }
    // A hair less, so that rounding does not shrink the longest one again.
    return widest <= room ? _word : _word * (room - .5) / widest;
  }

  Widget _bar(double width, List<Widget> tabs, Widget searchTab) {
    final t = _step.value;
    final n = tabs.length;
    final open = Rect.fromLTWH(0, 0, width - _h - 8, _h);
    const low = (_h - _small) / 2;
    final capsule = Rect.lerp(
      open,
      const Rect.fromLTWH(0, low, _small, _small),
      t,
    )!;
    final search = Rect.lerp(
      Rect.fromLTWH(width - _h, 0, _h, _h),
      Rect.fromLTWH(width - _small, low, _small, _small),
      t,
    )!;
    final tabW = (open.width - 2 * _inset) / n;
    final at = widget.selected;
    final pivot = at ?? 0;
    final fade = _wordsAt(_step);
    double tabLeft(int i) =>
        capsule.left +
        _inset +
        pivot * tabW * (1 - t) +
        (i - pivot) * tabW -
        ((tabW - (_small - 2 * _inset)) / 2) * (i == pivot ? t : 0);

    // Where the lens stands in the open bar.
    final (l, r) = widget.searchSelected
        ? (width - _h + _inset, width - _inset)
        : (_inset + pivot * tabW, _inset + (pivot + 1) * tabW);
    if (at != null || widget.searchSelected) {
      _lens.go(l, r, still: liquidStill(context));
    }
    final lens = Rect.fromLTRB(_lens.left, _inset, _lens.right, _h - _inset);
    // Stepped back the drop itself is the sign: no lens in it.
    final lensOn = (at != null || widget.searchSelected) ? fade : 0.0;

    // At rest the two drops stand apart; while the lens passes the gap the
    // glass follows it over: a neck grows and tears again.
    final gap = (open.right + width - _h) / 2;
    final near =
        (1 - (lens.center.dx - gap).abs() / (_h / 2 + _inset)).clamp(0.0, 1.0) *
        fade;

    final drops = [PaDrop.capsule(capsule), PaDrop.capsule(search)];
    final blend = 5 + 34 * near;
    return PaGlassDrops(
      key: const ValueKey('nav-tabs-glass'),
      blend: blend,
      drops: drops,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          if (lensOn > 0)
            Positioned.fill(
              child: IgnorePointer(
                // On its way over the gap the lens stays inside the glass.
                child: ClipPath(
                  clipBehavior: _lens.moving ? Clip.antiAlias : Clip.none,
                  clipper: PaDropsClipper(drops, blend),
                  child: Stack(
                    children: [
                      Positioned.fromRect(
                        rect: lens,
                        child: Opacity(
                          opacity: lensOn,
                          child: KLens(
                            key: const ValueKey('nav-tabs-lens'),
                            radius: lens.height / 2,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          for (final (i, tab) in tabs.indexed)
            Positioned(
              left: tabLeft(i),
              top: 0,
              bottom: 0,
              width: tabW,
              child: BarPlace(opacity: i == pivot ? 1 : fade, child: tab),
            ),
          Positioned.fromRect(
            key: const ValueKey('nav-search-glass'),
            rect: search,
            child: searchTab,
          ),
        ],
      ),
    );
  }
}

const _word = 11.0;

TextStyle? _wordStyle(BuildContext context, [double size = _word]) =>
    Theme.of(context).textTheme.labelSmall?.copyWith(
      color: KColors.textPrimary,
      fontSize: size,
      height: 1.2,
      fontWeight: FontWeight.w600,
    );

class _Tab extends StatelessWidget {
  const _Tab({
    required this.tab,
    required this.selected,
    required this.index,
    required this.count,
    required this.onTap,
    this.word,
    this.wordSize = _word,
  });

  final PhoneTab tab;
  final bool selected;
  final int index;
  final int count;

  /// The step of the bar: the word under the sign goes with it. Null: a sign
  /// without a word.
  final LiquidStep? word;
  final double wordSize;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    // Which one is chosen says the lens, not a fainter word.
    final color = KColors.textPrimary;
    final icon = Icon(
      selected ? tab.selectedIcon : tab.icon,
      size: word != null ? 23 : 24,
      color: color,
    );
    return Semantics(
      container: true,
      button: true,
      selected: selected,
      // «Главная, вкладка 1 из 4», as the system bar reads it.
      label:
          '${tab.label}\n${MaterialLocalizations.of(context).tabLabel(tabIndex: index + 1, tabCount: count)}',
      onTap: onTap,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          key: ValueKey('nav-tab-$index'),
          excludeFromSemantics: true,
          splashFactory: NoSplash.splashFactory,
          highlightColor: Colors.transparent,
          hoverColor: KColors.overlay(.06),
          borderRadius: BorderRadius.circular(PhoneTabBar.height / 2),
          onTap: onTap,
          child: ExcludeSemantics(
            child: word != null
                ? Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      icon,
                      _Word(
                        step: word!,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(2, 2, 2, 0),
                          // The size already fits; never cut its end.
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              tab.label,
                              maxLines: 1,
                              softWrap: false,
                              style: _wordStyle(context, wordSize),
                            ),
                          ),
                        ),
                      ),
                    ],
                  )
                : Center(
                    child: Tooltip(message: tab.label, child: icon),
                  ),
          ),
        ),
      ),
    );
  }
}

/// How much of the words under the signs is there.
double _wordsAt(LiquidStep step) => (1 - step.value * 2.4).clamp(0.0, 1.0);

/// The word under a sign, folding away with the bar.
class _Word extends StatelessWidget {
  const _Word({required this.step, required this.child});

  final LiquidStep step;
  final Widget child;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: step,
    builder: (context, child) {
      final t = _wordsAt(step);
      return ClipRect(
        child: Align(
          heightFactor: t,
          child: Opacity(opacity: t, child: child),
        ),
      );
    },
    child: child,
  );
}
