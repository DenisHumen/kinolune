// SPDX-License-Identifier: MPL-2.0
//
// Dialogs and sheets of redesign v2 (DSN-030, docs/design/design-system-v2.md
// §1 «Стекло»): one path for every window that opens over a screen, so the
// call sites keep plain AlertDialog / Dialog / sheet content and get the
// liquid glass of the long-press menu (UI-063) from here.
//
// - [showKDialog] is [showDialog] with the screen behind blurred and dimmed
//   and the dialog panel in thick glass (translucent over the blur). With
//   «Уменьшить прозрачность», on a weak device or in high contrast
//   ([PaGlassSettings.modeOf] is opaque) nothing is blurred and the panel
//   takes the opaque fallback colour of the glass.
// - [showKSheet] is [showModalBottomSheet] whose sheet is a [PaGlass] panel
//   with rounded top corners and a drag handle, on a phone in the hand. A
//   tablet, a computer and a TV open the same content as a window in the
//   middle (DSN-054): nothing has to rise from the bottom of a wide screen.
//
// DSN-054: a window grows out of the place that was touched or focused and
// goes back there; its edge is the thin line of light of the glass; the page
// behind steps back into the dark with half the blur it had.
//
// The theme (kinolune_theme.dart) gives plain dialogs, sheets, menus and
// snack bars the opaque glass look as well, so a call site that still uses
// showDialog looks the same apart from the blur.

import 'dart:ui' show ImageFilter, lerpDouble;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart' show GestureBinding;
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';

import '../theme/kinolune_theme.dart';
import 'focusable.dart' show KFocusLook;

/// The fill of a dialog panel over the blurred screen: the glass tint over
/// a translucent raised surface (the bare tint alone is too thin for text
/// over a busy picture).
Color kDialogGlassFill(BuildContext context) {
  final g = PaGlassSettings.schemeOf(context).thick;
  if (PaGlassSettings.modeOf(context) == PaGlassMode.opaque) {
    return g.fallback;
  }
  final dark = KColors.brightness == Brightness.dark;
  return Color.alphaBlend(
    g.tint,
    KColors.bgElevated.withValues(alpha: dark ? .66 : .86),
  );
}

/// UI-080: on a half-open iPhone Duo a window and a sheet take the half in the
/// hand, below the fold or right of it; also when they were open before the
/// fold.
Offset? get _inTheHand => defaultTargetPlatform == TargetPlatform.iOS
    ? const Offset(double.maxFinite, double.maxFinite)
    : null;

/// Shows a dialog in the v2 glass style. Same arguments as [showDialog].
Future<T?> showKDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  Color? barrierColor,
  String? barrierLabel,
  bool useSafeArea = true,
  bool useRootNavigator = true,
  RouteSettings? routeSettings,
  Offset? anchorPoint,
  TraversalEdgeBehavior? traversalEdgeBehavior,
}) {
  final opened = _openedFrom(context);
  final from = opened == null ? null : onCanvas(context, opened);
  return showDialog<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    barrierColor: barrierColor,
    barrierLabel: barrierLabel,
    useSafeArea: useSafeArea,
    useRootNavigator: useRootNavigator,
    routeSettings: routeSettings,
    anchorPoint: anchorPoint ?? _inTheHand,
    traversalEdgeBehavior: traversalEdgeBehavior,
    animationStyle: PaMotion.of(context).reduceMotion
        ? null
        : const AnimationStyle(
            duration: Duration(milliseconds: 260),
            reverseDuration: Duration(milliseconds: 160),
          ),
    builder: (context) => KGlassDialogScope(
      from: from,
      child: Builder(builder: builder),
    ),
  );
}

/// The text controllers of a window opened by a function. They live as long as
/// the window is on the screen: it closes over some frames and is laid out
/// again meanwhile (the keyboard goes down), so disposing of them right after
/// `await showKDialog` breaks the page (BUG-446). What was typed goes back
/// with [Navigator.pop].
class KDialogFields extends StatefulWidget {
  const KDialogFields({
    super.key,
    required this.initial,
    required this.builder,
  });

  /// The text each field starts with; one controller for each.
  final List<String?> initial;
  final Widget Function(BuildContext context, List<TextEditingController> texts)
  builder;

  @override
  State<KDialogFields> createState() => _KDialogFieldsState();
}

class _KDialogFieldsState extends State<KDialogFields> {
  late final _texts = [
    for (final text in widget.initial) TextEditingController(text: text),
  ];

  @override
  void dispose() {
    for (final text in _texts) {
      text.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _texts);
}

/// The box of [context] on the screen: a menu opens beside it.
Rect? globalBoxOf(BuildContext context) {
  final box = context.findRenderObject();
  return box is RenderBox && box.attached && box.hasSize
      ? box.localToGlobal(Offset.zero) & box.size
      : null;
}

/// A point of the screen on the canvas the pages are laid out on: the TV mode
/// of a computer draws them larger ([TvModeScale]), so the two differ there.
Offset onCanvas(BuildContext context, Offset global) {
  final box = Navigator.maybeOf(
    context,
    rootNavigator: true,
  )?.context.findRenderObject();
  return box is RenderBox && box.attached && box.hasSize
      ? box.globalToLocal(global)
      : global;
}

/// Where the last touch or click was, and how long ago.
Offset? _touch;
final _sinceTouch = Stopwatch();

/// A window that comes later than this did not come from the touch.
const _touchLives = Duration(milliseconds: 1200);
bool _watching = false;

/// Remembers the touches of the app, for the windows that grow out of them.
void watchTouches() {
  if (_watching) return;
  _watching = true;
  GestureBinding.instance.pointerRouter.addGlobalRoute((e) {
    if (e is PointerDownEvent || e is PointerUpEvent) {
      _touch = e.position;
      _sinceTouch
        ..reset()
        ..start();
    }
  });
}

/// The place a window opens from: the focus of the remote or the keyboard,
/// otherwise the last touch. Null: the middle.
Offset? _openedFrom(BuildContext context) {
  if (FocusManager.instance.highlightMode == FocusHighlightMode.traditional &&
      (KDensity.of(context).isTv || KFocusLook.of(context))) {
    final box = FocusManager.instance.primaryFocus?.context?.findRenderObject();
    if (box is RenderBox && box.attached && box.hasSize) {
      return box.localToGlobal(box.size.center(Offset.zero));
    }
  }
  // A window that opens by itself comes from the middle.
  return _sinceTouch.elapsed > _touchLives ? null : _touch;
}

/// Gives the dialogs below the v2 glass: blurs the screen behind (unless
/// the glass is opaque) and paints the dialog panels with
/// [kDialogGlassFill]. [showKDialog] puts it around its builder; a custom
/// route may use it directly.
class KGlassDialogScope extends StatelessWidget {
  const KGlassDialogScope({super.key, this.from, required this.child});

  /// The place the window grows out of, on the canvas ([onCanvas]); null: its
  /// own middle.
  final Offset? from;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final opaque = PaGlassSettings.modeOf(context) == PaGlassMode.opaque;
    Widget result = Theme(
      data: theme.copyWith(
        dialogTheme: theme.dialogTheme.copyWith(
          backgroundColor: kDialogGlassFill(context),
          shape: KEdgeShape(
            borderRadius: BorderRadius.circular(
              KDensity.of(context).panelRadius,
            ),
            quiet: PaSpectralDecoration.quietOf(context),
            dark: PaSpectralDecoration.darkOf(context),
          ),
        ),
      ),
      child: _grow(context, child),
    );
    if (!opaque) {
      // No clip: the filter takes in the whole screen behind the dialog,
      // so the panel on top reads as frosted glass.
      final sigma = PaGlass.sigmaOf(
        PaGlassSettings.schemeOf(context).thin.blur * .5,
      );
      result = BackdropFilter(
        key: const ValueKey('k-dialog-blur'),
        // Under another window it rests: that one blurs all of it.
        enabled: ModalRoute.isCurrentOf(context) ?? true,
        filter: ImageFilter.blur(
          sigmaX: sigma,
          sigmaY: sigma,
          tileMode: TileMode.clamp,
        ),
        child: result,
      );
    }
    return result;
  }

  /// The window comes a little out of [from] and goes back into it. The
  /// blur stays still.
  Widget _grow(BuildContext context, Widget child) {
    final motion = PaMotion.of(context);
    final route = ModalRoute.of(context)?.animation;
    if (motion.reduceMotion || route == null) return child;
    final screen = MediaQuery.sizeOf(context);
    final at = from;
    return ScaleTransition(
      alignment: at == null || screen.isEmpty
          ? Alignment.center
          : Alignment(
              (at.dx / screen.width * 2 - 1).clamp(-1.0, 1.0),
              (at.dy / screen.height * 2 - 1).clamp(-1.0, 1.0),
            ),
      scale: Tween<double>(begin: .9, end: 1).animate(
        CurvedAnimation(
          parent: route,
          curve: motion.emphasized,
          reverseCurve: Curves.easeInCubic,
        ),
      ),
      child: child,
    );
  }
}

/// The rounded box of a window with the line of light of the glass on its
/// edge ([PaSpectralDecoration]).
class KEdgeShape extends RoundedRectangleBorder {
  const KEdgeShape({
    required BorderRadius super.borderRadius,
    this.quiet = false,
    this.dark = false,
    this.opacity = 1,
  });

  /// A plain line instead of the colours.
  final bool quiet;

  /// On a light page.
  final bool dark;
  final double opacity;

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    final painter = PaSpectralDecoration(
      radius: (borderRadius as BorderRadius).topLeft.x,
      light: PaEdgeLight.quiet,
      quiet: quiet,
      dark: dark,
      opacity: opacity,
    ).createBoxPainter();
    painter
      ..paint(canvas, rect.topLeft, ImageConfiguration(size: rect.size))
      ..dispose();
  }

  @override
  ShapeBorder? lerpFrom(ShapeBorder? a, double t) => a is KEdgeShape
      ? KEdgeShape(
          borderRadius: BorderRadius.lerp(
            a.borderRadius as BorderRadius,
            borderRadius as BorderRadius,
            t,
          )!,
          quiet: quiet,
          dark: dark,
          opacity: lerpDouble(a.opacity, opacity, t)!,
        )
      : super.lerpFrom(a, t);

  @override
  bool operator ==(Object other) =>
      other is KEdgeShape &&
      other.borderRadius == borderRadius &&
      other.quiet == quiet &&
      other.dark == dark &&
      other.opacity == opacity;

  @override
  int get hashCode => Object.hash(borderRadius, quiet, dark, opacity);
}

/// Shows a modal sheet in the v2 glass style. Same arguments as
/// [showModalBottomSheet]; `backgroundColor` and `shape` of the call site
/// are not needed (the glass draws them). Only a phone in the hand has a
/// sheet; a tablet, a computer and a TV open the content as a window.
///
/// BUG-148: over the whole window by default. Inside the section's own
/// navigator the mini player and the tab bar lie above the sheet and cover
/// its last rows.
Future<T?> showKSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool isScrollControlled = false,
  bool useSafeArea = false,
  bool useRootNavigator = true,
  bool isDismissible = true,
  bool enableDrag = true,
  bool? showDragHandle,
  BoxConstraints? constraints,
  Color? barrierColor,
  RouteSettings? routeSettings,
}) {
  final d = KDensity.of(context);
  if (!d.isCompact(context)) {
    final side = d.isTv ? 48.0 : 24.0;
    return showKDialog<T>(
      context: context,
      barrierDismissible: isDismissible,
      barrierColor: barrierColor,
      useRootNavigator: useRootNavigator,
      routeSettings: routeSettings,
      builder: (context) => Dialog(
        key: const ValueKey('k-sheet-tv'),
        insetPadding: EdgeInsets.all(side),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: constraints?.maxWidth ?? (d.isTv ? 620 : 520),
            maxHeight: MediaQuery.sizeOf(context).height - 2 * side,
          ),
          // A sheet has its handle there; a window has air.
          child: Padding(
            padding: EdgeInsets.only(top: d.isTv ? 0 : 10),
            child: Builder(builder: builder),
          ),
        ),
      ),
    );
  }
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: isScrollControlled,
    useSafeArea: useSafeArea,
    useRootNavigator: useRootNavigator,
    isDismissible: isDismissible,
    enableDrag: enableDrag,
    showDragHandle: false,
    constraints: constraints,
    barrierColor: barrierColor,
    // Flutter names it «Scrim» to a screen reader.
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    routeSettings: routeSettings,
    anchorPoint: _inTheHand,
    // BUG-134: the sheet appears in place instead of sliding up.
    sheetAnimationStyle: PaMotion.of(context).reduceMotion
        ? AnimationStyle.noAnimation
        : null,
    backgroundColor: Colors.transparent,
    elevation: 0,
    builder: (context) => KGlassSheet(
      showHandle: showDragHandle ?? enableDrag,
      child: builder(context),
    ),
  );
}

/// The glass panel of a v2 sheet: thick [PaGlass] with the top corners of
/// a panel and a drag handle above [child].
class KGlassSheet extends StatelessWidget {
  const KGlassSheet({super.key, required this.child, this.showHandle = true});

  final Widget child;
  final bool showHandle;

  @override
  Widget build(BuildContext context) {
    final r = Radius.circular(KDensity.of(context).panelRadius);
    return PaGlass(
      key: const ValueKey('k-sheet-glass'),
      level: PaGlassLevel.thick,
      borderRadius: BorderRadius.vertical(top: r),
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showHandle)
              Padding(
                padding: const EdgeInsets.only(top: 10, bottom: 4),
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: KColors.overlay(.32),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            Flexible(child: child),
          ],
        ),
      ),
    );
  }
}

/// A choice row of a v2 sheet or dialog (speed, sleep timer, quality,
/// chapter): [controlRadius] shape, a check mark on the selected one.
class KChoiceTile extends StatefulWidget {
  const KChoiceTile({
    super.key,
    required this.title,
    required this.selected,
    required this.onTap,
    this.subtitle,
    this.leading,
    this.trailing,
    this.plate = false,
    this.autofocus = false,
  });

  final Widget title;
  final Widget? subtitle;
  final Widget? leading;

  /// An action of the row, instead of the check mark.
  final Widget? trailing;

  /// On a plate of its own, as wide as the words of a [KWindow].
  final bool plate;
  final bool selected;
  final VoidCallback? onTap;
  final bool autofocus;

  @override
  State<KChoiceTile> createState() => _KChoiceTileState();
}

class _KChoiceTileState extends State<KChoiceTile> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final selected = widget.selected;
    // On a TV the row under the remote is a white plate, as in the menus.
    final lit = d.isTv && _focused && KFocusLook.of(context);
    final label = lit ? KColors.focusLabel : KColors.textPrimary;
    return Padding(
      padding: widget.plate
          ? const EdgeInsets.only(bottom: 8)
          : const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      child: ListTile(
        autofocus: widget.autofocus,
        onFocusChange: (v) => setState(() => _focused = v),
        selected: selected,
        textColor: lit ? label : null,
        iconColor: lit ? label : null,
        selectedColor: label,
        tileColor: lit
            ? KColors.focusFill
            : widget.plate
            ? KColors.overlay(.06)
            : null,
        focusColor: lit ? Colors.transparent : null,
        selectedTileColor: lit ? KColors.focusFill : KColors.overlay(.08),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(d.controlRadius),
        ),
        leading: widget.leading,
        title: widget.title,
        subtitle: widget.subtitle,
        trailing:
            widget.trailing ??
            (selected
                ? Icon(
                    Icons.check_rounded,
                    color: lit ? label : KColors.accentSoft,
                  )
                : null),
        onTap: widget.onTap,
      ),
    );
  }
}
