// SPDX-License-Identifier: MPL-2.0
//
// The tab bar of the phone and tablet-portrait layout (DSN-046): as on
// iOS, the tabs sit on one floating glass capsule with a quiet lens under
// the current one, and Search stands apart in a circle at the trailing end.
// The same on Android: the app looks one way on every touch screen.

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaGlass, PaGlassLevel, PaMotion;

import '../theme/kinolune_theme.dart';
import 'chrome_veil.dart';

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

class PhoneTabBar extends StatelessWidget {
  const PhoneTabBar({
    super.key,
    required this.tabs,
    required this.selected,
    required this.onSelected,
    required this.search,
    required this.searchSelected,
    required this.onSearch,
  });

  final List<PhoneTab> tabs;

  /// Index in [tabs]; null when the page on screen has no tab (Settings).
  final int? selected;
  final ValueChanged<int> onSelected;
  final PhoneTab search;
  final bool searchSelected;
  final VoidCallback onSearch;

  static const height = 58.0;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(height / 2);
    final count = tabs.length + 1;
    final still = PaMotion.of(context).reduceMotion;
    final at = selected;
    return MediaQuery.withClampedTextScaling(
      // The bar keeps its height: larger text has the long-press and the
      // screen reader, as the system tab bar does.
      maxScaleFactor: 1.2,
      child: Row(
        children: [
          Expanded(
            child: PaGlass(
              key: const ValueKey('nav-tabs-glass'),
              // Posters pass under the labels: the denser glass.
              level: PaGlassLevel.thick,
              borderRadius: radius,
              // BUG-124: the words keep their contrast over any picture.
              child: ChromeVeil(
                radius: height / 2,
                child: SizedBox(
                  height: height,
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Stack(
                      children: [
                        if (at != null)
                          AnimatedAlign(
                            duration: still
                                ? Duration.zero
                                : const Duration(milliseconds: 320),
                            curve: Curves.easeOutCubic,
                            alignment: AlignmentDirectional(
                              tabs.length < 2
                                  ? 0
                                  : -1 + 2 * at / (tabs.length - 1),
                              0,
                            ),
                            child: FractionallySizedBox(
                              widthFactor: 1 / tabs.length,
                              heightFactor: 1,
                              child: DecoratedBox(
                                key: const ValueKey('nav-tabs-lens'),
                                decoration: BoxDecoration(
                                  color: KColors.overlay(.12),
                                  borderRadius: radius,
                                ),
                              ),
                            ),
                          ),
                        Row(
                          children: [
                            for (final (i, t) in tabs.indexed)
                              Expanded(
                                child: _Tab(
                                  tab: t,
                                  selected: i == at,
                                  index: i,
                                  count: count,
                                  onTap: () => onSelected(i),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          PaGlass(
            key: const ValueKey('nav-search-glass'),
            level: PaGlassLevel.thick,
            borderRadius: radius,
            child: ChromeVeil(
              radius: height / 2,
              child: SizedBox.square(
                dimension: height,
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: searchSelected ? KColors.overlay(.12) : null,
                      borderRadius: radius,
                    ),
                    child: _Tab(
                      tab: search,
                      selected: searchSelected,
                      index: tabs.length,
                      count: count,
                      showLabel: false,
                      onTap: onSearch,
                    ),
                  ),
                ),
              ),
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
  });

  final PhoneTab tab;
  final bool selected;
  final int index;
  final int count;
  final bool showLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = selected ? KColors.accentSoft : KColors.textPrimary;
    final icon = Icon(
      selected ? tab.selectedIcon : tab.icon,
      size: showLabel ? 24 : 25,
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
                      const SizedBox(height: 1),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 2),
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
