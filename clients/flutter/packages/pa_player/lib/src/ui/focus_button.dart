// SPDX-License-Identifier: MPL-2.0
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:pa_design/pa_design.dart' show PaMoonRing, PaMotion;

import 'focus_look.dart';
import 'min_tap_target.dart';
import 'player_glyphs.dart';
import 'tokens.dart';

/// Round icon button with a tvOS-style focus state (white fill, dark icon,
/// slight zoom). Works with mouse, touch, keyboard and D-pad.
class FocusIconButton extends StatefulWidget {
  const FocusIconButton({
    super.key,
    this.icon,
    this.glyph,
    this.glyphLabel,
    required this.tooltip,
    required this.onPressed,
    this.size = 48,
    this.iconSize,
    this.autofocus = false,
    this.focusNode,
    this.active = false,
    this.filled = false,
    this.ring = false,
    this.progress,
  }) : assert(icon != null || glyph != null);

  final IconData? icon;

  /// A sign of the player bar instead of [icon] (DSN-047), and the number
  /// inside it.
  final PlayerGlyph? glyph;
  final String? glyphLabel;
  final String tooltip;
  final VoidCallback? onPressed;
  final double size;
  final double? iconSize;
  final bool autofocus;
  final FocusNode? focusNode;

  /// On (shuffle, subtitles): the button lies on a lighter spot, as every
  /// chosen thing (DSN-054; the accent of a palette may be white too).
  final bool active;

  /// Solid background even without focus (primary action).
  final bool filled;

  /// The one main button (DSN-053): a disc of black glass with the ring of
  /// dispersed light.
  final bool ring;

  /// How far the film was watched, 0..1: the lit part of the ring. Null
  /// where it has no length (a broadcast): only light.
  final double? progress;

  @override
  State<FocusIconButton> createState() => _FocusIconButtonState();
}

/// The colour of the words of a row, for the buttons in it: dark while the
/// row is white under the focus.
class _RowInk extends InheritedWidget {
  const _RowInk({required this.ink, required super.child});

  final Color ink;

  static Color? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_RowInk>()?.ink;

  @override
  bool updateShouldNotify(_RowInk old) => old.ink != ink;
}

class _FocusIconButtonState extends State<FocusIconButton> {
  bool _focused = false;
  bool _hovered = false;

  /// A button built anew with the focus already in it (a song that is moved,
  /// a page laid out again) hears of neither its coming nor its going from
  /// [FocusableActionDetector]: its node tells.
  @override
  void initState() {
    super.initState();
    _focused = widget.focusNode?.hasFocus ?? false;
    widget.focusNode?.addListener(_onNode);
  }

  @override
  void didUpdateWidget(FocusIconButton old) {
    super.didUpdateWidget(old);
    if (old.focusNode == widget.focusNode) return;
    old.focusNode?.removeListener(_onNode);
    widget.focusNode?.addListener(_onNode);
    _focused = widget.focusNode?.hasFocus ?? _focused;
  }

  @override
  void dispose() {
    widget.focusNode?.removeListener(_onNode);
    super.dispose();
  }

  void _onNode() {
    final on = widget.focusNode?.hasFocus ?? false;
    if (mounted && on != _focused) setState(() => _focused = on);
  }

  Widget _withRing(bool active, Widget sign) => widget.ring
      ? PaMoonRing(
          active: active,
          progress: widget.progress,
          // On the white disc of the focus only the disc speaks.
          gain: _focused ? 0 : 1,
          inset: widget.size * .06,
          scale: widget.size / 44,
          child: Center(child: sign),
        )
      : Center(child: sign);

  @override
  Widget build(BuildContext context) {
    final hi = _focused || _hovered;
    final bg = _focused
        ? PaTokens.focusRing
        : widget.filled
        ? PaTokens.text
        : hi
        ? PaTokens.text.withValues(alpha: .16)
        : widget.active
        ? PaTokens.text.withValues(alpha: .2)
        : widget.ring
        ? PaTokens.sunken.withValues(alpha: .72)
        : const Color(0x00000000);
    final fg = (_focused || widget.filled)
        ? PaTokens.focusLabel
        : widget.active
        ? PaTokens.accent
        : _RowInk.of(context) ?? PaTokens.text;
    final colour = widget.onPressed == null ? PaTokens.textSecondary : fg;
    final glyphSize = widget.iconSize ?? widget.size * 0.55;
    // UI-021: at least 48×48 to touch and for a screen reader, whatever
    // [size] is drawn.
    return MinTapTarget(
      child: Tooltip(
        message: widget.tooltip,
        // The button below says it already (DSN-045: «Back, Back»).
        excludeFromSemantics: true,
        waitDuration: const Duration(milliseconds: 600),
        child: Semantics(
          button: true,
          enabled: widget.onPressed != null,
          label: widget.tooltip,
          child: FocusableActionDetector(
            focusNode: widget.focusNode,
            autofocus: widget.autofocus,
            enabled: widget.onPressed != null,
            mouseCursor: SystemMouseCursors.click,
            onShowHoverHighlight: (v) => setState(() => _hovered = v),
            onFocusChange: (v) => setState(() => _focused = v),
            actions: {
              ActivateIntent: CallbackAction<ActivateIntent>(
                onInvoke: (_) {
                  widget.onPressed?.call();
                  return null;
                },
              ),
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onPressed,
              child: AnimatedScale(
                scale: _focused ? PaMotion.of(context).scale(1.12) : 1.0,
                duration: const Duration(milliseconds: 150),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  width: widget.size,
                  height: widget.size,
                  decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
                  child: _withRing(hi, switch (widget.glyph) {
                    final glyph? => PlayerGlyphIcon(
                      glyph,
                      color: colour,
                      size: glyphSize,
                      label: widget.glyphLabel,
                    ),
                    null => Icon(widget.icon, color: colour, size: glyphSize),
                  }),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A focusable row used in side panels and the queue.
class FocusListRow extends StatefulWidget {
  const FocusListRow({
    super.key,
    required this.title,
    this.subtitle,
    this.value,
    this.leading,
    this.trailing,
    this.selected = false,
    this.toggled,
    this.autofocus = false,
    this.quiet,
    required this.onPressed,
    this.inHolder = false,
    this.focusNode,
  });

  final FocusNode? focusNode;

  /// Lies in something that already is one element for a screen reader, with
  /// actions of its own (a track that can be moved): the words go to it.
  final bool inHolder;

  /// A setting that is on or off: a small switch stands at the end of the
  /// row, so it does not read as a command while it is off. Null: no switch.
  final bool? toggled;

  final String title;
  final String? subtitle;

  /// Colour of [subtitle]; default: the grey of the palette. On a page lit
  /// by a cover the grey is too dark (DSN-054).
  final Color? quiet;

  /// What is set now, at the end of the row before [trailing] (a row that
  /// opens a page of its own).
  final String? value;
  final Widget? leading;
  final Widget? trailing;
  final bool selected;
  final bool autofocus;
  final VoidCallback? onPressed;

  @override
  State<FocusListRow> createState() => _FocusListRowState();
}

class _FocusListRowState extends State<FocusListRow> {
  /// The row itself, not a button in it: both white, neither is seen.
  bool _focused = false;
  bool _inside = false;
  bool _hovered = false;

  FocusNode? _own;
  late FocusNode _node;

  @override
  void initState() {
    super.initState();
    _node = (widget.focusNode ?? (_own = FocusNode()))..addListener(_onFocus);
    _focused = _node.hasPrimaryFocus;
    _inside = _node.hasFocus && !_focused;
  }

  @override
  void didUpdateWidget(FocusListRow old) {
    super.didUpdateWidget(old);
    if (old.focusNode == widget.focusNode) return;
    _node.removeListener(_onFocus);
    _node = (widget.focusNode ?? (_own ??= FocusNode()))..addListener(_onFocus);
  }

  @override
  void dispose() {
    _node.removeListener(_onFocus);
    _own?.dispose();
    super.dispose();
  }

  void _onFocus() {
    final on = _node.hasPrimaryFocus;
    final inside = _node.hasFocus && !on;
    if (!mounted || (on == _focused && inside == _inside)) return;
    final came = on && !_focused;
    setState(() {
      _focused = on;
      _inside = inside;
    });
    if (came) {
      Scrollable.ensureVisible(
        context,
        alignment: 0.5,
        duration: PaMotion.of(
          context,
        ).duration(const Duration(milliseconds: 150)),
      );
    }
  }

  /// The title over its second line, and what is set now at the end of the
  /// row: the title keeps its words, the value takes what is left.
  Widget _words(Color fg, bool lit) {
    Widget heading([TextScaler? scaler]) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          widget.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          textScaler: scaler,
          style: TextStyle(
            color: widget.selected && !lit ? PaTokens.accent : fg,
            fontSize: 16,
            fontWeight: widget.selected ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
        if (widget.subtitle != null)
          Text(
            widget.subtitle!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: lit
                  ? PaTokens.focusLabel.withValues(alpha: .7)
                  : widget.quiet ?? PaTokens.textSecondary,
              fontSize: 13,
            ),
          ),
      ],
    );
    final value = widget.value;
    if (value == null) return heading();
    final base = DefaultTextStyle.of(context).style;
    double wide(String text, TextStyle style) {
      final p = TextPainter(
        text: TextSpan(text: text, style: base.merge(style)),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      final w = p.width.ceilToDouble() + 1;
      p.dispose();
      return w;
    }

    const style = TextStyle(fontSize: 15);
    final needs =
        wide(widget.title, const TextStyle(fontSize: 16)) +
        16 +
        wide(value, style);
    Widget set(TextAlign align) => Text(
      value,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textAlign: align,
      style: style.copyWith(
        color: lit
            ? PaTokens.focusLabel.withValues(alpha: .7)
            : PaTokens.textSecondary,
      ),
    );
    return LayoutBuilder(
      // Beside each other while both fit whole, else one under the other
      // (large text): neither loses its end.
      builder: (context, box) => needs <= box.maxWidth
          ? Row(
              children: [
                Flexible(flex: 0, child: heading()),
                const SizedBox(width: 12),
                Expanded(child: set(TextAlign.end)),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                heading(_whole(box.maxWidth, wide)),
                set(TextAlign.start),
              ],
            ),
    );
  }

  /// Large text gives way as far as the longest word of the title needs to
  /// stay whole («воспроизведения» at 200 % on a phone), never below its
  /// ordinary size. Null: it fits as it is.
  TextScaler? _whole(double room, double Function(String, TextStyle) wide) {
    var longest = 0.0;
    for (final word in widget.title.split(' ')) {
      longest = math.max(longest, wide(word, const TextStyle(fontSize: 16)));
    }
    if (longest <= room) return null;
    final asked = MediaQuery.textScalerOf(context).scale(16) / 16;
    if (asked <= 1) return null;
    return TextScaler.linear((asked * room / longest).clamp(1.0, asked));
  }

  @override
  Widget build(BuildContext context) {
    // White is the focus of a remote or a keyboard, never «chosen».
    final lit = _focused && PlayerFocusLook.of(context);
    final fg = lit ? PaTokens.focusLabel : PaTokens.text;
    final toggled = widget.toggled;
    final row = _row(context, lit, fg);
    return toggled == null
        ? row
        : MergeSemantics(
            child: Semantics(
              toggled: toggled,
              enabled: widget.onPressed != null,
              child: row,
            ),
          );
  }

  Widget _row(BuildContext context, bool lit, Color fg) {
    return FocusableActionDetector(
      focusNode: _node,
      autofocus: widget.autofocus,
      mouseCursor: SystemMouseCursors.click,
      onShowHoverHighlight: (v) => setState(() => _hovered = v),
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            widget.onPressed?.call();
            return null;
          },
        ),
      },
      child: Semantics(
        // Its own element: else it took in the captions of the panel around
        // it (BUG-442).
        container: !widget.inHolder,
        button: true,
        selected: widget.selected ? true : null,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onPressed,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            margin: const EdgeInsets.symmetric(vertical: 2),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: lit
                  ? PaTokens.focusRing
                  : _hovered || _inside
                  ? PaTokens.text.withValues(alpha: .12)
                  : const Color(0x00000000),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                if (widget.leading != null) ...[
                  IconTheme(
                    data: IconThemeData(color: fg, size: 22),
                    child: widget.leading!,
                  ),
                  const SizedBox(width: 12),
                ],
                Expanded(child: _words(fg, lit)),
                if (widget.toggled case final on?)
                  Padding(
                    padding: const EdgeInsets.only(left: 12),
                    child: _RowSwitch(on: on, colour: fg, lit: lit),
                  )
                else if (widget.trailing != null)
                  Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: IconTheme(
                      data: IconThemeData(color: fg, size: 20),
                      child: _RowInk(ink: fg, child: widget.trailing!),
                    ),
                  )
                else if (widget.selected)
                  Icon(
                    Icons.check_rounded,
                    color: lit ? PaTokens.focusLabel : PaTokens.accent,
                    size: 20,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The switch of a [FocusListRow] (the look of the app's own switch): on, a
/// capsule full of light with the dark lens at its end; off, an empty one.
/// The row works it.
class _RowSwitch extends StatelessWidget {
  const _RowSwitch({required this.on, required this.colour, required this.lit});

  final bool on;

  /// The words of the row.
  final Color colour;

  /// The row is white under the focus.
  final bool lit;

  @override
  Widget build(BuildContext context) {
    final motion = PaMotion.of(context);
    return AnimatedContainer(
      duration: motion.duration(const Duration(milliseconds: 160)),
      width: 42,
      height: 26,
      padding: const EdgeInsets.all(3),
      alignment: on
          ? AlignmentDirectional.centerEnd
          : AlignmentDirectional.centerStart,
      decoration: BoxDecoration(
        color: on ? colour : colour.withValues(alpha: .08),
        borderRadius: BorderRadius.circular(99),
        border: Border.all(
          color: on ? colour : colour.withValues(alpha: .55),
          width: 1.5,
        ),
      ),
      child: SizedBox.square(
        dimension: 17,
        child: DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: on
                ? (lit ? PaTokens.focusRing : PaTokens.sunken)
                : colour.withValues(alpha: .7),
          ),
        ),
      ),
    );
  }
}
