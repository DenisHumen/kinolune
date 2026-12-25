// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/material.dart';
import 'package:pa_design/pa_design.dart' show PaMoonRing, PaMotion;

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

class _FocusIconButtonState extends State<FocusIconButton> {
  bool _focused = false;
  bool _hovered = false;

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
        : PaTokens.text;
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
    this.leading,
    this.trailing,
    this.selected = false,
    this.autofocus = false,
    this.quiet,
    required this.onPressed,
  });

  final String title;
  final String? subtitle;

  /// Colour of [subtitle]; default: the grey of the palette. On a page lit
  /// by a cover the grey is too dark (DSN-054).
  final Color? quiet;
  final Widget? leading;
  final Widget? trailing;
  final bool selected;
  final bool autofocus;
  final VoidCallback? onPressed;

  @override
  State<FocusListRow> createState() => _FocusListRowState();
}

class _FocusListRowState extends State<FocusListRow> {
  bool _focused = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final fg = _focused ? PaTokens.focusLabel : PaTokens.text;
    return FocusableActionDetector(
      autofocus: widget.autofocus,
      mouseCursor: SystemMouseCursors.click,
      onShowHoverHighlight: (v) => setState(() => _hovered = v),
      onFocusChange: (v) {
        setState(() => _focused = v);
        if (v) {
          Scrollable.ensureVisible(
            context,
            alignment: 0.5,
            duration: PaMotion.of(
              context,
            ).duration(const Duration(milliseconds: 150)),
          );
        }
      },
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            widget.onPressed?.call();
            return null;
          },
        ),
      },
      child: Semantics(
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
              color: _focused
                  ? PaTokens.focusRing
                  : _hovered
                  ? PaTokens.text.withValues(alpha: .12)
                  : const Color(0x00000000),
              borderRadius: BorderRadius.circular(10),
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
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        widget.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: widget.selected && !_focused
                              ? PaTokens.accent
                              : fg,
                          fontSize: 16,
                          fontWeight: widget.selected
                              ? FontWeight.w600
                              : FontWeight.w400,
                        ),
                      ),
                      if (widget.subtitle != null)
                        Text(
                          widget.subtitle!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: _focused
                                ? PaTokens.focusLabel.withValues(alpha: .7)
                                : widget.quiet ?? PaTokens.textSecondary,
                            fontSize: 13,
                          ),
                        ),
                    ],
                  ),
                ),
                if (widget.trailing != null)
                  IconTheme(
                    data: IconThemeData(color: fg, size: 20),
                    child: widget.trailing!,
                  )
                else if (widget.selected)
                  Icon(
                    Icons.check_rounded,
                    color: _focused ? PaTokens.focusLabel : PaTokens.accent,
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
