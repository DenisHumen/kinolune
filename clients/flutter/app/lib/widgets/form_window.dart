// SPDX-License-Identifier: MPL-2.0
//
// A window that asks one thing (DSN-054): connecting a source, signing in,
// picking a folder. One question as its title, its answers under it, one
// main action that says what it does.
//
// - [showKForm] opens it: a sheet from the bottom on a phone, a window as
//   tall as its content elsewhere. A step that is longer or shorter grows
//   and shrinks in place.
// - [FormWindow]: the way back, the title, the answers, the actions. The
//   title and the actions stay; only what is between them scrolls. «Back»
//   of the device goes one question back and closes only the first one.
// - [KField]: the name stands over the field, and what went wrong stands
//   under it, in place of the help.
// - [FormSwitch], [FormChoices], [FormMore], [FormNote]: the other answers.
// - [WaitingCode], [WaitingLine]: something is awaited from elsewhere.

import 'dart:math' as math;

import 'package:flutter/rendering.dart' show OverflowBoxFit;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show PaAnimatedSize, PaMoonRing, PaMotion;
import 'package:pa_haptics/pa_haptics.dart';
import 'package:pa_ui_sounds/pa_ui_sounds.dart';

import '../l10n/l10n.dart';
import '../theme/kinolune_theme.dart';
import 'back_icon.dart';
import 'copied.dart';
import 'focusable.dart';
import 'glass_pill.dart';
import 'k_overlays.dart';
import 'k_switch.dart';
import 'k_waiting.dart';
import 'thing_row.dart';
import 'tv_focus.dart' show TvFocus;
import 'tv_form_focus.dart';
import 'whole_words.dart';

/// Opens the window of a form. [builder] gives a [FormWindow] (or a flow of
/// them); it pops the result.
Future<T?> showKForm<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  double maxWidth = 560,
}) {
  final d = KDensity.of(context);
  if (d.isCompact(context) && !d.isTv) {
    return showKSheet<T>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => Padding(
        // Over the keyboard, and clear of the home indicator without it.
        padding: EdgeInsets.only(
          // The spring that puts the iPhone keyboard away swings past zero,
          // and a padding below zero breaks the whole sheet (BUG-450).
          bottom: math.max(0, MediaQuery.viewInsetsOf(context).bottom),
        ),
        child: SafeArea(
          top: false,
          child: FormFrame(sheet: true, child: Builder(builder: builder)),
        ),
      ),
    );
  }
  return showKDialog<T>(
    context: context,
    builder: (context) => Dialog(
      insetPadding: EdgeInsets.symmetric(
        horizontal: 24,
        vertical: d.isTv ? 28 : 24,
      ),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: d.isTv ? 620 : maxWidth),
        child: FormFrame(sheet: false, child: Builder(builder: builder)),
      ),
    ),
  );
}

/// Where a [FormWindow] stands: in a sheet its way out is a cross in the
/// corner and the main action is as wide as the sheet.
class FormFrame extends InheritedWidget {
  const FormFrame({super.key, required this.sheet, required super.child});

  final bool sheet;

  static bool sheetOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<FormFrame>()?.sheet ?? false;

  @override
  bool updateShouldNotify(FormFrame old) => old.sheet != sheet;
}

/// The main action of a window: the white capsule with the ring. The ring
/// runs while [busy]; without [onPressed] it steps back and says so to
/// screen readers.
class FormAction extends StatelessWidget {
  const FormAction({
    super.key,
    required this.label,
    required this.icon,
    required this.onPressed,
    this.busy = false,
    this.autofocus = false,
    this.focusNode,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool busy;
  final bool autofocus;
  final FocusNode? focusNode;

  /// Whether a press does anything now.
  bool get works => onPressed != null && !busy;

  @override
  Widget build(BuildContext context) {
    final sheet = FormFrame.sheetOf(context);
    return Semantics(
      enabled: works,
      child: AnimatedOpacity(
        opacity: onPressed == null && !busy ? .4 : 1,
        duration: PaMotion.of(context).fast,
        child: KButton(
          lens: true,
          busy: busy,
          expand: sheet,
          autofocus: autofocus,
          focusNode: focusNode,
          icon: icon,
          label: label,
          onPressed: works ? onPressed : null,
        ),
      ),
    );
  }
}

class FormWindow extends StatefulWidget {
  const FormWindow({
    super.key,
    required this.title,
    required this.children,
    this.step,
    this.stepKey,
    this.lead,
    this.onBack,
    this.onUp,
    this.main,
    this.other,
    this.onCancel,
    this.cancelKey,
    this.cancelLabel,
    this.place,
    this.padded = true,
    this.locked = false,
    this.closes = true,
  });

  /// A cross or «Cancel» of its own. False: [main] or [other] already says
  /// the same («Done», «Later»), two of them would be one question twice.
  final bool closes;

  /// An answer is being saved: no way back or out until it is.
  final bool locked;

  final String title;

  /// «Step 2 of 3», over the title.
  final String? step;
  final Key? stepKey;

  /// One quiet sentence under the title.
  final String? lead;

  /// To the question before; null: this is the first one.
  final VoidCallback? onBack;

  /// «Back» of the device goes here before [onBack]: one folder up in a
  /// window that walks through folders.
  final VoidCallback? onUp;
  final List<Widget> children;
  final Widget? main;

  /// Another way on, quieter than [main].
  final Widget? other;

  /// By default the window just closes.
  final VoidCallback? onCancel;
  final Key? cancelKey;
  final String? cancelLabel;

  /// Another value is another step: its answers begin at their start.
  final Object? place;

  /// Fields keep the margin of the title; rows ([ThingRow]) bring their own.
  final bool padded;

  @override
  State<FormWindow> createState() => _FormWindowState();
}

class _FormWindowState extends State<FormWindow> {
  final _scroll = ScrollController();

  /// The list is the same one with and without the fade at its foot: its
  /// focus and what was typed stay.
  final _body = GlobalKey();

  /// There is more under the actions.
  bool _more = false;

  @override
  void didUpdateWidget(FormWindow old) {
    super.didUpdateWidget(old);
    if (old.place != widget.place) {
      if (_scroll.hasClients) _scroll.jumpTo(0);
      final on = FocusManager.instance.primaryFocus;
      final row = _rows.traversalDescendants.toList().indexWhere(
        (n) => identical(n, on),
      );
      if (row >= 0) _rowOf[old.place] = row;
      _back = _rowOf.remove(widget.place);
    }
    if (_back != null) _toRow(3);
  }

  /// The rows of a list and the actions under it, for a remote (BUG-818).
  final _rows = _part('form-rows'), _actions = _part('form-actions');
  final _was = <FocusNode, FocusNode?>{};

  /// The row each place was left from: «Back» out of a folder is on that
  /// folder, not on the first of hundreds.
  final _rowOf = <Object?, int>{};
  int? _back;

  static FocusNode _part(String name) =>
      FocusNode(debugLabel: name, canRequestFocus: false, skipTraversal: true);

  /// After [frames], when the first row has had its focus; the rows may still
  /// be on their way.
  void _toRow(int frames) {
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        final row = _back;
        if (!mounted || row == null || !KDensity.of(context).isTv) return;
        if (frames > 1) return _toRow(frames - 1);
        final there = _rows.traversalDescendants.toList();
        if (row >= there.length) return;
        _back = null;
        there[row].requestFocus();
      })
      ..scheduleFrame();
  }

  /// From a row «Right» leads to the action, whatever the length of the list;
  /// «Left» comes back to the row.
  KeyEventResult _onPartKey(FocusNode from, KeyEvent e) {
    final on = FocusManager.instance.primaryFocus;
    if (widget.padded) return _upToAnswers(from, on, e);
    final toActions = identical(from, _rows);
    if (e is KeyUpEvent ||
        on == null ||
        !KDensity.of(context).isTv ||
        e.logicalKey !=
            (toActions
                ? LogicalKeyboardKey.arrowRight
                : LogicalKeyboardKey.arrowLeft) ||
        !TvFocus.endsHere(
          on,
          toActions ? TraversalDirection.right : TraversalDirection.left,
        )) {
      return KeyEventResult.ignored;
    }
    final to = toActions ? _actions : _rows;
    final there = to.traversalDescendants;
    final was = _was[to];
    final next = there.contains(was) ? was : there.firstOrNull;
    if (next == null) return KeyEventResult.ignored;
    _was[from] = on;
    next.requestFocus();
    return KeyEventResult.handled;
  }

  /// Up from the actions of a form comes to its last line of answers, not past
  /// it to whatever lies straight above (BUG-821).
  KeyEventResult _upToAnswers(FocusNode from, FocusNode? on, KeyEvent e) {
    if (e is KeyUpEvent ||
        on == null ||
        !identical(from, _actions) ||
        e.logicalKey != LogicalKeyboardKey.arrowUp ||
        !KDensity.of(context).isTv ||
        _actions.traversalDescendants.any(
          (n) => n.rect.bottom <= on.rect.top + 1,
        )) {
      return KeyEventResult.ignored;
    }
    final above = [
      for (final n in _rows.traversalDescendants)
        if (n.rect.bottom <= on.rect.top) n,
    ];
    if (above.isEmpty) return KeyEventResult.ignored;
    final low = above.reduce((a, b) => b.rect.bottom > a.rect.bottom ? b : a);
    final x = on.rect.center.dx;
    TvFocus.toRow(
      above
          .where((n) => n.rect.bottom > low.rect.center.dy)
          .reduce(
            (a, b) =>
                (b.rect.center.dx - x).abs() < (a.rect.center.dx - x).abs()
                ? b
                : a,
          ),
      TraversalDirection.up,
    );
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    _scroll.dispose();
    _rows.dispose();
    _actions.dispose();
    super.dispose();
  }

  bool _measured(ScrollMetrics m) {
    final more = m.extentAfter > 2;
    if (more != _more) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _more = more);
      });
    }
    return false;
  }

  void _cancel() {
    final own = widget.onCancel;
    if (own != null) return own();
    Navigator.of(context).pop();
  }

  /// «Back» of the remote, of Android and Escape: one question back, like
  /// the arrow beside the title; what was answered stays.
  void _deviceBack(bool didPop, Object? _) {
    if (didPop || widget.locked) return;
    (widget.onUp ?? widget.onBack)?.call();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final sheet = FormFrame.sheetOf(context);
    final side = sheet ? 20.0 : 28.0;
    final motion = PaMotion.of(context);
    final back = widget.onBack;
    final title = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.step case final s?)
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Text(s, key: widget.stepKey, style: rowDetailStyle(context)),
          ),
        Semantics(
          header: true,
          child: WholeWords(widget.title, style: theme.headlineSmall),
        ),
      ],
    );
    final header = Padding(
      padding: EdgeInsets.fromLTRB(
        back == null ? side : side - 10,
        sheet ? 8 : 22,
        sheet ? side - 8 : side,
        widget.padded ? 16 : 12,
      ),
      child: Row(
        children: [
          if (back != null) ...[
            RowButton(
              key: const ValueKey('form-back'),
              icon: paBackIcon,
              label: l.commonBack,
              onPressed: widget.locked ? null : back,
            ),
            const SizedBox(width: 6),
          ],
          Expanded(child: title),
          if (sheet && widget.closes)
            RowButton(
              key: widget.cancelKey,
              icon: Icons.close_rounded,
              label: widget.cancelLabel ?? l.commonCancel,
              filled: true,
              onPressed: widget.locked ? null : _cancel,
            ),
        ],
      ),
    );
    final cancel = Opacity(
      opacity: widget.locked ? .4 : 1,
      child: KButton(
        key: widget.cancelKey,
        label: widget.cancelLabel ?? l.commonCancel,
        tall: widget.main != null,
        onPressed: widget.locked ? null : _cancel,
      ),
    );
    final body = NotificationListener<ScrollMetricsNotification>(
      key: _body,
      onNotification: (n) => _measured(n.metrics),
      child: NotificationListener<ScrollUpdateNotification>(
        onNotification: (n) => _measured(n.metrics),
        child: SingleChildScrollView(
          controller: _scroll,
          padding: EdgeInsets.fromLTRB(
            widget.padded ? side : side - 12,
            2,
            widget.padded ? side : side - 12,
            sheet && widget.main == null ? 20 : 12,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.lead case final words?)
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    widget.padded ? 0 : 12,
                    0,
                    widget.padded ? 0 : 12,
                    16,
                  ),
                  child: Text(
                    words,
                    style: theme.bodyLarge?.copyWith(
                      color: KColors.textSecondary,
                    ),
                  ),
                ),
              Focus(
                focusNode: _rows,
                includeSemantics: false,
                onKeyEvent: _onPartKey,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: widget.children,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    // On a TV «Cancel» is «Back» of the remote: down from the answers leads
    // to the action itself. A window of nothing but words keeps it to close.
    final hasActions = widget.main != null || widget.other != null;
    final canCancel =
        widget.closes && !sheet && !(d.isTv && (hasActions || !widget.padded));
    final hasFooter = hasActions || canCancel;
    Widget? ranked(TvFocusRank rank, Widget? child) =>
        child == null ? null : TvFocusPlace(rank, child: child);
    final main = ranked(TvFocusRank.action, widget.main);
    final other = ranked(TvFocusRank.other, widget.other);
    // BUG-063: on a TV the first field of every question takes the focus.
    return PopScope(
      canPop: !widget.locked && widget.onBack == null && widget.onUp == null,
      onPopInvokedWithResult: _deviceBack,
      child: TvFormFocus(
        child: Material(
          type: MaterialType.transparency,
          child: Semantics(
            scopesRoute: true,
            namesRoute: true,
            explicitChildNodes: true,
            label: widget.title,
            child: PaAnimatedSize(
              duration: motion.normal,
              curve: motion.emphasized,
              alignment: Alignment.topCenter,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  header,
                  Flexible(
                    // Without actions under it the list goes out softly.
                    child: hasFooter || !_more
                        ? body
                        : ShaderMask(
                            blendMode: BlendMode.dstIn,
                            shaderCallback: (rect) => LinearGradient(
                              begin: Alignment.bottomCenter,
                              end: Alignment.topCenter,
                              colors: const [Colors.transparent, KColors.onArt],
                              stops: [0, (44 / rect.height).clamp(0.0, 1.0)],
                            ).createShader(rect),
                            child: body,
                          ),
                  ),
                  if (hasFooter)
                    DecoratedBox(
                      decoration: BoxDecoration(
                        border: Border(
                          top: BorderSide(
                            color: KColors.overlay(_more ? .14 : 0),
                          ),
                        ),
                      ),
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          side,
                          14,
                          side,
                          sheet ? 14 : (d.isTv ? 22 : 24),
                        ),
                        child: Focus(
                          focusNode: _actions,
                          includeSemantics: false,
                          onKeyEvent: _onPartKey,
                          child: FocusTraversalGroup(
                            child: sheet
                                ? Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      ?main,
                                      if (other case final o?) ...[
                                        if (main != null)
                                          const SizedBox(height: 10),
                                        o,
                                      ],
                                    ],
                                  )
                                : OverflowBar(
                                    alignment: MainAxisAlignment.end,
                                    spacing: d.isTv ? 18 : 12,
                                    overflowAlignment: OverflowBarAlignment.end,
                                    overflowDirection: VerticalDirection.up,
                                    overflowSpacing: 10,
                                    children: [
                                      ?other,
                                      if (canCancel)
                                        ?ranked(TvFocusRank.other, cancel),
                                      ?main,
                                    ],
                                  ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A field of a form: its name over it, a word of help or what is wrong
/// under it. A hidden one has an eye.
class KField extends StatefulWidget {
  const KField({
    super.key,
    this.fieldKey,
    required this.label,
    required this.controller,
    this.hint,
    this.help,
    this.error,
    this.secret = false,
    this.enabled = true,
    this.autofocus = false,
    this.focusNode,
    this.keyboardType,
    this.textInputAction,
    this.inputFormatters,
    this.onChanged,
    this.onSubmitted,
    this.onTap,
    this.minLines,
    this.maxLines = 1,
    this.maxLength,
    this.mono = false,
    this.trailing,
    this.gap = 18,
  });

  /// Key of the text field itself.
  final Key? fieldKey;
  final String label;
  final TextEditingController controller;

  /// An example, in the empty field.
  final String? hint;
  final String? help;

  /// What is wrong with it, in place of [help].
  final String? error;
  final bool secret;
  final bool enabled;
  final bool autofocus;
  final FocusNode? focusNode;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final List<TextInputFormatter>? inputFormatters;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  /// The value is chosen, not typed: a press anywhere in the field opens the
  /// choice and no keyboard.
  final VoidCallback? onTap;
  final int? minLines;
  final int maxLines;
  final int? maxLength;

  /// Keys and fingerprints: letters of one width.
  final bool mono;

  /// Beside the field (pick a folder, paste).
  final Widget? trailing;

  /// Room under it.
  final double gap;

  @override
  State<KField> createState() => _KFieldState();
}

class _KFieldState extends State<KField> {
  bool _shown = false;

  /// The key of the keyboard goes to the next field of the form, over the
  /// buttons and switches between them; from the last one it closes.
  void _nextField() {
    widget.controller.clearComposing();
    final here = FocusManager.instance.primaryFocus;
    final fields = [
      for (final n in FocusScope.of(context).traversalDescendants)
        if (n.context?.findAncestorWidgetOfExactType<EditableText>() != null) n,
    ]..sort((a, b) => a.rect.top.compareTo(b.rect.top));
    final i = here == null ? -1 : fields.indexOf(here);
    if (i < 0 || i + 1 == fields.length) {
      here?.unfocus();
    } else {
      fields[i + 1].requestFocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final wrong = widget.error;
    final radius = BorderRadius.circular(d.controlRadius);
    // On a TV the remote goes field by field.
    final goesOn =
        !d.isTv &&
        widget.maxLines == 1 &&
        (widget.textInputAction == TextInputAction.next ||
            widget.textInputAction == null && widget.onSubmitted == null);
    final field = TextField(
      key: widget.fieldKey,
      controller: widget.controller,
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      enabled: widget.enabled,
      obscureText: widget.secret && !_shown,
      autocorrect: false,
      // Scrolled to, it brings its name along, and the help under it.
      // The mini player lies over the end of the page, above the keyboard too.
      scrollPadding: EdgeInsets.fromLTRB(
        20,
        48,
        20,
        56 + MediaQuery.paddingOf(context).bottom,
      ),
      enableSuggestions: !widget.secret,
      keyboardType: widget.keyboardType,
      textInputAction: goesOn ? TextInputAction.next : widget.textInputAction,
      onEditingComplete: goesOn ? _nextField : null,
      inputFormatters: widget.inputFormatters,
      onChanged: widget.onChanged,
      onSubmitted: widget.onSubmitted,
      readOnly: widget.onTap != null,
      onTap: widget.onTap,
      // A remote has no finger: no drop to drag the caret with.
      selectionControls: d.isTv ? emptyTextSelectionControls : null,
      minLines: widget.minLines,
      maxLines: widget.maxLines,
      maxLength: widget.maxLength,
      style: widget.mono
          ? const TextStyle(fontFamily: 'monospace', fontSize: 13)
          : null,
      decoration: InputDecoration(
        isDense: true,
        hintText: widget.hint,
        counterText: '',
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 14,
        ),
        enabledBorder: wrong == null
            ? null
            : OutlineInputBorder(
                borderRadius: radius,
                borderSide: BorderSide(
                  color: KColors.statusProblem.withValues(alpha: .7),
                ),
              ),
        // On a TV the letters are dots: the remote goes field by field.
        suffixIcon: widget.secret && !d.isTv
            ? IconButton(
                tooltip: _shown ? l.commonHide : l.commonShow,
                onPressed: () => setState(() => _shown = !_shown),
                icon: Icon(
                  _shown
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  size: 20,
                ),
              )
            : null,
      ),
    );
    return Padding(
      padding: EdgeInsets.only(bottom: widget.gap),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // The field itself carries the name for screen readers.
          ExcludeSemantics(
            child: Text(
              widget.label,
              style: theme.titleSmall?.copyWith(
                color: widget.enabled
                    ? KColors.textPrimary
                    : KColors.textSecondary,
              ),
            ),
          ),
          const SizedBox(height: 7),
          Semantics(
            label: widget.label,
            child: widget.trailing == null
                ? field
                : Row(
                    children: [
                      Expanded(child: field),
                      const SizedBox(width: 6),
                      widget.trailing!,
                    ],
                  ),
          ),
          if (wrong != null)
            Padding(
              padding: const EdgeInsets.only(top: 7),
              child: Semantics(
                liveRegion: true,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: Icon(
                        Icons.error_outline_rounded,
                        size: 16,
                        color: KColors.statusProblem,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        wrong,
                        style: _hintStyle(context)
                            ?.copyWith(color: KColors.textPrimary),
                      ),
                    ),
                  ],
                ),
              ),
            )
          else if (widget.help case final help?)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(help, style: _hintStyle(context)),
            ),
        ],
      ),
    );
  }
}

TextStyle? _hintStyle(BuildContext context) => rowDetailStyle(context);

/// An answer that is on or off; the whole row turns it.
class FormSwitch extends StatelessWidget {
  const FormSwitch({
    super.key,
    required this.title,
    required this.value,
    required this.onChanged,
    this.detail,
  });

  final String title;
  final String? detail;
  final bool value;
  final ValueChanged<bool>? onChanged;

  void _toggle(bool on) {
    Haptics.play(on ? HapticEvent.toggleOn : HapticEvent.toggleOff);
    UiSounds.play(on ? UiSound.toggleOn : UiSound.toggleOff);
    onChanged?.call(on);
  }

  @override
  Widget build(BuildContext context) => FormOutset(
    child: ThingRow(
      title: title,
      titleStyle: Theme.of(context).textTheme.titleSmall,
      detail: detail,
      detailLines: 5,
      enabled: onChanged != null,
      toggled: value,
      haptic: null,
      onTap: () => _toggle(!value),
      trailing: ExcludeFocus(
        child: ExcludeSemantics(
          child: KSwitch(
            value: value,
            onChanged: onChanged == null ? null : _toggle,
          ),
        ),
      ),
    ),
  );
}

/// A row among fields: its words stand on the edge of the fields, its light
/// reaches past it.
class FormOutset extends StatelessWidget {
  const FormOutset({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final by = KDensity.of(context).isTv ? 14.0 : 12.0;
    return LayoutBuilder(
      builder: (context, box) => OverflowBox(
        fit: OverflowBoxFit.deferToChild,
        minWidth: 0,
        maxWidth: box.maxWidth + 2 * by,
        child: SizedBox(width: box.maxWidth + 2 * by, child: child),
      ),
    );
  }
}

/// One of a few short answers, all in sight.
class FormChoices<T> extends StatefulWidget {
  const FormChoices({
    super.key,
    required this.label,
    required this.value,
    required this.options,
    required this.onChanged,
    this.keyOf,
    this.gap = 18,
  });

  /// Key of the chip of an answer.
  final Key Function(T value)? keyOf;
  final String label;
  final T value;
  final Map<T, String> options;
  final ValueChanged<T> onChanged;
  final double gap;

  @override
  State<FormChoices<T>> createState() => _FormChoicesState<T>();
}

class _FormChoicesState<T> extends State<FormChoices<T>> {
  final _row = FocusNode(
    debugLabel: 'form-choices',
    canRequestFocus: false,
    skipTraversal: true,
  );

  /// A remote comes to the answer that is chosen, not to the nearest one
  /// (BUG-821).
  void _entered(bool inside) {
    if (!inside || !TvFocus.byRow) return;
    final chosen = widget.options.keys.toList().indexOf(widget.value);
    final pills = _row.traversalDescendants.toList();
    if (chosen < 0 || pills.length != widget.options.length) return;
    if (!pills[chosen].hasPrimaryFocus) pills[chosen].requestFocus();
  }

  @override
  void dispose() {
    _row.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: widget.gap),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(widget.label, style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 8),
        Focus(
          focusNode: _row,
          includeSemantics: false,
          onFocusChange: _entered,
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final MapEntry(key: v, value: name)
                  in widget.options.entries)
                Semantics(
                  selected: v == widget.value,
                  inMutuallyExclusiveGroup: true,
                  child: FilterPill(
                    key: widget.keyOf?.call(v),
                    label: name,
                    selected: v == widget.value,
                    onTap: () => widget.onChanged(v),
                  ),
                ),
            ],
          ),
        ),
      ],
    ),
  );
}

/// A quiet name over some rows of a window.
class FormHeading extends StatelessWidget {
  const FormHeading(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
    child: Semantics(
      header: true,
      child: Text(
        text,
        style: Theme.of(context).textTheme.labelLarge
            ?.copyWith(color: KColors.textSecondary),
      ),
    ),
  );
}

/// What almost nobody needs, closed: the row says what is inside.
class FormMore extends StatefulWidget {
  const FormMore({
    super.key,
    this.rowKey,
    required this.title,
    required this.children,
    this.detail,
    this.open = false,
    this.autofocus = false,
    this.focusNode,
  });

  final FocusNode? focusNode;

  /// The remote starts here.
  final bool autofocus;
  final Key? rowKey;
  final String title;

  /// What is inside, in a few words.
  final String? detail;
  final List<Widget> children;

  /// Open from the start, or from when it is needed.
  final bool open;

  @override
  State<FormMore> createState() => _FormMoreState();
}

class _FormMoreState extends State<FormMore> {
  late bool _open = widget.open;

  @override
  void didUpdateWidget(FormMore old) {
    super.didUpdateWidget(old);
    if (widget.rowKey != old.rowKey) {
      // Another row in its place: the next step of the form.
      _open = widget.open;
    } else if (widget.open && !old.open) {
      // It became needed.
      _open = true;
    }
  }

  @override
  Widget build(BuildContext context) {
    final motion = PaMotion.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          expanded: _open,
          child: FormOutset(
            // What almost nobody needs is not where the remote starts.
            child: TvFocusPlace(
              TvFocusRank.other,
              child: ThingRow(
                key: widget.rowKey,
                focusNode: widget.focusNode,
                autofocus: widget.autofocus,
                title: widget.title,
                titleStyle: Theme.of(context).textTheme.titleSmall,
                detail: widget.detail,
                onTap: () => setState(() => _open = !_open),
                trailing: AnimatedRotation(
                  turns: _open ? .5 : 0,
                  duration: motion.fast,
                  child: Builder(
                    builder: (context) => Icon(
                      Icons.expand_more_rounded,
                      color: RowInk.of(context) ?? KColors.textSecondary,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        PaAnimatedSize(
          duration: motion.normal,
          curve: motion.emphasized,
          alignment: Alignment.topCenter,
          child: _open
              ? Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: widget.children,
                  ),
                )
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }
}

/// The sign-in was refused: the password in [field] stands selected, so that
/// the next one is typed over it. On a TV the focus stays where it is: there
/// it would open the keyboard.
void selectRefusedPassword(
  BuildContext context,
  TextEditingController field,
  FocusNode focus,
) {
  final tv = KDensity.of(context).isTv;
  // The field is off while the form waits for the answer.
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!(focus.context?.mounted ?? false)) return;
    if (!tv) focus.requestFocus();
    field.selection = TextSelection(
      baseOffset: 0,
      extentOffset: field.text.length,
    );
  });
}

/// What went wrong, in its place among the answers: it brings itself into
/// sight, so that nobody waits for a window that has already answered.
class FormTrouble extends StatefulWidget {
  const FormTrouble({super.key, required this.child});

  final Widget child;

  @override
  State<FormTrouble> createState() => _FormTroubleState();
}

class _FormTroubleState extends State<FormTrouble> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final motion = PaMotion.of(context);
      Scrollable.ensureVisible(
        context,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        duration: motion.normal,
        curve: motion.standard,
      );
    });
  }

  @override
  Widget build(BuildContext context) =>
      Padding(padding: const EdgeInsets.only(bottom: 14), child: widget.child);
}

/// A quiet sentence of a form: what is kept, what is not possible.
class FormNote extends StatelessWidget {
  const FormNote(this.text, {super.key, this.icon, this.gap = 16});

  final String text;
  final IconData? icon;
  final double gap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: gap),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (icon != null) ...[
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon, size: 18, color: KColors.textSecondary),
          ),
          const SizedBox(width: 10),
        ],
        Expanded(child: Text(text, style: _hintStyle(context))),
      ],
    ),
  );
}

/// The fingerprint of a certificate, to be compared by eye: letters of one
/// width.
class Fingerprint extends StatelessWidget {
  const Fingerprint(
    this.value, {
    super.key,
    this.textKey,
    this.title,
    this.how,
  });

  final String value;

  /// Key of the text; it can be selected as it is.
  final Key? textKey;
  final String? title;
  final String? how;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 18),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title case final t?) ...[
          Text(t, style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 7),
        ],
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: KColors.overlay(.06),
            borderRadius: BorderRadius.circular(
              KDensity.of(context).controlRadius,
            ),
          ),
          child: SelectableText(
            value,
            key: textKey,
            style: const TextStyle(
              fontFamily: 'monospace',
              fontSize: 13,
              height: 1.5,
            ).copyWith(color: KColors.textPrimary),
          ),
        ),
        if (how case final h?)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(h, style: _hintStyle(context)),
          ),
      ],
    ),
  );
}

/// The ring and what is awaited, in the middle of the window.
class WaitingLine extends StatelessWidget {
  const WaitingLine(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 12),
    child: Semantics(
      liveRegion: true,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const KWaiting(size: 24),
          const SizedBox(width: 12),
          Flexible(
            child: Text(text, style: Theme.of(context).textTheme.bodyLarge),
          ),
        ],
      ),
    ),
  );
}

/// Something is done elsewhere (in the browser, on the server): a sign in
/// the ring, large, and the words under it.
class WaitingSign extends StatelessWidget {
  const WaitingSign({
    super.key,
    required this.icon,
    required this.text,
    this.textKey,
  });

  final IconData icon;
  final String text;
  final Key? textKey;

  @override
  Widget build(BuildContext context) {
    const side = 88.0;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox.square(
            dimension: side,
            child: DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: KColors.lens,
              ),
              child: PaMoonRing(
                busy: true,
                inset: 5,
                scale: 1.7,
                child: Center(
                  child: Icon(icon, size: 34, color: KColors.onArt),
                ),
              ),
            ),
          ),
          const SizedBox(height: 16),
          Semantics(
            liveRegion: true,
            child: Text(
              text,
              key: textKey,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
        ],
      ),
    );
  }
}

/// A code to type on another device: every letter on a plate of its own, so
/// it is read off a TV one by one; under it the ring of the waiting.
class WaitingCode extends StatelessWidget {
  const WaitingCode({
    super.key,
    this.codeKey,
    required this.code,
    required this.how,
    required this.waiting,
  });

  /// Key of the whole code (it can be selected and is read as one).
  final Key? codeKey;
  final String code;
  final String how;
  final String waiting;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final letters = code.characters.toList();
    return Copied(
      text: code,
      said: context.l10n.sourcesCodeCopied,
      builder: (context, copy, copied) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            how,
            textAlign: TextAlign.center,
            style: theme.bodyLarge?.copyWith(color: KColors.textSecondary),
          ),
          const SizedBox(height: 18),
          // A press copies the code: the page that asks for it may be open on
          // this same device.
          Center(
            child: KFocusable(
              key: codeKey,
              focusable: !d.isTv,
              onActivate: d.isTv ? null : copy,
              radius: d.controlRadius,
              light: false,
              focusScale: 1,
              // Else a screen reader reads it as the end of the line above.
              ownNode: true,
              semanticLabel: letters.join(' '),
              builder: (context, _) => ExcludeSemantics(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final (i, c) in letters.indexed)
                        Container(
                          margin: EdgeInsets.only(left: i == 0 ? 0 : 10),
                          width: 58,
                          height: 72,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: KColors.overlay(.09),
                            borderRadius: BorderRadius.circular(
                              d.controlRadius,
                            ),
                          ),
                          child: Text(
                            c,
                            textScaler: TextScaler.noScaling,
                            style: theme.headlineLarge?.copyWith(
                              fontSize: 38,
                              height: 1.1,
                              letterSpacing: 0,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 14),
          WaitingLine(copied ? context.l10n.sourcesCodeCopied : waiting),
        ],
      ),
    );
  }
}
