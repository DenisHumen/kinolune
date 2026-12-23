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

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show PaDrop, PaGlassDrops, PaSpectralBorder;

import '../theme/kinolune_theme.dart';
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

  /// The page is scrolled down: the bar steps back. Tapping the drop that
  /// is left opens it again.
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

  void _tap(int i) {
    // The drop that is left opens the bar; the tabs are then in reach.
    if (_back?.value ?? false) {
      widget.back!.value = false;
      return;
    }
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
        builder: (context, box) => ListenableBuilder(
          listenable: Listenable.merge([_step, _lens]),
          builder: (context, _) => _bar(context, box.maxWidth),
        ),
      ),
    ),
  );

  Widget _bar(BuildContext context, double width) {
    final t = _step.value;
    final n = widget.tabs.length;
    final count = n + 1;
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
    final fade = (1 - t * 2.4).clamp(0.0, 1.0);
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

    return PaGlassDrops(
      key: const ValueKey('nav-tabs-glass'),
      blend: 5 + 34 * near,
      glint: ((lens.center.dx / width) * 2 - 1).clamp(-1.0, 1.0) * .7,
      drops: [PaDrop.capsule(capsule), PaDrop.capsule(search)],
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          if (lensOn > 0)
            Positioned.fromRect(
              rect: lens,
              child: IgnorePointer(
                child: Opacity(
                  opacity: lensOn,
                  child: CustomPaint(
                    key: const ValueKey('nav-tabs-lens'),
                    foregroundPainter: PaSpectralBorder(
                      radius: lens.height / 2,
                      width: .8,
                      gap: -.8,
                      opacity: .3,
                      quiet: true,
                    ),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: KColors.overlay(.13),
                        borderRadius: BorderRadius.circular(lens.height),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          for (final (i, tab) in widget.tabs.indexed)
            Positioned(
              left: tabLeft(i),
              top: 0,
              bottom: 0,
              width: tabW,
              child: IgnorePointer(
                ignoring: i != pivot && fade < .3,
                child: Opacity(
                  opacity: i == pivot ? 1 : fade,
                  alwaysIncludeSemantics: true,
                  child: _Tab(
                    tab: tab,
                    selected: i == at,
                    index: i,
                    count: count,
                    word: fade,
                    onTap: () => _tap(i),
                  ),
                ),
              ),
            ),
          Positioned.fromRect(
            key: const ValueKey('nav-search-glass'),
            rect: search,
            child: _Tab(
              tab: widget.search,
              selected: widget.searchSelected,
              index: n,
              count: count,
              showLabel: false,
              onTap: widget.onSearch,
            ),
          ),
        ],
      ),
    );
  }
}

class _Tab extends StatelessWidget {
  const _Tab({
    required this.tab,
    required this.selected,
    required this.index,
    required this.count,
    required this.onTap,
    this.showLabel = true,
    this.word = 1,
  });

  final PhoneTab tab;
  final bool selected;
  final int index;
  final int count;
  final bool showLabel;

  /// 0..1: the word under the sign goes as the bar steps back.
  final double word;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = selected
        ? KColors.textPrimary
        : KColors.textPrimary.withValues(alpha: .82);
    final icon = Icon(
      selected ? tab.selectedIcon : tab.icon,
      size: showLabel ? 23 : 24,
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
            child: showLabel
                ? Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      icon,
                      if (word > 0)
                        ClipRect(
                          child: Align(
                            heightFactor: word,
                            child: Opacity(
                              opacity: word,
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(2, 2, 2, 0),
                                child: Text(
                                  tab.label,
                                  maxLines: 1,
                                  softWrap: false,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.labelSmall
                                      ?.copyWith(
                                        color: color,
                                        fontSize: 11,
                                        height: 1.2,
                                        fontWeight: FontWeight.w600,
                                      ),
                                ),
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
