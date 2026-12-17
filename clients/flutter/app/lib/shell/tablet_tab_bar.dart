// SPDX-License-Identifier: MPL-2.0
//
// The tab bar of a tablet held upright (DSN-046): as on an iPad, the tabs
// are words on a glass capsule at the top of the page, which keeps its whole
// width. A wide window has the sidebar instead.

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaGlass, PaGlassLevel;

import '../theme/kinolune_theme.dart';
import 'chrome_veil.dart';
import 'phone_tab_bar.dart' show PhoneTab;

class TabletTabBar extends StatelessWidget {
  const TabletTabBar({
    super.key,
    required this.tabs,
    required this.selected,
    required this.onSelected,
    required this.iconOnly,
  });

  final List<PhoneTab> tabs;
  final int? selected;
  final ValueChanged<int> onSelected;

  /// Tabs drawn as a glyph without its word (Search).
  final Set<int> iconOnly;

  static const height = 48.0;

  @override
  Widget build(BuildContext context) => MediaQuery.withClampedTextScaling(
    maxScaleFactor: 1.3,
    child: LayoutBuilder(
      builder: (context, box) =>
          _bar(context, words: _wordsWidth(context) <= box.maxWidth),
    ),
  );

  /// BUG-174: how wide the bar is with its words. On a small tablet they do
  /// not fit, and a tab past the edge is a tab nobody finds.
  double _wordsWidth(BuildContext context) {
    final style = Theme.of(context).textTheme.titleSmall
        ?.copyWith(fontWeight: FontWeight.w600);
    var width = 8.0;
    for (final (i, t) in tabs.indexed) {
      if (iconOnly.contains(i)) {
        width += 21 + 24;
        continue;
      }
      final text = TextPainter(
        text: TextSpan(text: t.label, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      width += text.width.ceilToDouble() + 32;
      text.dispose();
    }
    return width;
  }

  /// Without [words] every tab is its glyph, the name in the tooltip.
  Widget _bar(BuildContext context, {required bool words}) {
    final radius = BorderRadius.circular(height / 2);
    return PaGlass(
      key: const ValueKey('nav-top-glass'),
      level: PaGlassLevel.thick,
      borderRadius: radius,
      // BUG-124: the words keep their contrast over any picture.
      child: ChromeVeil(
        radius: height / 2,
        child: SizedBox(
          height: height,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.all(4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (i, t) in tabs.indexed)
                  _TopTab(
                    tab: t,
                    selected: i == selected,
                    index: i,
                    count: tabs.length,
                    iconOnly: !words || iconOnly.contains(i),
                    onTap: () => onSelected(i),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TopTab extends StatelessWidget {
  const _TopTab({
    required this.tab,
    required this.selected,
    required this.index,
    required this.count,
    required this.iconOnly,
    required this.onTap,
  });

  final PhoneTab tab;
  final bool selected;
  final int index;
  final int count;
  final bool iconOnly;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = selected ? KColors.accentSoft : KColors.textPrimary;
    final radius = BorderRadius.circular(TabletTabBar.height / 2);
    return Semantics(
      container: true,
      button: true,
      selected: selected,
      label:
          '${tab.label}\n${MaterialLocalizations.of(context).tabLabel(tabIndex: index + 1, tabCount: count)}',
      onTap: onTap,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          key: ValueKey('nav-top-tab-$index'),
          excludeFromSemantics: true,
          splashFactory: NoSplash.splashFactory,
          highlightColor: Colors.transparent,
          hoverColor: KColors.overlay(.06),
          borderRadius: radius,
          onTap: onTap,
          child: ExcludeSemantics(
            child: Ink(
              decoration: BoxDecoration(
                color: selected ? KColors.overlay(.12) : null,
                borderRadius: radius,
              ),
              padding: EdgeInsets.symmetric(horizontal: iconOnly ? 12 : 16),
              child: Center(
                child: iconOnly
                    ? Tooltip(
                        message: tab.label,
                        child: Icon(tab.icon, size: 21, color: color),
                      )
                    : Text(
                        tab.label,
                        maxLines: 1,
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          color: color,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
