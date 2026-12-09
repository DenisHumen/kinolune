// SPDX-License-Identifier: MPL-2.0
//
// Chips of redesign v2 (DSN-030): the frosted capsule ([FrostedSurface]),
// its chip states ([GlassPillSurface]) and the text chip ([FilterPill]).
// Filters, sort, tabs, toggles and recent searches of every page use them,
// so the chips of the app look alike (docs/design/design-system-v2.md §1).

import 'dart:ui' show ImageFilter;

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
    this.prominent = false,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;

  /// Read by screen readers instead of [label].
  final String? semanticLabel;

  /// A button rather than a filter (the sort menu): the primary text colour
  /// at rest, never the accent fill.
  final bool prominent;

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
          prominent: prominent,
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

/// The capsule of a chip: frosted glass with a thin stroke at rest, the
/// accent when selected, the focus fill under the pointer or the remote's
/// focus.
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
  static Color foreground({
    required bool focused,
    required bool selected,
    bool prominent = false,
  }) => focused
      ? KColors.focusLabel
      : (selected
            ? KColors.onAccent
            : (prominent ? KColors.textPrimary : KColors.textSecondary));

  @override
  Widget build(BuildContext context) {
    final shape = BorderRadius.circular(999);
    return FrostedSurface(
      borderRadius: shape,
      stroke: !selected && !focused,
      child: AnimatedContainer(
        duration: KMotion.focus,
        padding: padding,
        decoration: BoxDecoration(
          color: focused
              ? KColors.focusFill
              : (selected ? KColors.accent : Colors.transparent),
          borderRadius: shape,
        ),
        child: child,
      ),
    );
  }
}

/// Frosted glass for small controls with text (chips, the search field):
/// the blur and tint of the `glass.<level>` tokens like [PaGlass], without
/// its rim and sheen — on a 30 px chip they outweigh the label (and the
/// contrast check reads them as the text colour). [stroke] draws a thin
/// hairline at the very edge instead, outside the text, so the capsule keeps
/// its shape on a dark backdrop. Opaque where [PaGlass] is (weak device,
/// «Уменьшить прозрачность», high contrast).
///
/// The blur is [BackdropFilter.grouped]: put a [BackdropGroup] above a row
/// of chips and the engine captures the backdrop once for the whole row.
class FrostedSurface extends StatelessWidget {
  const FrostedSurface({
    super.key,
    required this.borderRadius,
    required this.child,
    this.level = PaGlassLevel.regular,
    this.stroke = false,
  });

  final BorderRadius borderRadius;
  final PaGlassLevel level;
  final bool stroke;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = PaGlassSettings.schemeOf(context).level(level);
    final opaque = PaGlassSettings.modeOf(context) == PaGlassMode.opaque;
    final box = DecoratedBox(
      decoration: BoxDecoration(
        color: opaque ? t.fallback : t.tint,
        borderRadius: borderRadius,
        border: stroke ? Border.all(color: KColors.stroke) : null,
      ),
      child: child,
    );
    if (opaque) return box;
    final sigma = PaGlass.sigmaOf(t.blur);
    return ClipRRect(
      borderRadius: borderRadius,
      child: BackdropFilter.grouped(
        filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
        child: box,
      ),
    );
  }
}
