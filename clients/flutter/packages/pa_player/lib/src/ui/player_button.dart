// SPDX-License-Identifier: MPL-2.0
//
// Buttons with words over the picture (DSN-054), the shape of the app's own:
// one main action, a light capsule with the sign in a dark lens and the ring
// round it, and quiet ones beside it. The app is on the `material_ui`
// package, so its KButton cannot be used here.

import 'package:flutter/material.dart';
import 'package:pa_design/pa_design.dart' show PaMoonRing, PaMotion;

import 'focus_look.dart';
import 'min_tap_target.dart';
import 'tokens.dart';

class PlayerButton extends StatefulWidget {
  const PlayerButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.main = false,
    this.autofocus = false,
  });

  final String label;
  final VoidCallback? onPressed;

  /// The sign in the lens of the [main] button.
  final IconData? icon;

  /// The one main action of a window.
  final bool main;
  final bool autofocus;

  @override
  State<PlayerButton> createState() => _PlayerButtonState();
}

class _PlayerButtonState extends State<PlayerButton> {
  bool _focused = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final focus = _focused && PlayerFocusLook.of(context);
    // The main button is always light: over the picture OK answers with it,
    // wherever the focus is.
    final lit = focus || widget.main;
    final fg = lit ? PaTokens.focusLabel : PaTokens.text;
    final scale = MediaQuery.textScalerOf(context).scale(15) / 15;
    const disc = 34.0, inset = 5.0;
    final label = Text(
      widget.label,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: fg,
        fontSize: 15,
        height: 1.2,
        fontWeight: FontWeight.w600,
      ),
    );
    return MinTapTarget(
      child: Semantics(
        button: true,
        enabled: widget.onPressed != null,
        child: FocusableActionDetector(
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
              scale: focus ? PaMotion.of(context).scale(1.05) : 1,
              duration: const Duration(milliseconds: 150),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 150),
                constraints: const BoxConstraints(minHeight: disc + 2 * inset),
                padding: widget.main
                    ? const EdgeInsets.fromLTRB(inset, inset, 20, inset)
                    : const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
                decoration: BoxDecoration(
                  color: lit
                      ? PaTokens.focusRing
                      : PaTokens.text.withValues(alpha: _hovered ? .2 : .12),
                  borderRadius: BorderRadius.circular(
                    (disc / 2 + inset) * scale.clamp(1.0, 2.0),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (widget.main) ...[
                      SizedBox.square(
                        dimension: disc,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: PaTokens.sunken,
                          ),
                          child: PaMoonRing(
                            greet: true,
                            active: focus || _hovered,
                            inset: 2.6,
                            scale: disc / 40,
                            child: Center(
                              child: Icon(
                                widget.icon,
                                color: PaTokens.text,
                                size: disc * .56,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                    ],
                    Flexible(child: label),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
