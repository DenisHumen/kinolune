// SPDX-License-Identifier: MPL-2.0
//
// Focus in forms and sheets on TV (BUG-063, TV-002): a dialog form opens
// with focus on its first text field, so the first press of the remote
// types there instead of landing on the «Back» arrow of the title; a window
// without fields starts at its first answer or its closing button; its
// buttons in focus look like the buttons of the pages (white fill, dark
// label) with the focus ring of the design tokens (`focus.ring`,
// `focus.ring-width`); rows of a sheet get the same ring. Off TV nothing
// changes: the pointer and the touch screen keep Material's own look.

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaTokens;

import '../theme/kinolune_theme.dart';

/// Wraps a dialog form: on TV, the first text field (or what stands for it,
/// [TvFocusPlace]) takes focus when the form shows up (opened, or the kind
/// chosen in the same dialog) with nothing in it focused, and buttons in
/// focus are drawn as on the pages.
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

  /// The text field the remote was on last.
  FocusNode? _typed;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_remember);
  }

  void _remember() {
    final n = FocusManager.instance.primaryFocus;
    final ctx = n?.context;
    if (ctx == null || !_node.hasFocus) return;
    _typed = _isField(ctx) ? n : null;
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_remember);
    _node.dispose();
    super.dispose();
  }

  /// Lit only because nothing better was there yet (a list still being
  /// read): what comes later takes the focus from it.
  FocusNode? _standIn;

  void _focusFirst() {
    if (!mounted) return;
    final primary = FocusManager.instance.primaryFocus;
    if (_node.hasFocus && (primary == null || primary != _standIn)) return;
    // Nothing chosen in the form yet: focus is nowhere, on the dialog's
    // own scope, or still on the page under the dialog that just opened.
    final pctx = primary?.context;
    if (primary != null &&
        primary != _standIn &&
        !(primary is FocusScopeNode && _node.ancestors.contains(primary)) &&
        pctx != null &&
        pctx.mounted &&
        ModalRoute.of(pctx) == ModalRoute.of(context)) {
      return;
    }
    if (_focusAction()) return;
    FocusNode? best;
    var rank = TvFocusRank.values.length;
    for (final n in _node.traversalDescendants) {
      if (n is FocusScopeNode || !n.canRequestFocus) continue;
      final ctx = n.context;
      if (ctx == null || !ctx.mounted) continue;
      final r = _rankOf(ctx).index;
      if (r < rank) {
        best = n;
        rank = r;
      }
    }
    if (best == null || best == primary) return;
    _standIn = rank > TvFocusRank.field.index ? best : null;
    best.requestFocus();
  }

  /// «Done» closed the keyboard and the same question is still here, with
  /// an error perhaps: on to its action (BUG-681). On a field the remote
  /// would open the keyboard again, over the words that say what is wrong.
  bool _focusAction() {
    if (_typed?.context?.mounted != true) return false;
    for (final n in _node.traversalDescendants) {
      final ctx = n.context;
      if (n is FocusScopeNode || !n.canRequestFocus) continue;
      if (ctx == null || !ctx.mounted) continue;
      if (_rankOf(ctx) != TvFocusRank.action) continue;
      _standIn = null;
      n.requestFocus();
      return true;
    }
    return false;
  }

  static bool _isField(BuildContext ctx) =>
      ctx.widget is EditableText ||
      ctx.findAncestorWidgetOfExactType<EditableText>() != null;

  static TvFocusRank _rankOf(BuildContext ctx) {
    final own = ctx.widget;
    if (own is Focus && own.autofocus) return TvFocusRank.asked;
    final field = own is EditableText
        ? own
        : ctx.findAncestorWidgetOfExactType<EditableText>();
    if (field != null) {
      // A name that is known already: the form asks for the password first.
      return field.autofocus ? TvFocusRank.asked : TvFocusRank.field;
    }
    return ctx.findAncestorWidgetOfExactType<TvFocusPlace>()?.rank ??
        TvFocusRank.answer;
  }

  @override
  Widget build(BuildContext context) {
    final child = Focus(focusNode: _node, child: widget.child);
    if (!KDensity.of(context).isTv) return child;
    // Each time the dialog builds its content anew (opened, or a kind
    // picked in the chooser); the form's own rebuilds do not come here.
    WidgetsBinding.instance.addPostFrameCallback((_) => _focusFirst());
    return Theme(data: tvFormTheme(Theme.of(context)), child: child);
  }
}

/// Where the remote starts in a window, the best place first.
enum TvFocusRank {
  /// What asked for the focus itself.
  asked,
  field,
  answer,

  /// The main action of the window.
  action,

  /// Another way on, or the way out.
  other,

  /// A round button beside the title or over a list.
  aside,
}

/// Which part of a window [child] is, for the remote (DSN-054): a window
/// without a field starts at its first answer, one without answers at its
/// action or its closing button, so that something is always lit.
class TvFocusPlace extends StatelessWidget {
  const TvFocusPlace(this.rank, {super.key, required this.child});

  final TvFocusRank rank;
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
