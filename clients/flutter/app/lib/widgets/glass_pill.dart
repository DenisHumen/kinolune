// SPDX-License-Identifier: MPL-2.0
//
// Chips of redesign v2 (DSN-030): the frosted capsule ([FrostedSurface]),
// its chip states ([GlassPillSurface]) and the text chip ([FilterPill]).
// Filters, sort, tabs, toggles and recent searches of every page use them,
// so the chips of the app look alike (docs/design/design-system-v2.md §1).

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show
        PaGlass,
        PaGlassLevel,
        PaGlassMode,
        PaGlassSchemeLevel,
        PaGlassSettings;

import '../theme/kinolune_theme.dart';
import 'focusable.dart';

/// A text chip (optionally with a leading icon) on [GlassPillSurface].
class FilterPill extends StatelessWidget {
  const FilterPill({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.icon,
    this.semanticLabel,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;

  /// Read by screen readers instead of [label].
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    return KFocusable(
      onActivate: onTap,
      radius: 999,
      light: false,
      focusScale: d.focusScaleButton,
      semanticLabel: semanticLabel ?? label,
      builder: (context, focused) {
        final fg = GlassPillSurface.foreground(
          focused: focused,
          selected: selected,
        );
        return GlassPillSurface(
          focused: focused,
          selected: selected,
          padding: EdgeInsets.symmetric(
            horizontal: d.isTv ? 16 : 14,
            vertical: d.isTv ? 6 : 7,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: d.type.caption + 4, color: fg),
                const SizedBox(width: 6),
              ],
              ExcludeSemantics(
                child: Text(
                  label,
                  // One weight in every state: the chip keeps its width
                  // when it is picked, so its neighbours (and the TV focus)
                  // do not jump.
                  style: Theme.of(context).textTheme.labelLarge?.copyWith(
                    fontSize: d.type.caption + 1,
                    color: fg,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// The capsule of a chip: frosted glass at rest, a lens when selected
/// (DSN-053: as in the navigation), the focus fill under the pointer or the
/// remote's focus. White is the focus only: on a TV two white capsules would
/// not say which one the remote is on.
class GlassPillSurface extends StatelessWidget {
  const GlassPillSurface({
    super.key,
    required this.focused,
    required this.selected,
    required this.padding,
    required this.child,
  });

  final bool focused;
  final bool selected;
  final EdgeInsetsGeometry padding;
  final Widget child;

  /// Text and icon colour on the capsule.
  /// At rest the primary text colour: the frosted capsule is faint on the
  /// dark backdrop, the label is what reads as a chip.
  static Color foreground({required bool focused, required bool selected}) =>
      focused ? KColors.focusLabel : KColors.textPrimary;

  @override
  Widget build(BuildContext context) {
    final shape = BorderRadius.circular(999);
    return FrostedSurface(
      borderRadius: shape,
      child: AnimatedContainer(
        duration: KMotion.focus,
        padding: padding,
        decoration: BoxDecoration(
          color: focused
              ? KColors.focusFill
              : KColors.overlay(selected ? .2 : 0),
          borderRadius: shape,
        ),
        // The line of a chosen chip is what tells it from the others
        // (WCAG 1.4.11).
        foregroundDecoration: BoxDecoration(
          borderRadius: shape,
          border: Border.all(
            color: KColors.textPrimary.withValues(
              alpha: selected && !focused ? .8 : 0,
            ),
            width: 1.25,
          ),
        ),
        child: child,
      ),
    );
  }
}

/// Frosted glass for small controls with text (chips, the search field):
/// the blur and tint of the `glass.<level>` tokens like [PaGlass], without
/// its rim and sheen — on a 30 px chip they outweigh the label (and the
/// contrast check reads them as the text colour; so would a hairline
/// border). Opaque where [PaGlass] is (weak device, «Уменьшить
/// прозрачность», high contrast).
///
/// The blur is [BackdropFilter.grouped]: put a [BackdropGroup] above a row
/// of chips and the engine captures the backdrop once for the whole row.
class FrostedSurface extends StatelessWidget {
  const FrostedSurface({
    super.key,
    required this.borderRadius,
    required this.child,
    this.level = PaGlassLevel.thin,
  });

  final BorderRadius borderRadius;
  final PaGlassLevel level;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = PaGlassSettings.schemeOf(context).level(level);
    final opaque = PaGlassSettings.modeOf(context) == PaGlassMode.opaque;
    final box = DecoratedBox(
      decoration: BoxDecoration(
        color: opaque ? t.fallback : t.tint,
        borderRadius: borderRadius,
      ),
      child: child,
    );
    if (opaque) return box;
    return ClipRRect(
      borderRadius: borderRadius,
      child: BackdropFilter.grouped(
        // DSN-034: the same blur and saturation as PaGlass.
        filter: PaGlass.backdropFilterOf(t),
        child: box,
      ),
    );
  }
}
