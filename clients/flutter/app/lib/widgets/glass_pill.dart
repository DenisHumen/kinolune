// SPDX-License-Identifier: MPL-2.0
//
// Chips of redesign v2 (DSN-030): the matte capsule ([MatteSurface]),
// its chip states ([GlassPillSurface]) and the text chip ([FilterPill]).
// Filters, sort, tabs, toggles and recent searches of every page use them,
// so the chips of the app look alike (docs/design/design-system-v2.md §1).

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show PaGlass, PaGlassMode, PaGlassSettings;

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
    this.autofocus = false,
  });

  /// The remote starts here (a row of choices in a sheet).
  final bool autofocus;

  final String label;
  final bool selected;

  /// Null: not now.
  final VoidCallback? onTap;
  final IconData? icon;

  /// Read by screen readers instead of [label].
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    return KFocusable(
      onActivate: onTap,
      autofocus: autofocus,
      radius: 999,
      light: false,
      focusScale: d.focusScaleButton,
      semanticLabel: semanticLabel ?? label,
      // The lens is only seen: a screen reader has to hear the choice too.
      selected: selected ? true : null,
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
              // Large text on a narrow phone goes on to a second line.
              Flexible(
                child: ExcludeSemantics(
                  child: Text(
                    label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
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
              ),
            ],
          ),
        );
      },
    );
  }
}

/// The capsule of a chip: matte at rest, a lens when selected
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
  /// At rest the primary text colour: the capsule is faint on the
  /// dark backdrop, the label is what reads as a chip.
  static Color foreground({required bool focused, required bool selected}) =>
      focused ? KColors.focusLabel : KColors.textPrimary;

  @override
  Widget build(BuildContext context) {
    final shape = BorderRadius.circular(999);
    return MatteSurface(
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

/// The matte capsule of a chip (DSN-053). Chips lie on the page or on a
/// sheet, over almost even colour: a blur there costs a pass for every chip
/// and shows nothing. Glass is for what floats over the content.
class MatteSurface extends StatelessWidget {
  const MatteSurface({
    super.key,
    required this.borderRadius,
    required this.child,
  });

  final BorderRadius borderRadius;
  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: PaGlassSettings.modeOf(context) == PaGlassMode.opaque
          ? PaGlassSettings.schemeOf(context).thin.fallback
          : PaGlass.matteOf(context),
      borderRadius: borderRadius,
    ),
    child: child,
  );
}
