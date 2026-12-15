// SPDX-License-Identifier: MPL-2.0
//
// Focus in forms and sheets on TV (BUG-063, TV-002): a dialog form opens
// with focus on its first text field, so the first press of the remote
// types there instead of landing on the «Back» arrow of the title; its
// buttons in focus look like the buttons of the pages (white fill, dark
// label) with the focus ring of the design tokens (`focus.ring`,
// `focus.ring-width`); rows of a sheet get the same ring. Off TV nothing
// changes: the pointer and the touch screen keep Material's own look.

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaTokens;

import '../theme/kinolune_theme.dart';

/// Wraps a dialog form: on TV, the first text field takes focus when the
/// form shows up (opened, or the kind chosen in the same dialog) with
/// nothing in it focused, and buttons in focus are drawn as on the pages.
class TvFormFocus extends StatefulWidget {
  const TvFormFocus({super.key, required this.child});

  final Widget child;

  @override
  State<TvFormFocus> createState() => _TvFormFocusState();
}

class _TvFormFocusState extends State<TvFormFocus> {
  /// Only watches focus inside the form: never focused itself, no stop.
  final _node = FocusNode(
    debugLabel: 'tv-form',
    canRequestFocus: false,
    skipTraversal: true,
  );

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  void _focusFirstField() {
    if (!mounted || _node.hasFocus) return;
    // Nothing chosen in the form yet: focus is nowhere, on the dialog's
    // own scope, or still on the page under the dialog that just opened.
    final primary = FocusManager.instance.primaryFocus;
    final pctx = primary?.context;
    if (primary != null &&
        !(primary is FocusScopeNode && _node.ancestors.contains(primary)) &&
        pctx != null &&
        pctx.mounted &&
        ModalRoute.of(pctx) == ModalRoute.of(context)) {
      return;
    }
    final nodes = _node.traversalDescendants.toList();
    // A flow that places its own focus (the SMB steps focus the server
    // found on the network) is left alone.
    for (final n in nodes) {
      final ctx = n.context;
      if (ctx != null &&
          ctx.mounted &&
          ctx.findAncestorWidgetOfExactType<TvFormFocusOptOut>() != null) {
        return;
      }
    }
    for (final n in nodes) {
      if (n is FocusScopeNode || !n.canRequestFocus) continue;
      final ctx = n.context;
      if (ctx == null || !ctx.mounted) continue;
      if (ctx.widget is EditableText ||
          ctx.findAncestorWidgetOfExactType<EditableText>() != null) {
        n.requestFocus();
        return;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final child = Focus(focusNode: _node, child: widget.child);
    if (!KDensity.of(context).isTv) return child;
    // Each time the dialog builds its content anew (opened, or a kind
    // picked in the chooser); the form's own rebuilds do not come here.
    WidgetsBinding.instance.addPostFrameCallback((_) => _focusFirstField());
    return Theme(data: tvFormTheme(Theme.of(context)), child: child);
  }
}

/// Marks a form that places its own focus on TV: [TvFormFocus] does not
/// move the focus to its first text field.
class TvFormFocusOptOut extends StatelessWidget {
  const TvFormFocusOptOut({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}

/// [base] with the TV focus look of forms: buttons in focus as the
/// buttons of the pages (`focus.fill`, `focus.label`) with the focus
/// ring, and a visible focus fill on list and switch rows.
ThemeData tvFormTheme(ThemeData base) {
  WidgetStateProperty<T?> focused<T>(T value, WidgetStateProperty<T?>? or) =>
      WidgetStateProperty.resolveWith<T?>(
        (s) => s.contains(WidgetState.focused) ? value : or?.resolve(s),
      );
  final ring = BorderSide(
    color: KColors.focusRing,
    width: PaTokens.focusRingWidth,
  );
  ButtonStyle tv(ButtonStyle? s) => (s ?? const ButtonStyle()).copyWith(
    backgroundColor: focused<Color>(KColors.focusFill, s?.backgroundColor),
    foregroundColor: focused<Color>(KColors.focusLabel, s?.foregroundColor),
    iconColor: focused<Color>(KColors.focusLabel, s?.iconColor),
    side: focused<BorderSide>(ring, s?.side),
  );
  return base.copyWith(
    focusColor: KColors.focusRing.withValues(alpha: .24),
    textButtonTheme: TextButtonThemeData(style: tv(base.textButtonTheme.style)),
    filledButtonTheme: FilledButtonThemeData(
      style: tv(base.filledButtonTheme.style),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: tv(base.outlinedButtonTheme.style),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: tv(base.elevatedButtonTheme.style),
    ),
    iconButtonTheme: IconButtonThemeData(style: tv(base.iconButtonTheme.style)),
  );
}

/// The focus ring of a row in a sheet or a list on TV (BUG-063): drawn
/// over the row while it, or a control in it, has focus. Off TV it draws
/// nothing; the tree is the same, so focus nodes inside are kept.
class TvFocusRing extends StatefulWidget {
  const TvFocusRing({super.key, required this.child, this.radius = 12});

  final Widget child;
  final double radius;

  @override
  State<TvFocusRing> createState() => _TvFocusRingState();
}

class _TvFocusRingState extends State<TvFocusRing> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final on = _focused && KDensity.of(context).isTv;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (v) {
        if (v != _focused) setState(() => _focused = v);
      },
      child: DecoratedBox(
        key: const ValueKey('tv-focus-ring'),
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(widget.radius),
          border: Border.all(
            color: on ? KColors.focusRing : Colors.transparent,
            width: PaTokens.focusRingWidth,
          ),
        ),
        child: widget.child,
      ),
    );
  }
}
